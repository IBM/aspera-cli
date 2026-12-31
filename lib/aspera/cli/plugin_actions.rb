# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'market_actions'
require_relative 'plugin_skeleton'
require_relative 'plugins/factory'
require_relative 'result'
require_relative 'terminal_formatter'
require_relative '../assert'
require 'fileutils'

module Aspera
  module Cli
    # Mixin for Config plugin: commands `config plugins` (those on markets: see `MarketActions`)
    module PluginActions
      include MarketActions

      class << self
        def included(base) = base.extend(ClassMethods)
      end

      # Class-level DSL methods added to the plugin class that includes this module.
      module ClassMethods
        # Descriptions of arguments used by several commands
        FOLDER_DESCRIPTION = 'Plugin folder (default: folder plugins of the configuration folder)'
        MARKET_DESCRIPTION = 'Name of a declared market, or URL or path of a market (security level low)'
        private_constant :FOLDER_DESCRIPTION, :MARKET_DESCRIPTION

        # Declare the sub-commands of `config plugins`
        def plugins_commands
          commands_under :plugins do
            command :list, description: 'List all plugins, with their version, source (builtin, local or market), market and status'
            command :show, description: 'Show the details of a plugin: source, version, form, capabilities, dependencies, gems, security level',
              arguments: [{name: :name, description: 'Plugin name'}]
            command :create, description: 'Create the skeleton of a new plugin bundle: manifest, commands, spec', security: :low,
              arguments: [
                {name: :name, description: 'Name of the new plugin: lowercase letters, digits, _'},
                {name: :folder, description: FOLDER_DESCRIPTION, mandatory: false, complete: :folder, access: :write}
              ]
            commands_under :market, description: 'Markets of plugins (option plugin, key market)' do
              command :list, description: 'List the declared markets: URL, number of plugins, status'
              command :browse, description: 'List the plugins of a market, or of all declared markets: version, title, families, compatibility, version installed',
                arguments: [{name: :market, description: MARKET_DESCRIPTION, mandatory: false, default: nil}]
              command :show, description: 'Show the manifest of a plugin of a market, its compatibility, the version installed, and its documentation (SKILL.md, else README.md)',
                arguments: [{name: :plugin, description: '<MARKET>/<PLUGIN>, or <PLUGIN> if a single market has it'}]
              command :search, description: 'Find the plugins of the declared markets whose name, title, description or keywords contain all the words',
                arguments: [{name: :words, description: 'Words to find, all of them must match', multiple: true}]
              command :pack, description: 'Write a pack of plugins for a host without access to the markets: plugins, family:<FAMILY>, and their dependencies; engine:<VERSION>: plugin API of the target', security: :low,
                arguments: [
                  {name: :file, description: 'Pack to write (.tgz)', complete: :file, access: :write},
                  {name: :items, description: '<PLUGIN>, <MARKET>/<PLUGIN>, family:<FAMILY>, lock:<FILE>, engine:<VERSION>', multiple: true}
                ]
              command :index, description: 'Validate the bundles of the folder of a market, then write the plugins of its index market.yaml, or check that it is up to date', security: :low,
                arguments: [
                  {name: :folder, description: 'Folder of the market', complete: :folder, access: :write},
                  {name: :mode, description: 'write the index, or only check it (default: write)', mandatory: false, default: :write, allowed: %i[write check]}
                ]
              command :doc, description: 'Write the reference (version, commands, options) in the README.md of the bundles of a plugin folder, between its markers, or check that it is up to date', security: :low,
                arguments: [
                  {name: :folder, description: 'Folder of the market, in option plugin.folder: the code of its bundles is loaded', complete: :folder, access: :write},
                  {name: :mode, description: 'write the reference, or only check it (default: write)', mandatory: false, default: :write, allowed: %i[write check]}
                ]
            end
            command :outdated, description: 'Plugins installed from markets: newer version in their market, installed version withdrawn'
            command :update, description: 'Install the newest compatible version of the plugins installed from markets, or of one (option dry_run: only show them)', security: :low,
              arguments: [{name: :plugin, description: 'Name of an installed plugin (default: all)', mandatory: false, default: nil}]
            command :verify, description: 'Plugins installed from markets: files changed since their installation (SHA-256 of the receipt)'
            command :export, description: 'Write a lock file of the plugins installed from markets: version, commit, SHA-256 of their files',
              arguments: [{name: :file, description: 'Lock file to write', complete: :file, access: :write}]
            command :import, description: 'Install the plugins of a lock file, in its versions, their files checked (option dry_run: only show them)', security: :low,
              arguments: [
                {name: :file, description: 'Lock file to read', complete: :file, access: :read},
                {name: :folder, description: FOLDER_DESCRIPTION, mandatory: false, complete: :folder, access: :write}
              ]
            command :uninstall, description: 'Remove a plugin installed from a market, if no plugin needs it; lists what it leaves (presets, vault entries, cache)', security: :low,
              arguments: [{name: :plugin, description: 'Name of an installed plugin'}]
            command :install, description: 'Install a plugin of a market, and its dependencies (option dry_run: only show them)', security: :low,
              arguments: [
                {name: :plugin, description: '<MARKET>/<PLUGIN>, or <PLUGIN> if a single market has it'},
                {name: :folder, description: FOLDER_DESCRIPTION, mandatory: false, complete: :folder, access: :write}
              ]
            commands_under :family, description: 'Families of plugins of the markets' do
              command :list, description: 'List the families of a market, or of all declared markets, with their plugins',
                arguments: [{name: :market, description: MARKET_DESCRIPTION, mandatory: false, default: nil}]
              command :install, description: 'Install the plugins of a family and their dependencies: all or nothing (option dry_run: only show them)', security: :low,
                arguments: [
                  {name: :family, description: '<MARKET>/<FAMILY>, or <FAMILY> if a single market declares it'},
                  {name: :folder, description: FOLDER_DESCRIPTION, mandatory: false, complete: :folder, access: :write}
                ]
            end
          end
        end
      end

      def action_plugins_list(**)
        factory = Plugins::Factory.instance
        replaced = factory.replaced_plugins.group_by(&:name)
        # Plugins renamed or moved: from the markets known without network, and the built-in plugins
        superseded = superseded_plugins(offline: true)
        result = factory.listed_plugins.flat_map do |name|
          plugin = factory.registry[name]
          status = factory.status(name)
          # A bundle without commands (e.g. a dependency) has no class to load: no detect, no wizard
          loaded =
            if status.eql?('available') && plugin.commands?
              begin
                factory.usable_class(name, options)
              rescue Cli::Error => e
                # Broken code, or option declared by the engine with another definition: the reason replaces the status
                status = e.message
                nil
              end
            end
          status = "#{status}; #{superseded[name]}" if superseded.key?(name)
          row = {
            plugin:  name,
            version: plugin.version,
            source:  factory.source_of(plugin),
            market:  factory.market_of(plugin),
            status:  status,
            detect:  loaded.nil? ? nil : TerminalFormatter.tick(loaded.respond_to?(:detect)),
            wizard:  loaded.nil? ? nil : TerminalFormatter.tick(loaded.method_defined?(:wizard)),
            path:    plugin.path
          }
          # Plugins of the same name in folders with less priority (e.g. built-in): listed, never loaded
          [row] + replaced.fetch(name, []).map do |other|
            {
              plugin: name, version: other.version, source: factory.source_of(other), market: factory.market_of(other), status: "replaced by #{File.dirname(plugin.path)}",
              detect: nil, wizard: nil, path: other.path
            }
          end
        end
        Result::ObjectList.new(result, fields: %w[plugin version source market status detect wizard])
      end

      def action_plugins_show(name:, **)
        Result::SingleObject.new(Plugins::Factory.instance.describe(name.to_sym))
      end

      def action_plugins_create(name:, folder: nil, **)
        plugin_name = name.downcase
        # The name is inserted in Ruby code and in file names
        Aspera.assert(plugin_name.match?(/\A[a-z][a-z0-9_]*\z/), type: BadArgument) { "plugin name must be lowercase letters, digits and underscores: #{name}" }
        bundle_folder = File.join(folder || plugin_environment.home_folder, plugin_name)
        raise BadArgument, "Already exists: #{bundle_folder}" if File.exist?(bundle_folder)
        files = PluginSkeleton.files(plugin_name)
        files.each do |path, content|
          file = File.join(bundle_folder, path)
          # Not writable by the group or others, whatever the umask: else the plugin is not used
          FileUtils.mkdir_p(File.dirname(file), mode: 0o755)
          File.write(file, content, perm: 0o644)
        end
        Result::Status.new("Created #{bundle_folder}: #{files.keys.join(', ')}")
      end
    end
  end
end
