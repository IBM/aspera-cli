# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../assert'
require_relative '../log'
require_relative '../yaml'
require 'digest'

module Aspera
  module Market
    # Receipt of a bundle installed from a market: file `.origin.yaml` in the folder of the bundle.
    # Hidden: a market cannot ship it (hidden files are not installed), and the registry of plugins ignores it.
    # Fields: `market` (name of its declaration), `url`, `ref`, `commit` (market on GitHub), `version`, `installed` (date, ISO 8601 UTC),
    # `files` (SHA-256 of each file, by path relative to the bundle).
    # A bundle without receipt belongs to the user: never changed nor removed by the installation.
    module Receipt
      # Name of the file of the receipt, in the folder of the bundle
      FILE = '.origin.yaml'

      class << self
        # @param bundle [String] Folder of a bundle
        # @return [Hash, nil] Receipt, `nil` if the bundle has none (or it cannot be read: warning)
        def read(bundle)
          file = File.join(bundle, FILE)
          return unless File.file?(file)
          data = Yaml.safe_load(File.read(file))
          return data if data.is_a?(Hash) && Gem::Version.correct?(data['version'].to_s) && data.fetch('files', {}).is_a?(Hash)
          Log.log.warn { "Receipt #{file} is not valid" }
          nil
        rescue Psych::Exception, AssertError, SystemCallError => e
          Log.log.warn { "Receipt #{file} cannot be read: #{e.message}" }
          nil
        end

        # @param bundle [String] Folder of a bundle
        # @param data   [Hash]   Receipt
        # @return [nil]
        def write(bundle, data)
          File.write(File.join(bundle, FILE), data.to_yaml, perm: 0o644)
          nil
        end

        # @param bundle [String] Folder of a bundle
        # @return [Hash{String => String}] SHA-256 of each file of the bundle (not the receipt), by path relative to the bundle, sorted
        def checksums(bundle)
          Dir.glob('**/*', File::FNM_DOTMATCH, base: bundle).sort
            .select { |path| !path.eql?(FILE) && File.file?(File.join(bundle, path)) }
            .to_h { |path| [path, Digest::SHA256.file(File.join(bundle, path)).hexdigest] }
        end
      end
    end
  end
end
