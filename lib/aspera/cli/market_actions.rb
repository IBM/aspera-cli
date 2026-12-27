# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'info'
require_relative 'preset_manager'
require_relative 'result'
require_relative 'security'
require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../log'
require_relative '../gem_folder'
require_relative '../market/installer'
require_relative '../market/lock'
require_relative '../market/pack'
require_relative '../market/source'
require 'fileutils'

module Aspera
  module Cli
    # Mixin for Config plugin: `config plugins market` and `config plugins family` actions, on the markets of option `plugin` (key `market`).
    # Data only: no code of a market is loaded.
    module MarketActions
      # Key of option `plugin` with the declared markets
      MARKET_KEY = 'market'
      # Files of a bundle that document it, by preference
      DOCUMENTATION_FILES = %w[SKILL.md README.md].freeze

      # Validate the folder of a market, then write the generated part of its index, or check that it is up to date
      def action_plugins_market_index(folder:, mode:, **)
        market = Market::Folder.new(folder)
        errors = market.errors
        raise Cli::Error, "Market #{market.folder} is not valid:\n#{errors.map { |error| "- #{error}" }.join("\n")}" unless errors.empty?
        case mode
        when :write
          plugins = market.write_index
          Result::Status.new("Wrote #{market.index_file}: #{plugins.length} plugin#{'s' unless plugins.length.eql?(1)}")
        when :check
          differences = market.outdated
          unless differences.empty?
            raise Cli::Error, "Index #{market.index_file} is not up to date:\n#{differences.map { |difference| "- #{difference}" }.join("\n")}\n" \
              "Update it: #{Info::CMD_NAME} config plugins market index #{market.folder}"
          end
          Result::Status.new("Index #{market.index_file} is up to date")
        else Aspera.error_unexpected_value(mode)
        end
      end

      # Declared markets: URL, number of plugins (the index is read), status (`ok`, or why the index cannot be read)
      def action_plugins_market_list(**)
        rows = declared_markets.map do |name, declaration|
          row = {market: name, url: declaration['url'], ref: declaration['ref'], path: declaration['path'], trusted: declaration.fetch('trusted', false), plugins: nil, status: 'ok'}
          begin
            with_source(declaration) do |source|
              index = source.index
              row[:plugins] = index.fetch('plugins', []).length
              reason = Market.engine_reason(index, Info::PLUGIN_API_VERSION)
              row[:status] = "incompatible: #{reason}" unless reason.nil?
            end
          rescue Cli::Error, ParameterError => e
            row[:status] = e.message
          end
          row
        end
        Result::ObjectList.new(rows, fields: %w[market url trusted plugins status])
      end

      # Plugins of one market (declared, or given by its URL at level `low`), or of all declared markets
      def action_plugins_market_browse(market: nil, **)
        rows = each_market(market) do |name, source|
          index = source.index
          index.fetch('plugins', []).map { |plugin| browse_row(name, plugin, index) }
        end
        Result::ObjectList.new(rows, fields: %w[market plugin version title families compatible installed])
      end

      # Manifest of a plugin of a market, read from the market (without installation), with its compatibility, the version installed,
      # and its documentation: `SKILL.md` of the bundle, else `README.md`
      def action_plugins_market_show(plugin:, **)
        market, name = market_of_plugin(plugin)
        with_source(declared_markets[market]) do |source|
          entry = source.index.fetch('plugins', []).find { |item| item['name'].eql?(name) }
          raise BadIdentifier.new("plugin of market #{market}", name) if entry.nil?
          manifest_file = "#{name}/#{BundleRegistry::MANIFEST}"
          manifest, error = BundleRegistry.parse_manifest(source.file(manifest_file).to_s, name.to_sym, origin: "market #{market}: #{manifest_file}")
          Log.log.warn { "#{error}: fields of the index shown" } unless error.nil?
          row = browse_row(market, error.nil? ? manifest : entry, source.index)
          documentation_file, documentation = DOCUMENTATION_FILES.lazy.map { |file| [file, source.file("#{name}/#{file}")] }.find { |_, text| !text.nil? }
          Result::SingleObject.new({'market' => market}.merge(error.nil? ? manifest : entry).merge(
            'compatible'         => row[:compatible],
            'installed'          => row[:installed],
            'documentation_file' => documentation_file,
            'documentation'      => documentation
          ))
        end
      end

      # Plugins of the declared markets whose name, title, description or keywords contain all the words (case is ignored)
      def action_plugins_market_search(words:, **)
        words = words.map { |word| word.to_s.downcase }
        rows = each_market(nil) do |name, source|
          index = source.index
          index.fetch('plugins', []).select do |plugin|
            text = [plugin['name'], plugin['title'], plugin['description'], *plugin.fetch('keywords', [])].compact.join("\n").downcase
            words.all? { |word| text.include?(word) }
          end.map { |plugin| browse_row(name, plugin, index) }
        end
        Result::ObjectList.new(rows, fields: %w[market plugin version title description compatible installed])
      end

      # Install a plugin of a market and its dependencies in a plugin folder (with option `dry_run`: only the plan)
      def action_plugins_install(plugin:, folder: nil, **)
        install_plan(folder) { |installer| installer.plan(plugin) }
      end

      # Install the plugins of a family and their dependencies: all or nothing (with option `dry_run`: only the plan)
      def action_plugins_family_install(family:, folder: nil, **)
        install_plan(folder) { |installer| installer.family_plan(family) }
      end

      # Pack for a host without access to the markets (air gap): plugins, families, and their dependencies, from the declared markets.
      # Items: `<PLUGIN>` or `<MARKET>/<PLUGIN>`, `family:<FAMILY>` (or `family:<MARKET>/<FAMILY>`), `lock:<FILE>` (the versions of a lock file, see `export`),
      # `engine:<VERSION>` (plugin API of the target host, default: this one)
      def action_plugins_market_pack(file:, items:, **)
        engine = Info::PLUGIN_API_VERSION
        plugins = []
        families = []
        locks = []
        items.each do |item|
          case item
          when /\Aengine:(.+)\z/ then engine = Regexp.last_match(1)
          when /\Afamily:(.+)\z/ then families.push(Regexp.last_match(1))
          when /\Alock:(.+)\z/ then locks.push(read_lock(Regexp.last_match(1)))
          else plugins.push(item)
          end
        end
        raise BadArgument, "engine:#{engine}: not a version" unless Gem::Version.correct?(engine)
        raise BadArgument, 'Nothing to pack: give plugins, families with family:<FAMILY>, or lock files with lock:<FILE>' if plugins.empty? && families.empty? && locks.empty?
        with_markets do |sources, declarations|
          installer = Market::Installer.new(markets: sources, declarations: declarations, folder: nil, registry: nil, reserved: reserved_plugins, engine: engine)
          plugins.concat(locks.flat_map { |lock| pin_lock(installer, lock, declarations) })
          steps = []
          (plugins.map { |plugin| installer.plan(plugin) } + families.map { |family| installer.family_plan(family) }).flatten.each do |step|
            steps.push(step) unless steps.any? { |other| other.name.eql?(step.name) && other.market.eql?(step.market) }
          end
          sha256 = Market::Pack.write(file, steps: steps, installer: installer)
          Result::SingleObject.new({'file' => file, 'sha256' => sha256, 'engine' => engine, 'plugins' => steps.map { |step| "#{step.market}/#{step.name} #{step.version}" }})
        end
      end

      # Plugins installed from markets, against their market: newer version (compatible or why not), installed version withdrawn
      def action_plugins_outdated(**)
        superseded = superseded_plugins(offline: false)
        with_markets(required: false) do |sources, declarations|
          rows = installed_from_markets.map do |plugin|
            row = installer_in(File.dirname(plugin.path), sources, declarations).outdated(plugin)
            superseded.key?(plugin.name) ? row.merge(status: "#{row[:status]}; #{superseded[plugin.name]}") : row
          end
          Result::ObjectList.new(rows, fields: %w[plugin market installed available status])
        end
      end

      # Install the newest compatible version of the plugins installed from markets, or of one (option `dry_run`: only the plan)
      def action_plugins_update(plugin: nil, **)
        plugins = installed_from_markets
        unless plugin.nil?
          plugins = plugins.select { |item| item.name.to_s.eql?(plugin) }
          raise BadIdentifier.new('plugin installed from a market', plugin) if plugins.empty?
        end
        with_markets do |sources, declarations|
          steps = plugins.flat_map do |installed|
            installer = installer_in(File.dirname(installed.path), sources, declarations)
            status = installer.outdated(installed)
            Log.log.warn { "Plugin #{installed.name}: #{status[:status]}" } if status[:status].include?('withdrawn') || status[:status].include?('not installable')
            next [] unless status[:update]
            plan = installer.plan("#{status[:market]}/#{installed.name}")
            options.get_option(:dry_run) ? plan : installer.install(plan)
          end
          changed = !options.get_option(:dry_run) && steps.any? { |step| !step.action.eql?(:keep) }
          Log.log.warn { 'Restart the processes of ascli that last (e.g. mcp server): Ruby loads the code of a plugin once' } if changed
          Result::ObjectList.new(steps.map(&:to_h), fields: %w[name market version action folder])
        end
      end

      # Files of the plugins installed from markets changed since their installation (SHA-256 of the receipts)
      def action_plugins_verify(**)
        rows = installed_from_markets.map do |plugin|
          changes = Market::Installer.changes(plugin)
          {plugin: plugin.name.to_s, market: (Market::Receipt.read(plugin.path) || {})['market'], status: changes.empty? ? 'ok' : changes.join(', ')}
        end
        Result::ObjectList.new(rows, fields: %w[plugin market status])
      end

      # Lock file of the plugins installed from markets: their versions, commits and the SHA-256 of their files
      def action_plugins_export(file:, **)
        plugins = installed_from_markets
        File.write(file, Market::Lock.of(plugins).to_yaml)
        Result::Status.new("Wrote #{file}: #{plugins.length} plugin#{'s' unless plugins.length.eql?(1)}")
      end

      # Install the plugins of a lock file, in the versions of the lock file, their files checked (option `dry_run`: only the plan)
      def action_plugins_import(file:, folder: nil, **)
        lock = read_lock(file)
        install_plan(folder) do |installer|
          steps = []
          pin_lock(installer, lock, declared_markets).each do |plugin|
            installer.plan(plugin).each { |step| steps.push(step) unless steps.any? { |other| other.name.eql?(step.name) } }
          end
          steps
        end
      end

      # Remove a plugin installed from a market (bundle with a receipt), not needed by another plugin.
      # What it leaves is listed, not removed: its default preset, its options in presets, the references to the vault in them, its entries in the cache.
      def action_plugins_uninstall(plugin:, **)
        name = plugin.to_sym
        registry = Plugins::Factory.instance.registry
        found = registry[name]
        raise BadIdentifier.new('plugin', plugin) if found.nil?
        receipt = found.bundle? ? Market::Receipt.read(found.path) : nil
        raise Cli::Error, "Plugin #{name} is not installed from a market (no receipt in #{found.path}): not removed" if receipt.nil?
        dependents = registry.names.select { |other| !other.eql?(name) && registry[other].depends.include?(name) }
        raise Cli::Error, "Plugin #{name} is needed by: #{dependents.join(', ')}: not removed" unless dependents.empty?
        left = leftovers(found)
        Market::Installer.lock(File.dirname(found.path)) { FileUtils.rm_rf(found.path) }
        Result::SingleObject.new({'removed' => found.path, 'market' => receipt['market'], 'version' => receipt['version'], 'left' => left})
      end

      # Families of one market, or of all declared markets, with their plugins
      def action_plugins_family_list(market: nil, **)
        rows = each_market(market) do |name, source|
          index = source.index
          index.fetch('families', []).map do |family|
            members = index.fetch('plugins', []).select { |plugin| plugin.fetch('families', []).include?(family['name']) }.map { |plugin| plugin['name'] }
            {market: name, family: family['name'], title: family['title'], description: family['description'], plugins: members}
          end
        end
        Result::ObjectList.new(rows, fields: %w[market family title plugins])
      end

      # Check periodically (option `version_check_days`, as for the gem) the plugins installed from markets on the network (GitHub, archive on `https:`):
      # a warning lists those with a newer compatible version. Plugins of local markets (folder, archive file) are not checked. A failure is a warning.
      # @return [nil]
      def periodic_check_plugin_updates
        plugins = installed_from_markets
        return if plugins.empty?
        markets = declared_markets.select { |_, declaration| Market.remote?(declaration) }
        plugins = plugins.select { |plugin| markets.key?((Market::Receipt.read(plugin.path) || {})['market']) }
        return if plugins.empty? || !check_due?('plugin_updates_last_check')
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

      # Plugins renamed or moved (field `replaces` of a manifest): a plugin installed from a market whose name a plugin of the markets replaces
      # (`<NAME>` in the same market, or `<MARKET>/<NAME>`), a local or installed plugin whose name a built-in plugin replaces
      # @param offline [Boolean] `true`: the markets are read without network (see `market_suggestion`)
      # @return [Hash{Symbol => String}] Why each plugin is superseded, with how to remove it, by name
      def superseded_plugins(offline:)
        factory = Plugins::Factory.instance
        registry = factory.registry
        plugins = registry.names.map { |name| registry[name] }
        builtins, others = plugins.partition { |plugin| factory.builtin?(plugin) }
        result = {}
        others.each do |plugin|
          by = builtins.find { |builtin| builtin.replaces.any? { |former| former.split(BundleRegistry::MARKET_SEPARATOR).last.eql?(plugin.name.to_s) } }
          result[plugin.name] = "superseded by built-in plugin #{by.name}: #{removal_hint(plugin)}" unless by.nil?
        end
        installed = others.filter_map do |plugin|
          receipt = plugin.bundle? ? Market::Receipt.read(plugin.path) : nil
          [plugin, receipt['market']] unless receipt.nil?
        end
        return result if installed.empty?
        indexes = declared_markets.filter_map do |name, declaration|
          source = market_source(declaration, offline: offline)
          [name, source.index]
        rescue Aspera::Error => e
          Log.log.debug { "Market #{name} not read: #{e.message}" }
          nil
        ensure
          source&.cleanup
        end.to_h
        indexes.each do |market, index|
          index.fetch('plugins', []).each do |entry|
            entry.fetch('replaces', []).each do |former|
              *label, old = former.split(BundleRegistry::MARKET_SEPARATOR)
              # Market of the former plugin: the same, or the one named (declaration, or name of its index)
              owners = label.empty? ? [market] : indexes.select { |key, other| key.eql?(label.first) || other['name'].eql?(label.first) }.keys
              installed.each do |plugin, plugin_market|
                next unless plugin.name.to_s.eql?(old) && owners.include?(plugin_market) && !(plugin_market.eql?(market) && entry['name'].eql?(old))
                result[plugin.name] ||= "superseded by #{market}/#{entry['name']}: install it, then #{removal_hint(plugin)}"
              end
            end
          end
        end
        result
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

      private

      # Make a plan of installation with the markets of option `plugin`, then install it (unless option `dry_run`)
      # @param folder [String, nil] Plugin folder, `nil`: folder `plugins` of the configuration folder
      # @yieldparam installer [Market::Installer] Installer
      # @yieldreturn [Array<Market::Installer::Step>] Plan
      # @return [Result::ObjectList] Plugins of the plan, with their action
      def install_plan(folder)
        folder = File.expand_path(folder || home_plugins_folder)
        Log.log.warn { "Folder #{folder} is not in option plugin.folder: its plugins are not used" } unless plugin_folders.any? { |configured| File.expand_path(configured).eql?(folder) }
        with_markets do |sources, declarations|
          installer = Market::Installer.new(markets: sources, declarations: declarations, folder: folder, registry: Plugins::Factory.instance.registry, reserved: reserved_plugins)
          steps = yield(installer)
          steps = installer.install(steps) unless options.get_option(:dry_run)
          # A plugin installed that replaces another one (renamed, moved): how to remove the former
          steps.reject { |step| step.action.eql?(:keep) }.each do |step|
            installer.candidate(step.market, step.name, step.version).fetch('replaces', []).each do |former|
              old = Plugins::Factory.instance.registry[former.split(BundleRegistry::MARKET_SEPARATOR).last.to_sym]
              next if old.nil? || Plugins::Factory.instance.builtin?(old) || old.name.to_s.eql?(step.name)
              Log.log.warn { "Plugin #{step.name} replaces plugin #{old.name}: #{removal_hint(old)}" }
            end
          end
          missing = installer.missing_gems(steps)
          unless missing.empty?
            # Gems in a pack (air gap): installed from its `.gem` files, without network
            packs = steps.map(&:market).uniq.filter_map { |market| sources[market] }.grep(Market::Archive)
              .map { |pack| [pack, Dir.glob("#{Market::Pack::GEMS}/*.gem", base: pack.extracted.folder).sort] }.reject { |_, files| files.empty? }
            if packs.empty?
              Log.log.warn { "Plugins need gems: #{missing.join(', ')}: execute: #{GemFolder.install_command(missing)}" }
            else
              packs.each do |pack, files|
                Log.log.warn { "Plugins need gems: #{missing.join(', ')}: in the pack: extract them: tar -xzf #{pack.url} #{Market::Pack::GEMS}, then execute: #{GemFolder.install_command(files, local: true)}" }
              end
            end
          end
          Result::ObjectList.new(steps.map(&:to_h), fields: %w[name market version action folder])
        end
      end

      # Sources of the declared markets, cleaned up after the block; errors of the markets are errors of the command
      # @param required [Boolean] `true`: at least one market must be declared
      # @yieldparam sources      [Hash{String => Object}] Sources, by name of declaration
      # @yieldparam declarations [Hash{String => Hash}]   Declarations, by name
      # @return [Object] Result of the block
      # @raise [BadArgument] If no market is declared
      def with_markets(required: true)
        declarations = declared_markets
        raise BadArgument, 'No market declared: option plugin, key market' if required && declarations.empty?
        sources = declarations.transform_values { |declaration| market_source(declaration) }
        begin
          yield(sources, declarations)
        rescue ParameterError, Cli::Error
          raise
        rescue Aspera::Error => e
          raise Cli::Error, e.message
        ensure
          sources.each_value(&:cleanup)
        end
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

      # @param plugin [BundleRegistry::Plugin] Registered plugin
      # @return [Array<String>] What the plugin leaves when it is removed: default preset, its options in presets (options declared by its files),
      #   references to the vault in them, entries of the cache (persistency) whose identifier starts with its name
      def leftovers(plugin)
        left = []
        default = begin
          presets.plugin_default_name(plugin.name)
        rescue Cli::Error
          nil
        end
        left.push("default preset #{default}") unless default.nil?
        option_names = []
        if plugin.commands?
          begin
            option_names = Plugins::Factory.instance.plugin_class(plugin.name).option_specs.values
              .select { |option| !option.origin.nil? && Plugins::Factory.instance.registry.plugin_of_file(option.origin)&.name.eql?(plugin.name) }
              .map { |option| option.name.to_s }
          rescue Cli::Error => e
            left.push("options in presets not listed: #{e.message}")
          end
        end
        presets.config_presets.each do |preset, values|
          next if [PresetManager::Key::CONFIG, PresetManager::Key::DEFAULTS].include?(preset) || !values.is_a?(Hash)
          keys = preset.eql?(default) ? values.keys.map(&:to_s) : values.keys.map(&:to_s) & option_names
          next if keys.empty?
          left.push("options #{keys.join(', ')} in preset #{preset}") unless preset.eql?(default)
          keys.each do |key|
            value = values[key]
            # The reference is masked in the output when the option is a secret: preset and option only
            left.push("reference to the vault: preset #{preset}, option #{key}") if value.is_a?(String) && value.start_with?('@vault:')
          end
        end
        left.concat(persistency.current_items("#{plugin.name}_").keys.sort.map { |id| "cache entry #{id}" })
      end

      # @param plugin [BundleRegistry::Plugin] Plugin of a plugin folder
      # @return [String] How to remove it: `config plugins uninstall` if installed from a market, else its path
      def removal_hint(plugin)
        return "uninstall it: #{Info::CMD_NAME} config plugins uninstall #{plugin.name}" if plugin.bundle? && !Market::Receipt.read(plugin.path).nil?
        "remove #{plugin.path}"
      end

      # @param file [String] Lock file
      # @return [Hash] Lock file, checked
      # @raise [Cli::Error] If it cannot be read
      def read_lock(file)
        Market::Lock.read(file)
      rescue Aspera::Error => e
        raise Cli::Error, e.message
      end

      # Impose the versions of a lock file to the installer
      # @param installer    [Market::Installer] Installer
      # @param lock         [Hash]              Lock file
      # @param declarations [Hash]              Declarations of the markets
      # @return [Array<String>] Plugins of the lock file, `<MARKET>/<NAME>`
      # @raise [Cli::Error] If a market of the lock file is not declared
      def pin_lock(installer, lock, declarations)
        lock['plugins'].map do |plugin|
          raise Cli::Error, "Market #{plugin['market']} of the lock file is not declared: declare it, e.g. --plugin.market.#{plugin['market']}.url=#{plugin['url']}" unless declarations.key?(plugin['market'])
          installer.pin(plugin['name'], plugin['version'], files: plugin['files'])
          "#{plugin['market']}/#{plugin['name']}"
        end
      end

      # @return [Hash{String => Hash}] Declarations of the markets of option `plugin`, by name
      def declared_markets
        markets = (options.get_option(:plugin) || {}).transform_keys(&:to_s)[MARKET_KEY] || {}
        markets.to_h { |name, declaration| [name.to_s, declaration.transform_keys(&:to_s)] }
      end

      # @param declaration [Hash]    Declaration of a market
      # @param offline     [Boolean] `true`: no network, answers of the cache only
      # @return [Market::Folder, Market::Archive, Market::Github] Source of the market
      def market_source(declaration, offline: false)
        source = Market.source(declaration, cache: persistency, offline: offline)
        # The token of the market goes to the API of GitHub, not to the URL of the repository
        Security.instance.service_url(source.api_url, from: source.url) if source.is_a?(Market::Github)
        source
      end

      # @param declaration [Hash] Declaration of a market
      # @yieldparam source [Market::Folder, Market::Archive, Market::Github] Source of the market, cleaned up after the block
      # @return [Object] Result of the block
      # @raise [Cli::Error] If the market cannot be read
      def with_source(declaration)
        source = market_source(declaration)
        yield(source)
      rescue ParameterError, Cli::Error
        raise
      rescue Aspera::Error => e
        raise Cli::Error, e.message
      ensure
        source&.cleanup
      end

      # @param market [String, nil] Name of a declared market, or URL or path of a market (level `low`: not declared), `nil` for all declared markets
      # @yieldparam name   [String] Name of the market, or its URL
      # @yieldparam source [Object] Source of the market
      # @yieldreturn [Array<Hash>] Rows of the market
      # @return [Array<Hash>] Rows of the markets: for all markets, a market that cannot be read is skipped with a warning
      def each_market(market)
        markets = declared_markets
        unless market.nil?
          unless markets.key?(market)
            # A name has no `/`, `:` nor `.`: else a URL or a path, not declared, so without token
            raise BadArgument, "No market #{market}, declared: #{markets.keys.join(', ')}" unless market.match?(%r{[/:.\\]})
            Security.instance.check_level(:low, "market given by URL or path: #{market}")
            return with_source({'url' => market}) { |source| yield(market, source) }
          end
          return with_source(markets[market]) { |source| yield(market, source) }
        end
        markets.flat_map do |name, declaration|
          with_source(declaration) { |source| yield(name, source) }
        rescue Cli::Error, ParameterError => e
          Log.log.warn { "Market #{name} is not read: #{e.message}" }
          []
        end
      end

      # @param text [String] `<MARKET>/<PLUGIN>`, or `<PLUGIN>`: looked up in the declared markets
      # @return [Array(String, String)] Name of the market, and of the plugin
      # @raise [BadArgument] If the market is not declared, or the plugin is in several markets
      # @raise [BadIdentifier] If no market has the plugin
      def market_of_plugin(text)
        markets = declared_markets
        market, name = text.split(BundleRegistry::MARKET_SEPARATOR, 2)
        unless name.nil?
          raise BadArgument, "No market #{market}, declared: #{markets.keys.join(', ')}" unless markets.key?(market)
          return [market, name]
        end
        name = market
        found = each_market(nil) do |market_name, source|
          source.index.fetch('plugins', []).any? { |plugin| plugin['name'].eql?(name) } ? [market_name] : []
        end
        raise BadIdentifier.new('plugin of the markets', name) if found.empty?
        raise BadArgument, "Plugin #{name} is in several markets: #{found.join(', ')}: use <MARKET>/#{name}" if found.length > 1
        [found.first, name]
      end

      # @param market [String] Name of the market
      # @param plugin [Hash]   Entry of the index, or manifest
      # @param index  [Hash]   Index of the market
      # @return [Hash] Row of `browse`: compatibility with the plugin API of this engine (Boolean: of the market, and of a version of the plugin),
      #   version installed (or its source: `builtin`, `local`)
      def browse_row(market, plugin, index)
        factory = Plugins::Factory.instance
        installed = factory.registry[plugin['name'].to_sym]
        compatible =
          begin
            Market.engine_reason(index, Info::PLUGIN_API_VERSION).nil? &&
              [plugin, *plugin.fetch('versions', [])].any? { |item| BundleRegistry.requirement(item['engine'].to_s).satisfied_by?(Gem::Version.new(Info::PLUGIN_API_VERSION)) }
          rescue Gem::Requirement::BadRequirementError
            false
          end
        {
          market:      market,
          plugin:      plugin['name'],
          version:     plugin['version'],
          title:       plugin['title'],
          families:    plugin.fetch('families', []),
          compatible:  compatible,
          installed:   installed.nil? ? nil : installed.version || factory.source_of(installed),
          description: plugin['description']
        }
      end
    end
  end
end
