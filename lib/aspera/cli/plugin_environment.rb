# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'info'
require_relative 'plugins/factory'
require_relative 'security'
require_relative 'special_values'
require_relative '../bundle_registry'
require_relative '../environment'
require_relative '../gem_folder'
require_relative '../log'
require_relative '../market/installer'
require_relative '../market/receipt'
require_relative '../market/source'

module Aspera
  module Cli
    # Where the plugins come from, by option `plugin`: plugin folders (key `folder`) and markets (key `market`).
    # Used by `Runner` before the command, and by the commands `config plugins`.
    class PluginEnvironment
      # Key of option `plugin` with the declared markets
      MARKET_KEY = 'market'
      # Key of option `plugin` with the plugin folders
      FOLDER_KEY = 'folder'
      # Folder of plugins, in the configuration folder
      HOME_FOLDER_NAME = 'plugins'
      private_constant :HOME_FOLDER_NAME

      # @param context [Context] Context of the command
      def initialize(context)
        @context = context
      end

      # Add the folders of option `plugin.folder` to the plugin lookup: `DEF` is the folder `plugins` of the configuration folder,
      # and the gem folder of the configuration folder to the gem path (see `GemFolder`), at security level `low` only, as these plugins.
      # Called once options are final, before plugins are looked up: the last folder has priority.
      # @return [nil]
      def add_lookup_folders
        home_plugins = home_folder
        # Before 4.30, this folder was always used: plugins there would silently stop working
        unused_home = !folders.include?(home_plugins) && Dir.glob(["*#{Environment::RB_EXT}", "*/#{BundleRegistry::MANIFEST}"], base: home_plugins).any?
        Log.log.warn { "Plugins of #{home_plugins} are not used: add #{SpecialValues::DEF} to option plugin.folder" } if unused_home
        folders.each { |f| Plugins::Factory.instance.add_lookup_folder(f, security: :low) }
        # Gems of the plugins: code, as the plugins of these folders
        GemFolder.add(@context.main_folder) if Security.instance.allowed?(:low)
        nil
      end

      # @return [String] Folder `plugins` of the configuration folder (`DEF` of option `plugin.folder`)
      def home_folder = File.join(@context.main_folder, HOME_FOLDER_NAME)

      # @return [Array<String>] Folders of option `plugin.folder` (a single folder may be given as a String), `DEF` replaced by `home_folder`
      def folders
        folders = Array(plugin_option.fetch(FOLDER_KEY, [SpecialValues::DEF]))
        folders.map { |folder| folder.eql?(SpecialValues::DEF) ? home_folder : folder }
      end

      # Check periodically (option `version_check_days`, as for the gem) the plugins installed from markets on the network (GitHub, archive on `https:`):
      # a warning lists those with a newer compatible version. Plugins of local markets (folder, archive file) are not checked. A failure is a warning.
      # @return [nil]
      def check_updates
        plugins = installed_from_markets
        return if plugins.empty?
        markets = declared_markets.select { |_, declaration| Market.remote?(declaration) }
        plugins = plugins.select { |plugin| markets.key?((Market::Receipt.read(plugin.path) || {})['market']) }
        return if plugins.empty? || !@context.update_checker.due?('plugin_updates_last_check')
        sources = {}
        begin
          sources = markets.transform_values { |declaration| market_source(declaration) }
          newer = plugins.filter_map do |plugin|
            status = installer_in(File.dirname(plugin.path), sources, markets).outdated(plugin)
            "#{plugin.name} #{status[:available]} (installed: #{status[:installed]})" if status[:update]
          end
          Log.log.warn { "Newer versions of plugins: #{newer.join(', ')}: execute: #{Info::CMD_NAME} config plugins update" } unless newer.empty?
        rescue StandardError => e
          # Before any command (e.g. without network): never its failure
          Log.log.warn { "Updates of plugins not checked: #{e.class}: #{e.message}" }
        ensure
          sources.each_value(&:cleanup)
        end
        nil
      end

      # Suggestion for the first word of a command that is not a plugin: a plugin of a declared market, read without network
      # (local folders and archives, answers of a GitHub API in the cache); a market that cannot be read so is skipped.
      # @param word [String] First word of the command
      # @return [String, nil] How to install the plugin, `nil` if no market has it
      def market_suggestion(word)
        found = declared_markets.filter_map do |name, declaration|
          source = market_source(declaration, offline: true)
          name if source.index.fetch('plugins', []).any? { |plugin| plugin['name'].eql?(word) }
        rescue Aspera::Error => e
          Log.log.debug { "Market #{name} not read without network: #{e.message}" }
          nil
        ensure
          source&.cleanup
        end
        return if found.empty?
        "plugin #{word} is not installed, it is in market#{'s' if found.length > 1} #{found.join(', ')}: #{Info::CMD_NAME} config plugins install #{found.length.eql?(1) ? found.first : '<MARKET>'}/#{word}"
      end

      # @param folder       [String] Plugin folder
      # @param sources      [Hash]   Sources of the markets
      # @param declarations [Hash]   Declarations of the markets
      # @return [Market::Installer] Installer in the folder
      def installer_in(folder, sources, declarations)
        Market::Installer.new(markets: sources, declarations: declarations, folder: folder, registry: Plugins::Factory.instance.registry, reserved: reserved_plugins)
      end

      # @return [Array<BundleRegistry::Plugin>] Registered bundles installed from a market (with a receipt), by name
      def installed_from_markets
        registry = Plugins::Factory.instance.registry
        registry.names.map { |name| registry[name] }.select { |plugin| plugin.bundle? && !Market::Receipt.read(plugin.path).nil? }
      end

      # @return [Array<Symbol>] Names of the plugins of the gem, used or replaced: refused for an installation
      def reserved_plugins
        factory = Plugins::Factory.instance
        (factory.registry.names.map { |name| factory.registry[name] } + factory.registry.replaced).select { |item| factory.builtin?(item) }.map(&:name).uniq
      end

      # @return [Hash{String => Hash}] Declarations of the markets of option `plugin`, by name
      def declared_markets
        markets = plugin_option[MARKET_KEY] || {}
        markets.to_h { |name, declaration| [name.to_s, declaration.transform_keys(&:to_s)] }
      end

      # @param declaration [Hash]    Declaration of a market
      # @param offline     [Boolean] `true`: no network, answers of the cache only
      # @return [Market::Folder, Market::Archive, Market::Github] Source of the market
      def market_source(declaration, offline: false)
        source = Market.source(declaration, cache: @context.persistency, offline: offline)
        # The token of the market goes to the API of GitHub, not to the URL of the repository
        Security.instance.service_url(source.api_url, from: source.url) if source.is_a?(Market::Github)
        source
      end

      private

      # @return [Hash{String => Object}] Value of option `plugin`
      def plugin_option = (@context.options.get_option(:plugin) || {}).transform_keys(&:to_s)
    end
  end
end
