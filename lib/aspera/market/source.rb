# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative 'archive'
require_relative 'folder'
require_relative 'github'
require_relative '../assert'
require_relative '../uri_reader'

module Aspera
  module Market
    # Keys of the declaration of a market used by each kind of source (besides `url`, and `trusted`, used by the CLI)
    SOURCE_KEYS = {
      Github  => %w[ref path token api_url],
      Archive => %w[sha256],
      Folder  => %w[path]
    }.freeze
    # Extensions of the URL of an archive (pack)
    ARCHIVE_EXTENSIONS = %w[.tgz .tar.gz].freeze

    class << self
      # Source of a market, from its declaration (an entry of option `plugin.market`), its kind from the URL:
      # - `https:` URL that ends with `.tgz` or `.tar.gz`: `Archive` (pack);
      # - other `https:` URL: `Github` (repository of github.com or of GitHub Enterprise Server);
      # - `file:` URL or path of a folder: `Folder`; of a file: `Archive`.
      # @param declaration [Hash]           `url`, and the keys of its kind (`ref`, `path`, `token`, `api_url`, `sha256`), `trusted`
      # @param cache       [#get, #put, nil] Store of the answers of the GitHub API (`PersistencyFolder`)
      # @param offline     [Boolean]        `true`: no network: GitHub from the cache only, an archive with a `https:` URL refused
      # @return [Folder, Archive, Github] Source: `index`, `file`, `extracted`, `cleanup`
      # @raise [ParameterError] If the URL is not of a known kind, or a key is not for this kind
      # @raise [Error] Offline, for an archive with a `https:` URL
      def source(declaration, cache: nil, offline: false)
        declaration = declaration.transform_keys(&:to_s)
        url = declaration['url']
        Aspera.assert(url.is_a?(String) && !url.empty?, type: ParameterError) { 'market: url is required' }
        path = local_path(url)
        kind =
          if path.nil? then ARCHIVE_EXTENSIONS.any? { |extension| URI.parse(url).path.end_with?(extension) } ? Archive : Github
          elsif File.directory?(path) then Folder
          else Archive
          end
        unexpected = declaration.keys - %w[url trusted] - SOURCE_KEYS[kind]
        Aspera.assert(unexpected.empty?, type: ParameterError) { "market #{url}: key #{unexpected.join(', ')} is not for a market of type #{kind.name.split('::').last.downcase}" }
        case kind.name
        when Github.name
          Github.new(url, ref: declaration['ref'], path: declaration['path'], token: declaration['token'], api_url: declaration['api_url'], cache: cache, offline: offline)
        when Archive.name
          raise Error, "market #{url}: no download without network" if offline && path.nil?
          Archive.new(url, sha256: declaration['sha256'])
        when Folder.name then Folder.new(declaration.key?('path') ? File.join(path, declaration['path']) : path)
        else Aspera.error_unexpected_value(kind)
        end
      rescue URI::InvalidURIError => e
        raise ParameterError, "market #{url}: #{e.message}"
      end

      # @param declaration [Hash] Declaration of a market
      # @return [Boolean] `true` for a market on the network (`https:`: GitHub, archive), `false` for a local one (folder, archive file)
      def remote?(declaration) = declaration.transform_keys(&:to_s)['url'].to_s.start_with?('https:')

      private

      # @param url [String] URL or path
      # @return [String, nil] Local path of a `file:` URL or of a path, `nil` for an `https:` URL
      # @raise [ParameterError] For another scheme
      def local_path(url)
        return UriReader.file_path(url) if UriReader.file?(url)
        # A path has no scheme: a drive letter of Windows (`C:`) is not one
        return UriReader.expand_home(url) unless url.match?(/\A[a-z][a-z0-9+.-]+:/i)
        Aspera.assert(url.start_with?('https:'), type: ParameterError) { "market #{url}: https: or file: URL, or path expected" }
        nil
      end
    end
  end
end
