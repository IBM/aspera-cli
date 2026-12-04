# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'bundle_registry'
require_relative 'schema/registry'
require_relative 'schema/validator'

module Aspera
  # Market of plugins: bundles, each in folder `<name>/`, next to an index `market.yaml` (schema `market.schema.yaml`).
  # Hand-written part of the index: `name`, `title`, `owner`, `families`. Generated part: `plugins`, from the manifests of the bundles (see `Market::Folder#generate`).
  # Data only: reading a market never loads code of its bundles.
  module Market
    # Index of a market, in the folder of its bundles
    INDEX = 'market.yaml'
    # Fields of the manifest of a bundle given by its entry of `plugins` of the index, in this order
    PLUGIN_FIELDS = %w[name title version engine description families keywords depends gems replaces].freeze
    # Fields of the manifest required for a bundle of a market
    REQUIRED_FIELDS = %w[version engine].freeze

    # Destination of a download (`save_to` of `Rest::Client`): an open file, written up to a size.
    # An open file, not a path: with a path, `Rest::Client` takes the name of header `Content-Disposition` (e.g. the archives of GitHub).
    class LimitedWriter
      # @param file     [IO]      Open file
      # @param max_size [Integer] Most number of bytes
      # @param what     [String]  For the message, e.g. the URL
      def initialize(file, max_size, what)
        @file = file
        @max_size = max_size
        @what = what
        @size = 0
      end

      # @param data [String] Bytes received
      # @return [Integer] Number of bytes written
      # @raise [Error] If the total is larger than the limit (the download stops)
      def write(data)
        @size += data.bytesize
        raise Error, "#{@what}: larger than #{@max_size} bytes" if @size > @max_size
        @file.write(data)
      end

      # Position, seek and truncate: a request retried by `Rest::Client` writes again from the start, not after the bytes of the failed attempt
      # @return [Integer] Position in the file
      def pos = @file.pos

      # @param position [Integer] New position: the bytes after it are not counted
      # @return [Integer] `0`
      def seek(position)
        @size = position
        @file.seek(position)
      end

      # @param length [Integer] New length of the file
      # @return [Integer] `0`
      def truncate(length) = @file.truncate(length)
    end

    class << self
      # Download to a file, its size limited while it is received
      # @param client   [Rest::Client] Client of the URL, with its settings (redirects, token)
      # @param subpath  [String, nil]  Path of the request
      # @param file     [String]       File written
      # @param max_size [Integer]      Most number of bytes
      # @param what     [String]       For the message
      # @return [nil]
      # @raise [Error] If the download is larger than the limit
      def download(client, subpath, file, max_size:, what:)
        File.open(file, 'wb') { |io| client.call(operation: 'GET', subpath: subpath, save_to: LimitedWriter.new(io, max_size, what)) }
        nil
      end

      # @param manifest [Hash] Valid manifest of a bundle
      # @return [Hash] Entry of the bundle in `plugins` of the index: the fields of `PLUGIN_FIELDS` that the manifest has
      def plugin_entry(manifest) = PLUGIN_FIELDS.select { |field| manifest.key?(field) }.to_h { |field| [field, manifest[field]] }

      # Validation of an index, read from a market or generated.
      # A dependency `<NAME>` of a plugin is a plugin of the market; `<MARKET>/<NAME>`, with the name of another market, is not checked (used by the installation).
      # @param index [Hash] Index
      # @return [Array<String>] Errors: of the schema, else of consistency (family or plugin twice, family not declared, dependency not in the market); empty if valid
      def index_errors(index)
        errors = Schema::Validator.instance.errors(index, Schema::Registry::MARKET)
        return errors unless errors.empty?
        errors.concat(requirement_errors(index))
        return errors unless errors.empty?
        families = index.fetch('families', []).map { |family| family['name'] }
        plugins = index.fetch('plugins', []).map { |plugin| plugin['name'] }
        errors.concat(twice(families).map { |name| "family #{name} is declared twice" })
        errors.concat(twice(plugins).map { |name| "plugin #{name} is listed twice" })
        index.fetch('plugins', []).each do |plugin|
          (plugin.fetch('families', []) - families).each { |family| errors.push("plugin #{plugin['name']}: family #{family} is not declared in the market") }
          plugin.fetch('depends', []).each do |entry|
            dependency = entry.is_a?(Hash) ? entry['name'] : entry
            *market, name = dependency.split(BundleRegistry::MARKET_SEPARATOR)
            next unless market.empty? || market.first.eql?(index['name'])
            errors.push("plugin #{plugin['name']}: dependency #{dependency} is not in the market") unless plugins.include?(name)
          end
        end
        errors
      end

      # @param index  [Hash]   Index of a market
      # @param engine [String] Version of the plugin API of the engine
      # @return [String, nil] Why the market is not for this engine (its field `engine`), `nil` if it is, or if it has no requirement
      def engine_reason(index, engine)
        return if index['engine'].nil? || BundleRegistry.requirement(index['engine']).satisfied_by?(Gem::Version.new(engine))
        "market requires plugin API #{index['engine']}, engine provides #{engine}"
      end

      # @param index   [Hash]   Index of a market
      # @param name    [String] Name of a plugin
      # @param version [String] Version
      # @return [String, nil] Why this version is withdrawn (`yanked` of the index; versions compared as versions: `1.0` is `1.0.0`),
      #   `withdrawn` if no reason is given; `nil` if it is not
      def yanked(index, name, version)
        # A version that is not one (e.g. a receipt changed by hand) is never withdrawn
        return unless Gem::Version.correct?(version)
        found = index.fetch('yanked', []).find { |item| item['name'].eql?(name) && (Gem::Version.new(item['version']) <=> Gem::Version.new(version)).zero? }
        found&.fetch('reason', 'withdrawn')
      end

      private

      # @param index [Hash] Index, valid for the schema
      # @return [Array<String>] Requirements that RubyGems cannot read: `engine` of the market, of the plugins and of their versions, `version` of their dependencies
      def requirement_errors(index)
        requirements = {'engine' => index['engine']}
        index.fetch('plugins', []).each do |plugin|
          [plugin, *plugin.fetch('versions', [])].each do |item|
            label = "plugin #{plugin['name']} #{item['version']}"
            requirements["#{label}: engine"] = item['engine']
            item.fetch('depends', []).grep(Hash).each { |dependency| requirements["#{label}: depends: #{dependency['name']}"] = dependency['version'] }
          end
        end
        requirements.compact.filter_map do |field, text|
          BundleRegistry.requirement(text)
          nil
        rescue Gem::Requirement::BadRequirementError => e
          "#{field}: #{e.message}"
        end
      end

      # @param names [Array<String>] Names
      # @return [Array<String>] Names found more than once
      def twice(names) = names.tally.select { |_, count| count > 1 }.keys
    end
  end
end
