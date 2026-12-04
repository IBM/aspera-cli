# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'log'
require_relative 'write_access'
require 'rbconfig'

module Aspera
  # Folder of the gems of plugins (field `gems` of a manifest), apart from the gems of Ruby: `<MAIN_FOLDER>/gems/<RUBY_ABI>`.
  # One folder for each version of the ABI of Ruby, as `Gem.user_dir`: a native extension is built for one
  # (e.g. the Ruby of the system and the one of the portable package use the same main folder).
  # Added to the gem path at start (after the other folders: a gem of Ruby has priority), with the gem path set by a launcher (`GEM_HOME`, `GEM_PATH`).
  module GemFolder
    # Sub-folder of the main folder
    NAME = 'gems'

    class << self
      # @return [String, nil] Gem folder in the gem path, `nil` if none (not added, or with Bundler)
      attr_reader :folder

      # @param main_folder [String] Main folder of the tool (option `home`)
      # @return [String] Gem folder of the main folder, for the running Ruby
      def path(main_folder) = File.join(main_folder, NAME, RbConfig::CONFIG['ruby_version'])

      # Add the gem folder of a main folder to the gem path: not with Bundler (only the gems of the Gemfile can be loaded), nor if another user can write it.
      # @param main_folder [String] Main folder of the tool (option `home`)
      # @return [nil]
      def add(main_folder)
        folder = path(main_folder)
        if bundler?
          Log.log.warn { "Gems of #{folder} cannot be loaded with Bundler: add them to the Gemfile" } if File.directory?(folder) && !Dir.empty?(folder)
          return
        end
        reason = File.exist?(folder) ? WriteAccess.reason(folder, recursive: true) : nil
        unless reason.nil?
          Log.log.warn { "Gem folder #{folder} is not used: #{reason}" }
          return
        end
        @folder = folder
        Gem.paths = {'GEM_HOME' => Gem.dir, 'GEM_PATH' => [*Gem.path, folder].join(File::PATH_SEPARATOR)} unless Gem.path.include?(folder)
        nil
      end

      # @param gems  [Array<String>] Names of gems, or paths of `.gem` files
      # @param local [Boolean]       `true`: from the `.gem` files given, without network (`--local`)
      # @return [String] Command that installs the gems in the gem folder with the running Ruby, `gem install` if no gem folder (e.g. with Bundler)
      def install_command(gems, local: false)
        flags = local ? ['--local'] : []
        return ['gem', 'install', *flags, *gems].map { |arg| quote(arg) }.join(' ') if @folder.nil?
        [*gem_program, 'install', *flags, '--install-dir', @folder, *gems].map { |arg| quote(arg) }.join(' ')
      end

      # @return [Array<String>] The script `gem` of RubyGems of the running Ruby, run by it: also on Windows (no `gem.cmd`), without the `PATH`; else `gem`
      def gem_program
        gem_script = File.join(RbConfig::CONFIG['bindir'], 'gem')
        File.exist?(gem_script) ? [RbConfig.ruby, gem_script] : ['gem']
      end

      private

      # @return [Boolean] `true` when run with Bundler
      def bundler? = !!defined?(::Bundler) && ENV.key?('BUNDLE_GEMFILE')

      # @param arg [String] Argument of a command
      # @return [String] The argument, in double quotes if it has a space: same syntax in the shells of Unix and in `cmd` of Windows
      def quote(arg) = arg.match?(/\s/) ? "\"#{arg}\"" : arg
    end
  end
end
