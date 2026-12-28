# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative 'installer'
require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../environment'
require_relative '../gem_folder'
require 'digest'
require 'fileutils'
require 'rbconfig'
require 'securerandom'
require 'tmpdir'
require 'yaml'
require 'zlib'

module Aspera
  module Market
    # Pack of plugins for a host without access to the markets (air gap): an archive `.tgz` that is a market itself (`Market::Archive`),
    # with at its root: the index (`market.yaml`) limited to the packed plugins, their bundles (no hidden file, no link), and `SHA256SUMS`
    # (format of `sha256sum`: `sha256sum -c SHA256SUMS` checks the extracted files).
    # The plugins of a pack may come from several markets: a dependency on another market (`<MARKET>/<NAME>`) becomes `<NAME>`, as it is in the pack.
    # The gems of the plugins (field `gems`), with their dependencies, are in folder `gems/` (`.gem` files), as the gem pack of the releases:
    # downloaded with the command `gem` of the running Ruby (sources of RubyGems from its configuration); a gem with native code is for the platform of this host.
    module Pack
      # Checksums of the files of the pack
      SUMS = 'SHA256SUMS'
      # Folder of the `.gem` files in the pack
      GEMS = 'gems'
      # Variables of Bundler: the command `gem` runs outside of the bundle of this process
      BUNDLER_VARIABLES = %w[RUBYOPT BUNDLE_GEMFILE BUNDLE_BIN_PATH BUNDLER_SETUP BUNDLER_VERSION].freeze

      class << self
        # @param file      [String]                  Path of the pack, written atomically
        # @param steps     [Array<Installer::Step>]  Plugins to pack, with their dependencies (plan of an `Installer` without folder)
        # @param installer [Installer]               Installer that made the plan: entries of the indexes
        # @return [String] SHA-256 of the pack (hexadecimal)
        # @raise [Error] If two plugins have the same name, or the index of the pack is not valid
        def write(file, steps:, installer:)
          duplicates = steps.map(&:name).tally.select { |_, count| count > 1 }.keys
          raise Error, "plugins of the same name in several markets: #{duplicates.join(', ')}" unless duplicates.empty?
          files = {}
          plugins = steps.map do |step|
            bundle = installer.bundle_folder(step)
            raise Error, "market #{step.market}: no folder #{step.name}" unless File.directory?(bundle)
            bundle_files(bundle).each { |path| files["#{step.name}/#{path}"] = File.binread(File.join(bundle, path)) }
            # The version packed: the pack has one version of each plugin
            unqualified(installer.candidate(step.market, step.name, step.version).except('commit'))
          end.sort_by { |plugin| plugin['name'] }
          files[INDEX] = index(steps.map(&:market).uniq.map { |market| installer.index(market) }, plugins).to_yaml
          Dir.mktmpdir('pack_gems') do |folder|
            fetch_gems(plugins.flat_map { |plugin| plugin.fetch('gems', []) }.uniq, folder).each { |gem_file| files["#{GEMS}/#{File.basename(gem_file)}"] = File.binread(gem_file) }
          end
          files[SUMS] = files.sort.map { |path, content| "#{Digest::SHA256.hexdigest(content)}  #{path}\n" }.join
          # Loaded on use: slow
          require 'rubygems/package'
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

        # Download gems and their dependencies: installed in a temporary folder by the command `gem` of the running Ruby, which keeps the `.gem` files in its folder `cache`
        # @param names  [Array<String>] Names of gems
        # @param folder [String]        Temporary folder
        # @return [Array<String>] Paths of the `.gem` files, sorted
        # @raise [Error] If the command fails
        def fetch_gems(names, folder)
          return [] if names.empty?
          _, error, status = Environment.secure_execute(*GemFolder.gem_program, 'install', *names, '--no-document', '--install-dir', folder,
            mode: :capture, exception: false, env: BUNDLER_VARIABLES.to_h { |variable| [variable, nil] })
          # Warnings of Ruby (e.g. constants of two versions of a default gem) are not the reason
          raise Error, "gems #{names.join(', ')} not downloaded: #{error.lines.grep_v(/: warning: /).join.strip}" unless status.success?
          Dir.glob('*.gem', base: File.join(folder, 'cache')).sort.map { |file| File.join(folder, 'cache', file) }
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
