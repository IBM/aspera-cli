# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'receipt'
require_relative '../assert'
require_relative '../cli/info'
require_relative '../yaml'

module Aspera
  module Market
    # Lock file: the plugins installed from markets, with their version, commit and the SHA-256 of their files (from their receipts),
    # to install the same versions on another host (`import`), or to pack them, as `Gemfile.lock`.
    # Format (YAML): `engine` (plugin API of the engine that wrote it, for information), `plugins`: list of `name`, `market`, `url`, `ref`, `commit`, `version`, `files`.
    module Lock
      # Fields of a plugin in a lock file, from its receipt
      FIELDS = %w[market url ref commit version files].freeze
      # Fields required for each plugin of a lock file, strings
      REQUIRED = %w[name market version].freeze

      class << self
        # @param plugins [Array<BundleRegistry::Plugin>] Bundles installed from markets (receipt)
        # @return [Hash] Lock file
        def of(plugins)
          {
            'engine'  => Cli::Info::PLUGIN_API_VERSION,
            'plugins' => plugins.map { |plugin| {'name' => plugin.name.to_s}.merge((Receipt.read(plugin.path) || {}).slice(*FIELDS)) }.sort_by { |plugin| plugin['name'] }
          }
        end

        # @param file [String] Lock file
        # @return [Hash] Lock file, checked: each plugin has a `name`, `market`, `version`, and `files` (Hash)
        # @raise [Error] If the file cannot be read, or is not a lock file
        def read(file)
          lock = Yaml.safe_load(File.read(file))
          raise Error, "#{file}: not a lock file of plugins: no list plugins" unless lock.is_a?(Hash) && lock['plugins'].is_a?(Array)
          lock['plugins'].each_with_index do |plugin, index|
            valid = plugin.is_a?(Hash) && REQUIRED.all? { |field| plugin[field].is_a?(String) } && plugin['files'].is_a?(Hash)
            raise Error, "#{file}: plugin #{index + 1}: name, market, version and files expected" unless valid
          end
          lock
        rescue Psych::Exception, AssertError, SystemCallError => e
          raise Error, "#{file}: #{e.message}"
        end
      end
    end
  end
end
