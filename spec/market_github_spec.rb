# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Market on GitHub (`Market::Github`), with a fake API (no network): URL of the API, ref resolved to a commit, index of the commit,
# discovery by the tree, cache with ETag, token (refused, never sent to another host), archive of the commit.

require_relative '../lib/aspera/market/github'
require_relative '../lib/aspera/persistency_folder'
require_relative '../lib/aspera/cli/test_kit'
require 'base64'
require 'fileutils'
require 'rubygems/package'
require 'securerandom'
require 'stringio'
require 'tmpdir'
require 'yaml'
require 'zlib'

module Aspera
  RSpec.describe(Market::Github) do
    include Cli::TestKit

    let(:commit) { 'a1b2c3d4e5f60718293a4b5c6d7e8f9012345678' }
    let(:token) { SecureRandom.hex(16) }
    let(:cache_folder) { Dir.mktmpdir }
    let(:cache) { PersistencyFolder.new(cache_folder) }
    let(:manifest) { {'name' => 'chat', 'title' => 'Chat', 'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => true} }
    let(:index) do
      {'name' => 'public', 'title' => 'Public market', 'plugins' => [manifest.slice('name', 'title', 'version', 'engine')]}
    end
    # Files of the repository, by path
    let(:files) { {'market.yaml' => index.to_yaml, 'chat/plugin.yaml' => manifest.to_yaml} }

    after { FileUtils.rm_rf(cache_folder) }

    # @param text [String] Content of a file
    # @return [Hash] Answer of the contents API for a file
    def content(text) = {'type' => 'file', 'encoding' => 'base64', 'content' => Base64.encode64(text)}

    # Answer of a fake API of a repository `owner/repo`: commits, contents, tree, archive (redirect to `codeload`)
    # @param prefix [String] Path of the API before `/repos`
    # @return [Object, nil] Answer, `nil` for an unexpected request
    def github(request, prefix: '')
      path = request.path.delete_prefix(prefix)
      case path
      when %r{/branches/engine-} then http_response({'message' => 'Branch not found'}, status: 404)
      when '/repos/owner/repo/commits' then [{'sha' => commit}]
      when %r{\A/repos/owner/repo/contents/(.+)\z}
        text = files[Regexp.last_match(1)]
        text.nil? ? http_response({'message' => 'Not Found'}, status: 404) : content(text)
      when "/repos/owner/repo/git/trees/#{commit}" then {'truncated' => false, 'tree' => files.keys.map { |file| {'path' => file, 'type' => 'blob'} }}
      when "/repos/owner/repo/tarball/#{commit}" then http_response(nil, status: 302, headers: {'Location' => "https://codeload.example.com/owner/repo/legacy.tar.gz/#{commit}"})
      end
    end

    # @param entries [Hash{String => String}] Content by name; a name ending with `@` is a symbolic link to the content
    # @return [String] Archive `.tar.gz`
    def tarball(entries)
      io = StringIO.new(''.b)
      gzip = Zlib::GzipWriter.new(io)
      Gem::Package::TarWriter.new(gzip) do |tar|
        entries.each do |name, value|
          if name.end_with?('@')
            tar.add_symlink(name.delete_suffix('@'), value, 0o777)
          else
            tar.add_file_simple(name, 0o644, value.bytesize) { |file| file.write(value) }
          end
        end
      end
      gzip.finish
      io.string
    end

    describe 'URL of the API' do
      it 'is api.github.com for github.com, /api/v3 of the host for GitHub Enterprise Server, or the one given' do
        expect(described_class.new('https://github.com/owner/repo').api_url).to(eq('https://api.github.com'))
        expect(described_class.new('https://github.example.com/owner/repo.git/').api_url).to(eq('https://github.example.com/api/v3'))
        expect(described_class.new('https://github.example.com:8443/owner/repo').api_url).to(eq('https://github.example.com:8443/api/v3'))
        expect(described_class.new('https://git.example.com/owner/repo', api_url: 'https://api.example.com/github/').api_url).to(eq('https://api.example.com/github'))
      end

      it 'refuses a URL that is not https://<HOST>/<OWNER>/<REPO>' do
        expect { described_class.new('http://github.com/owner/repo') }.to(raise_error(ParameterError, /https URL expected/))
        expect { described_class.new('https://github.com/owner/repo/tree/main/plugins') }.to(raise_error(ParameterError, /use keys ref and path/))
        expect { described_class.new('https://github.com/owner/repo', path: '../x') }.to(raise_error(ParameterError, /path of market/))
      end
    end

    describe '#index' do
      it 'reads the index of the commit of the default branch, on github.com' do
        http_answers { |request| github(request) }
        market = described_class.new('https://github.com/owner/repo')
        expect(market.commit).to(eq(commit))
        expect(market.index).to(eq(index))
        expect(http_requests.map(&:url)).to(eq([
          'https://api.github.com/repos/owner/repo/branches/engine-1',
          'https://api.github.com/repos/owner/repo/commits?per_page=1',
          "https://api.github.com/repos/owner/repo/contents/market.yaml?ref=#{commit}"
        ]))
        expect(http_requests.map { |request| request.headers['authorization'] }).to(all(be_nil))
      end

      it 'reads the index of the folder of the bundles at a ref, of a private repository of GitHub Enterprise Server, with the token' do
        files.transform_keys! { |file| "plugins/#{file}" }
        http_answers { |request| github(request, prefix: '/api/v3') }
        market = described_class.new('https://github.example.com/owner/repo', ref: 'v1', path: 'plugins', token: token)
        expect(market.index).to(eq(index))
        expect(http_requests.map(&:url)).to(eq([
          'https://github.example.com/api/v3/repos/owner/repo/commits?per_page=1&sha=v1',
          "https://github.example.com/api/v3/repos/owner/repo/contents/plugins/market.yaml?ref=#{commit}"
        ]))
        expect(http_requests.map { |request| request.headers['authorization'] }).to(all(eq("Bearer #{token}")))
      end

      it 'discovers the bundles from the tree without index: valid manifests with version and engine' do
        files.delete('market.yaml')
        files['old/plugin.yaml'] = {'name' => 'old', 'title' => 'Old'}.to_yaml
        files['broken/plugin.yaml'] = 'name: other'
        files['docs/README.md'] = '# Docs'
        http_answers { |request| github(request) }
        allow(Log.log).to(receive(:warn))
        expect(described_class.new('https://github.com/owner/repo').index).to(eq({'plugins' => [manifest.except('commands')]}))
        expect(Log.log).to(have_received(:warn).twice)
      end

      it 'takes by default the branch of the major version of the plugin API, when it exists' do
        branch = "engine-#{Gem::Version.new(Cli::Info::PLUGIN_API_VERSION).segments.first}"
        http_answers { |request| request.path.end_with?("/branches/#{branch}") ? {'name' => branch} : github(request) }
        described_class.new('https://github.com/owner/repo').index
        expect(http_requests[1].url).to(eq("https://api.github.com/repos/owner/repo/commits?per_page=1&sha=#{branch}"))
      end

      it 'refuses an invalid index, a repository not found' do
        files['market.yaml'] = {'name' => 'public'}.to_yaml
        http_answers { |request| github(request) }
        expect { described_class.new('https://github.com/owner/repo').index }.to(raise_error(Error, /invalid index market.yaml: .*title/))
        http_answers { |_request| http_response({'message' => 'Not Found'}, status: 404) }
        expect { described_class.new('https://github.com/owner/private').index }
          .to(raise_error(Error, 'market https://github.com/owner/private: repository owner/private not found (a private repository needs a token)'))
      end

      it 'tells how to renew a token refused, and the reset of the rate limit' do
        http_answers { |_request| http_response({'message' => 'Bad credentials'}, status: 401) }
        expect { described_class.new('https://github.example.com/owner/repo', token: token).index }
          .to(raise_error(Error, %r{token refused by https://github.example.com/api/v3 \(HTTP 401\): create a new token at https://github.example.com/settings/tokens}))
        http_answers { |_request| http_response({'message' => 'API rate limit exceeded'}, status: 403, headers: {'X-RateLimit-Remaining' => '0', 'X-RateLimit-Reset' => '0'}) }
        expect { described_class.new('https://github.com/owner/repo').index }.to(raise_error(Error, /rate limit of .* reached until 1970-01-01 00:00:00 UTC: a token raises it/))
      end

      it 'sends the ETag of the answers kept in the cache, and uses them when not modified (304)' do
        http_answers do |request|
          answer = github(request)
          answer = http_response(answer, headers: {'ETag' => %("#{request.path}")}) unless answer.is_a?(Struct) || answer.respond_to?(:status)
          answer
        end
        expect(described_class.new('https://github.com/owner/repo', cache: cache).index).to(eq(index))
        http_requests.clear
        # No ETag with a 404 (branch of the engine): asked again
        http_answers { |request| request.headers['if-none-match'].eql?(%("#{request.path}")) ? http_response(nil, status: 304) : github(request) }
        expect(described_class.new('https://github.com/owner/repo', cache: cache).index).to(eq(index))
        expect(http_requests.map { |request| request.headers.key?('if-none-match') }).to(eq([false, true, true]))
      end
    end

    describe 'cache' do
      it 'keeps a valid answer when the same request is later answered 404 (e.g. a token refused): without network, the answer kept' do
        http_answers do |request|
          answer = github(request)
          answer.respond_to?(:status) ? answer : http_response(answer, headers: {'ETag' => '"1"'})
        end
        described_class.new('https://github.com/owner/repo', cache: cache).index
        http_answers { |_request| http_response({'message' => 'Not Found'}, status: 404) }
        expect { described_class.new('https://github.com/owner/repo', cache: cache).index }.to(raise_error(Error, /not found/))
        expect(described_class.new('https://github.com/owner/repo', cache: cache, offline: true).index).to(eq(index))
      end
    end

    describe '#folder' do
      it 'extracts the index and the bundles of the index from the archive of the commit; the token is not sent to another host' do
        top = "owner-repo-#{commit[0, 7]}"
        archive = tarball(
          "#{top}/market.yaml" => index.to_yaml,
          "#{top}/chat/plugin.yaml" => manifest.to_yaml,
          "#{top}/chat/.rubocop.yml" => 'hidden',
          "#{top}/.github/workflows/ci.yml" => 'ci',
          "#{top}/other/plugin.yaml" => 'not in the index',
          "#{top}/docs/link@" => '/etc/passwd'
        )
        http_answers do |request|
          request.url.start_with?('https://codeload.example.com/') ? http_response(archive, headers: {'Content-Type' => 'application/x-gzip', 'Content-Disposition' => 'attachment; filename=owner-repo-a1b2c3d.tar.gz'}) : github(request)
        end
        market = described_class.new('https://github.com/owner/repo', token: token)
        extracted = market.extracted.folder
        expect(Dir.glob('**/*', File::FNM_DOTMATCH, base: extracted).reject { |name| name.eql?('.') }.sort).to(eq(%w[chat chat/plugin.yaml market.yaml]))
        expect(market.extracted.index).to(eq(index))
        codeload = http_requests.select { |request| request.url.start_with?('https://codeload.example.com/') }
        expect(codeload.length).to(eq(1))
        expect(codeload.first.headers).not_to(include('authorization'))
        expect(http_requests.find { |request| request.path.end_with?("/tarball/#{commit}") }.headers['authorization']).to(eq("Bearer #{token}"))
        market.cleanup
        expect(File.exist?(extracted)).to(be(false))
      end

      it 'extracts a bundle at the commit of an older version, from the archive of that commit' do
        old_commit = 'b' * 40
        archive = tarball("owner-repo-bbbbbbb/chat/plugin.yaml" => manifest.merge('version' => '0.9.0').to_yaml, 'owner-repo-bbbbbbb/chat/commands.rb' => '# 0.9.0')
        http_answers do |request|
          case request.path
          when "/repos/owner/repo/tarball/#{old_commit}" then http_response(nil, status: 302, headers: {'Location' => 'https://codeload.example.com/old.tgz'})
          when '/old.tgz' then http_response(archive, headers: {'Content-Type' => 'application/x-gzip', 'Content-Disposition' => 'attachment; filename=owner-repo-a1b2c3d.tar.gz'})
          end
        end
        market = described_class.new('https://github.com/owner/repo')
        bundle = market.bundle_at('chat', old_commit)
        expect(File.read(File.join(bundle, 'commands.rb'))).to(eq('# 0.9.0'))
        expect(Dir.children(File.dirname(bundle))).to(eq(['chat']))
        market.cleanup
        expect(File.exist?(bundle)).to(be(false))
      end

      it 'refuses a link in a bundle' do
        top = "owner-repo-#{commit[0, 7]}"
        archive = tarball("#{top}/market.yaml" => index.to_yaml, "#{top}/chat/plugin.yaml" => manifest.to_yaml, "#{top}/chat/link@" => '/etc/passwd')
        http_answers do |request|
          request.url.start_with?('https://codeload.example.com/') ? http_response(archive, headers: {'Content-Type' => 'application/x-gzip', 'Content-Disposition' => 'attachment; filename=owner-repo-a1b2c3d.tar.gz'}) : github(request)
        end
        expect { described_class.new('https://github.com/owner/repo').extracted }.to(raise_error(Error, 'market https://github.com/owner/repo: entry chat/link: symlink refused'))
      end
    end
  end
end
