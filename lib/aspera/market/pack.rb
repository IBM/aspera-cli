# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative 'installer'
require_relative '../assert'
require_relative '../bundle_registry'
require 'digest'
require 'fileutils'
require 'rubygems/package'
require 'securerandom'
require 'yaml'
require 'zlib'

module Aspera
  module Market
    # Pack of plugins for a host without access to the markets (air gap): an archive `.tgz` that is a market itself (`Market::Archive`),
    # with at its root: the index (`market.yaml`) limited to the packed plugins, their bundles (no hidden file, no link), and `SHA256SUMS`
    # (format of `sha256sum`: `sha256sum -c SHA256SUMS` checks the extracted files).
    # The plugins of a pack may come from several markets: a dependency on another market (`<MARKET>/<NAME>`) becomes `<NAME>`, as it is in the pack.
    module Pack
      # Checksums of the files of the pack
      SUMS = 'SHA256SUMS'

      class << self
        # @param file      [String]                  Path of the pack, written atomically
        # @param steps     [Array<Installer::Step>]  Plugins to pack, with their dependencies (plan of an `Installer` without folder)
        # @param installer [Installer]               Installer that made the plan: entries of the indexes
        # @param markets   [Hash{String => Object}]  Sources of the markets, by name of declaration
        # @return [String] SHA-256 of the pack (hexadecimal)
        # @raise [Error] If two plugins have the same name, or the index of the pack is not valid
        def write(file, steps:, installer:, markets:)
          duplicates = steps.map(&:name).tally.select { |_, count| count > 1 }.keys
          raise Error, "plugins of the same name in several markets: #{duplicates.join(', ')}" unless duplicates.empty?
          files = {}
          plugins = steps.map do |step|
            bundle = File.join(markets.fetch(step.market).extracted.folder, step.name)
            raise Error, "market #{step.market}: no folder #{step.name}" unless File.directory?(bundle)
            bundle_files(bundle).each { |path| files["#{step.name}/#{path}"] = File.binread(File.join(bundle, path)) }
            unqualified(installer.entry(step.market, step.name))
          end.sort_by { |plugin| plugin['name'] }
          files[INDEX] = index(steps.map(&:market).uniq.map { |market| installer.index(market) }, plugins).to_yaml
          files[SUMS] = files.sort.map { |path, content| "#{Digest::SHA256.hexdigest(content)}  #{path}\n" }.join
          temp = "#{file}.#{SecureRandom.hex(4)}.tmp"
          begin
            File.open(temp, 'wb') do |output|
              Zlib::GzipWriter.wrap(output) do |gzip|
                Gem::Package::TarWriter.new(gzip) do |tar|
                  files.sort.each { |path, content| tar.add_file_simple(path, 0o644, content.bytesize) { |io| io.write(content) } }
                end
              end
            end
            File.rename(temp, file)
          ensure
            FileUtils.rm_f(temp)
          end
          Digest::SHA256.file(file).hexdigest
        end

        private

        # @param bundle [String] Folder of a bundle in a market
        # @return [Array<String>] Its files, relative to it, sorted: hidden ones are skipped
        # @raise [Error] For a symbolic link
        def bundle_files(bundle)
          Dir.glob('**/*', File::FNM_DOTMATCH, base: bundle).sort.reject { |path| path.split('/').any? { |segment| segment.start_with?('.') } }.select do |path|
            raise Error, "#{File.join(bundle, path)}: symbolic link, not packed" if File.symlink?(File.join(bundle, path))
            File.file?(File.join(bundle, path))
          end
        end

        # @param entry [Hash] Entry of an index
        # @return [Hash] Same entry, its dependencies without market
        def unqualified(entry)
          return entry unless entry.key?('depends')
          entry.merge('depends' => entry['depends'].map do |dependency|
            name = (dependency.is_a?(Hash) ? dependency['name'] : dependency).split(BundleRegistry::MARKET_SEPARATOR).last
            dependency.is_a?(Hash) ? dependency.merge('name' => name) : name
          end)
        end

        # @param indexes [Array<Hash>] Indexes of the markets of the packed plugins
        # @param plugins [Array<Hash>] Entries of the packed plugins
        # @return [Hash] Index of the pack: name of the first market, families of the packed plugins
        # @raise [Error] If the index is not valid
        def index(indexes, plugins)
          families = indexes.flat_map { |index| index.fetch('families', []) }.uniq { |family| family['name'] }
            .select { |family| plugins.any? { |plugin| plugin.fetch('families', []).include?(family['name']) } }
          result = {'name' => indexes.first['name'] || 'pack', 'title' => "Pack of #{indexes.filter_map { |index| index['title'] || index['name'] }.join(', ')}", 'families' => families, 'plugins' => plugins}
          errors = Market.index_errors(result)
          raise Error, "index of the pack: #{errors.join('; ')}" unless errors.empty?
          result
        end
      end
    end
  end
end
