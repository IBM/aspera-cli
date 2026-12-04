# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative 'folder'
require_relative '../archive'
require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../cli/info'
require_relative '../id_generator'
require_relative '../log'
require_relative '../rest'
require_relative '../secret/hider'
require_relative '../yaml'
require 'base64'
require 'digest'
require 'fileutils'
require 'json'
require 'tmpdir'
require 'uri'

module Aspera
  module Market
    # Market in a repository of a GitHub host: github.com, or GitHub Enterprise Server (API `https://<HOST>/api/v3`).
    # The ref (branch, tag or commit; default: the default branch) is resolved to a commit first: the index and the files are of this commit.
    # Index: `market.yaml` of the folder of the bundles (`path`), else discovery by the tree of the repository (one request per manifest).
    # Files: archive of the commit, only the index and the bundles of the index extracted (no hidden file), read as a `Folder`.
    # Answers of the API are kept in a cache with their ETag: a request answered `304` (not modified) does not count in the rate limit (with a token).
    # The token is sent to the API only: not on a redirect to another host (the archive redirects to `codeload`); it is masked in logs.
    # Network settings are those of `Rest` (proxy, certificates).
    class Github
      # Host of github.com, and its API
      GITHUB_COM = 'github.com'
      GITHUB_COM_API = 'https://api.github.com'
      # Path of the API of GitHub Enterprise Server
      ENTERPRISE_API_PATH = '/api/v3'
      # Prefix of the entries of the cache
      CACHE_PREFIX = 'market_github'
      # Headers of the requests to the API
      API_HEADERS = {'Accept' => 'application/vnd.github+json', 'X-GitHub-Api-Version' => '2022-11-28'}.freeze
      # Most number of redirects of the archive (to `codeload`)
      ARCHIVE_REDIRECTS = 3
      # Prefix of the branch of a major version of the plugin API, default ref when it exists
      ENGINE_BRANCH_PREFIX = 'engine-'
      # Path of the manifest of a bundle, relative to the folder of the bundles: the name of the bundle is captured
      MANIFEST_PATH = %r{\A([a-z][a-z0-9_]*)/#{Regexp.escape(BundleRegistry::MANIFEST)}\z}

      # @return [String] URL of the repository
      attr_reader :url
      # @return [String] URL of the API
      attr_reader :api_url
      # @return [String] Folder of the bundles in the repository, empty for the root
      attr_reader :path

      # @param url     [String]      URL of the repository: `https://<HOST>/<OWNER>/<REPO>`
      # @param ref     [String, nil] Branch, tag or commit; `nil`: the default branch
      # @param path    [String, nil] Folder of the bundles and of the index in the repository; `nil`: the root
      # @param token   [String, nil] Token with read access to the contents of the repository: for a private repository, and a higher rate limit
      # @param api_url [String, nil] URL of the API; `nil`: from the host of the repository
      # @param cache   [#get, #put, nil] Store of the answers of the API (`PersistencyFolder`); `nil`: no cache
      # @param max_size    [Integer] Most size of the archive, and of its files
      # @param max_entries [Integer] Most number of entries of the archive
      # @param offline     [Boolean] `true`: answers of the cache only, no request (an answer not in the cache: `Error`)
      def initialize(url, ref: nil, path: nil, token: nil, api_url: nil, cache: nil, max_size: Aspera::Archive::MAX_SIZE, max_entries: Aspera::Archive::MAX_ENTRIES, offline: false)
        uri = parse_url(url)
        segments = uri.path.split('/').reject(&:empty?)
        Aspera.assert(segments.length.eql?(2), type: ParameterError) { "market on GitHub: https://<HOST>/<OWNER>/<REPO> expected (use keys ref and path for a branch and a folder): #{url}" }
        @url = url
        @owner = segments.first
        @repo = segments.last.delete_suffix('.git')
        @web = "https://#{uri.host}#{":#{uri.port}" unless uri.port.eql?(uri.default_port)}"
        @api_url = api_url.nil? ? (uri.host.eql?(GITHUB_COM) ? GITHUB_COM_API : "#{@web}#{ENTERPRISE_API_PATH}") : parse_url(api_url).to_s.delete_suffix('/')
        @ref = ref
        @path = path.to_s.delete_prefix('/').delete_suffix('/')
        Aspera.assert(@path.split('/').none? { |segment| segment.start_with?('.') }, type: ParameterError) { "path of market #{url}: #{path}" }
        @token = token
        Secret::Hider.instance.add_secret_values(token) unless token.nil?
        @cache = cache
        @offline = offline
        @limits = {max_size: max_size, max_entries: max_entries}
        @commit = nil
        @index = nil
        # Temporary folders of the archives extracted
        @temp = []
        @folder = nil
      end

      # @return [String] Commit of the ref, resolved once
      # @raise [Error] If the repository or the ref is not found, or the token is refused
      def commit
        @commit ||=
          begin
            query = {'per_page' => 1}
            ref = @ref || engine_branch
            query['sha'] = ref unless ref.nil?
            commits = api_get('commits', query: query)
            if commits.nil?
              raise Error, "#{label}: repository #{@owner}/#{@repo}#{" or ref #{@ref}" unless @ref.nil?} not found#{' (a private repository needs a token)' if @token.nil?}"
            end
            raise Error, "#{label}: #{@ref.nil? ? 'no commit' : "ref #{@ref}: no commit"}" unless commits.is_a?(Array) && !commits.empty?
            commits.first['sha']
          end
      end

      # @return [Hash] Index of the market: `market.yaml` of the commit, valid; else discovered from the tree (`plugins` only: no hand-written part)
      # @raise [Error] If the index is invalid, or the API fails
      def index
        @index ||=
          begin
            text = file(Market::INDEX)
            if text.nil?
              discovered
            else
              index = Yaml.safe_load(text)
              errors = index.is_a?(Hash) ? Market.index_errors(index) : ['not a mapping']
              raise Error, "#{label}: invalid index #{Market::INDEX}: #{errors.join('; ')}" unless errors.empty?
              index
            end
          rescue Psych::Exception, AssertError => e
            raise Error, "#{label}: invalid index #{Market::INDEX}: #{e.message}"
          end
      end

      # @param name [String] File relative to the folder of the bundles, e.g. `<NAME>/SKILL.md`
      # @return [String, nil] Content of the file at the commit, `nil` if not found
      # @raise [Error] If the API fails
      def file(name)
        content = api_get("contents/#{repository_path(name)}", query: {'ref' => commit})
        return unless content.is_a?(Hash) && content['type'].eql?('file')
        raise Error, "#{label}: #{name}: encoding #{content['encoding']}" unless content['encoding'].eql?('base64')
        Base64.decode64(content['content']).force_encoding(Encoding::UTF_8)
      end

      # @return [Folder] The index and the bundles of the index, extracted from the archive of the commit on first use
      # @raise [Error] If the archive cannot be read, or an entry of a bundle is refused (link)
      def extracted
        @folder ||= Folder.new(extract)
      end

      # @param name   [String] Name of a bundle
      # @param commit [String] Commit of a version (see `versions` of the index)
      # @return [String] Folder of the bundle at this commit, from the archive of the commit
      # @raise [Error] If the archive cannot be read
      def bundle_at(name, commit) = File.join(download(commit, [name], with_index: false), name)

      # Delete the extracted files
      # @return [nil]
      def cleanup
        @temp.each { |temp| FileUtils.rm_rf(temp) }
        @temp.clear
        @folder = nil
      end

      private

      # @return [String] Name of the market in messages
      def label = "market #{@url}"

      # Default ref when none is given: the branch of the major version of the plugin API of the engine, if the repository has it,
      # e.g. `engine-1`: the market keeps the versions of its plugins for an older engine there
      # @return [String, nil] The branch, `nil` if the repository has none (the default branch is used)
      def engine_branch
        branch = "#{ENGINE_BRANCH_PREFIX}#{Gem::Version.new(Cli::Info::PLUGIN_API_VERSION).segments.first}"
        api_get("branches/#{branch}").nil? ? nil : branch
      end

      # @param url [String] URL
      # @return [URI::HTTPS] The URL parsed
      def parse_url(url)
        uri = URI.parse(url)
        Aspera.assert(uri.is_a?(URI::HTTPS) && !uri.host.to_s.empty?, type: ParameterError) { "market on GitHub: https URL expected: #{url}" }
        uri
      rescue URI::InvalidURIError => e
        raise ParameterError, "market on GitHub: #{e.message}"
      end

      # @param name [String] File relative to the folder of the bundles
      # @return [String] Path in the repository, segments escaped for a URL
      def repository_path(name) = [@path, name].reject(&:empty?).join('/').split('/').map { |segment| URI.encode_www_form_component(segment).gsub('+', '%20') }.join('/')

      # @param redirect_max [Integer] Most number of redirects
      # @return [Rest::Client] Client of the API, with the token
      def api(redirect_max: 0)
        headers = API_HEADERS.dup
        headers['Authorization'] = "Bearer #{@token}" unless @token.nil?
        Rest::Client.new(base_url: @api_url, headers: headers, redirect_max: redirect_max)
      end

      # GET on the API of the repository, with the cache: `If-None-Match` with the ETag of the answer kept, `304` gives the answer kept.
      # Without redirect: `304` is a redirect for `Net::HTTP`.
      # @param subpath [String] Path relative to the repository
      # @param query   [Hash]   Query
      # @return [Object, nil] JSON answer, `nil` if not found (`404`)
      # @raise [Error] If the token is refused (with how to renew it), the rate limit is reached, or another error
      def api_get(subpath, query: {})
        request = "repos/#{@owner}/#{@repo}/#{subpath}"
        cache_id = IdGenerator.from_list(CACHE_PREFIX, @api_url, Digest::SHA256.hexdigest(JSON.generate([request, query])))
        cached = cache_get(cache_id)
        if @offline
          raise Error, "#{label}: not in the cache: #{request}" if cached.nil?
          return JSON.parse(cached['body'])
        end
        headers = cached.nil? || cached['etag'].empty? ? {} : {'If-None-Match' => cached['etag']}
        response = api.call(operation: 'GET', subpath: request, query: query, headers: headers, exception: false, ret: :resp)
        case response.code.to_i
        when 200
          @cache&.put(cache_id, JSON.generate({'etag' => response['ETag'], 'body' => response.body})) unless response['ETag'].nil?
          JSON.parse(response.body)
        when 304
          raise Error, "#{label}: answer 304 without cache: #{request}" if cached.nil?
          JSON.parse(cached['body'])
        when 404
          # Kept: without network, the same answer (e.g. no branch of the engine: the same ref); not over a valid answer (e.g. a token refused: GitHub answers 404)
          @cache&.put(cache_id, JSON.generate({'etag' => '', 'body' => 'null'})) if cached.nil?
          nil
        when 401
          raise Error, "#{label}: token refused by #{@api_url} (HTTP 401): create a new token at #{@web}/settings/tokens, " \
            "with read access to the contents of #{@owner}/#{@repo}, and set it in key token of the declaration of the market"
        when 403, 429
          if response['X-RateLimit-Remaining'].eql?('0')
            reset = Time.at(response['X-RateLimit-Reset'].to_i).utc
            raise Error, "#{label}: rate limit of #{@api_url} reached until #{reset}#{': a token raises it' if @token.nil?}"
          end
          raise Error, "#{label}: access refused by #{@api_url} (HTTP #{response.code}): #{message_of(response)}"
        else
          raise Error, "#{label}: HTTP #{response.code} from #{@api_url}: #{message_of(response)}"
        end
      rescue JSON::ParserError => e
        raise Error, "#{label}: invalid answer of #{@api_url}: #{e.message}"
      end

      # @param id [String] Identifier in the cache
      # @return [Hash, nil] Answer kept: `etag`, `body`; `nil` if none
      def cache_get(id)
        value = @cache&.get(id)
        return if value.nil?
        cached = JSON.parse(value)
        cached.is_a?(Hash) && cached['etag'].is_a?(String) && cached['body'].is_a?(String) ? cached : nil
      rescue JSON::ParserError
        nil
      end

      # @param response [Net::HTTPResponse] Answer of the API
      # @return [String] Message of an error of the API
      def message_of(response)
        JSON.parse(response.body.to_s)['message'].to_s
      rescue JSON::ParserError, NoMethodError, TypeError
        response.body.to_s[0, 200]
      end

      # @return [Hash] Index discovered from the tree of the commit: the bundles (`<path>/<NAME>/plugin.yaml`) with a valid manifest that has `version` and `engine`
      def discovered
        tree = api_get("git/trees/#{commit}", query: {'recursive' => 1})
        raise Error, "#{label}: commit #{commit} has no tree" unless tree.is_a?(Hash)
        raise Error, "#{label}: tree of the repository truncated: the market needs an index #{Market::INDEX}" if tree['truncated']
        prefix = @path.empty? ? '' : "#{@path}/"
        names = tree.fetch('tree', []).filter_map do |item|
          next unless item['type'].eql?('blob') && item['path'].start_with?(prefix)
          item['path'].delete_prefix(prefix)[MANIFEST_PATH, 1]
        end
        plugins = names.sort.filter_map do |name|
          manifest, error = BundleRegistry.parse_manifest(file("#{name}/#{BundleRegistry::MANIFEST}").to_s, name.to_sym, origin: "#{@url} #{prefix}#{name}/#{BundleRegistry::MANIFEST}")
          missing = Market::REQUIRED_FIELDS.reject { |field| manifest.key?(field) }
          error ||= "bundle #{name}: no #{missing.join(' nor ')} in the manifest" unless missing.empty?
          next Market.plugin_entry(manifest) if error.nil?
          Log.log.warn { "#{label}: #{error}" }
          nil
        end
        {'plugins' => plugins}
      end

      # @return [String] Folder with the index and the bundles of the index, extracted from the archive of the commit
      def extract = download(commit, index.fetch('plugins', []).map { |plugin| plugin['name'] }, with_index: true)

      # @param at         [String]        Commit
      # @param names      [Array<String>] Bundles to extract
      # @param with_index [Boolean]       `true`: also the index
      # @return [String] Folder of the extracted files, in a temporary folder (deleted by `cleanup`)
      def download(at, names, with_index:)
        raise Error, "#{label}: no archive without network" if @offline
        temp = Dir.mktmpdir('market')
        @temp.push(temp)
        archive = File.join(temp, 'archive.tgz')
        # Redirect to `codeload`: the token is not forwarded to another host (see `Rest::Client`)
        api(redirect_max: ARCHIVE_REDIRECTS).call(operation: 'GET', subpath: "repos/#{@owner}/#{@repo}/tarball/#{at}", save_to: archive)
        raise Error, "#{label}: archive larger than #{@limits[:max_size]} bytes" if File.size(archive) > @limits[:max_size]
        content = File.join(temp, 'market')
        Dir.mkdir(content)
        prefix = @path.empty? ? [] : @path.split('/')
        File.open(archive, 'rb') do |io|
          # Top folder of the archive: `<OWNER>-<REPO>-<SHORT_COMMIT>`; hidden files are not installed
          select = lambda do |entry|
            segments = entry.split('/').drop(1)
            next unless segments.first(prefix.length).eql?(prefix)
            segments = segments.drop(prefix.length)
            next if segments.any? { |segment| segment.start_with?('.') }
            next Market::INDEX if with_index && segments.eql?([Market::INDEX])
            segments.join('/') if segments.length > 1 && names.include?(segments.first)
          end
          Aspera::Archive.extract(io, folder: content, format: :tgz, hidden: false, select: select, **@limits)
        end
        content
      rescue Error, Rest::CallError => e
        raise Error, e.message.start_with?(label) ? e.message : "#{label}: #{e.message}"
      end
    end
  end
end
