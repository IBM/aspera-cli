# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative 'github'
require_relative 'folder'
require_relative 'receipt'
require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../cli/info'
require_relative '../log'
require 'fileutils'
require 'securerandom'
require 'time'

module Aspera
  module Market
    # Installation of plugins of markets in a plugin folder.
    # `plan` resolves a plugin and its dependencies (dependencies first): a dependency is in the same market, or in the market it names (`<MARKET>/<NAME>`);
    # a dependency already registered in a version that meets the requirement is kept.
    # Refused: a plugin not compatible with the plugin API of the engine, the name of a plugin of the gem, a plugin of the same name in another plugin folder,
    # a bundle (or single file) of the same name without receipt (it belongs to the user), or installed from another market.
    # `install` copies each bundle (no hidden file, no link) to a temporary folder of the plugin folder, writes its receipt, then renames it into place:
    # never a half-installed bundle. The plugin folder is locked during the installation: a second installation waits.
    class Installer
      # A plugin to install, or kept
      # @!attribute name    [String] Name of the plugin
      # @!attribute market  [String, nil] Name of the declaration of its market, `nil` for a plugin kept that is not from a market
      # @!attribute version [String, nil] Version
      # @!attribute action  [Symbol] `:install`, `:replace` (another version installed from the same market), `:keep`
      # @!attribute folder  [String] Plugin folder of the plugin
      # @!attribute commit  [String, nil] Commit of the version, for a version of `versions` of the index; `nil`: version of the entry of the index
      Step = Data.define(:name, :market, :version, :action, :folder, :commit)

      # Lock file of a plugin folder during an installation
      LOCK_FILE = '.install.lock'
      # Key of the other versions of a plugin in its entry of the index
      VERSIONS = Folder::VERSIONS

      class << self
        # Hold the lock of a plugin folder during the block: another installation, or removal, in the same folder waits
        # @param folder [String] Plugin folder, existing
        # @return [Object] Result of the block
        def lock(folder)
          File.open(File.join(folder, LOCK_FILE), File::RDWR | File::CREAT, 0o644) do |file|
            file.flock(File::LOCK_EX)
            yield
          end
        end

        # @param plugin [BundleRegistry::Plugin] Bundle installed from a market (receipt)
        # @return [Array<String>] Files of the bundle changed, added or removed since the installation (SHA-256 of the receipt), empty if none
        def changes(plugin) = differences((Receipt.read(plugin.path) || {}).fetch('files', {}), Receipt.checksums(plugin.path))

        # @param expected [Hash{String => String}] SHA-256 of files expected, by path
        # @param actual   [Hash{String => String}] SHA-256 of files found, by path
        # @return [Array<String>] Files changed, added or removed
        def differences(expected, actual)
          changed = expected.keys.select { |path| actual.key?(path) && !actual[path].eql?(expected[path]) }
          [*changed.map { |path| "changed: #{path}" }, *(actual.keys - expected.keys).map { |path| "added: #{path}" }, *(expected.keys - actual.keys).map { |path| "removed: #{path}" }]
        end
      end

      # @param markets      [Hash{String => Object}] Sources of the declared markets (`Market.source`), by name of declaration
      # @param folder       [String, nil]            Plugin folder where plugins are installed; `nil` for a plan of another host (pack): nothing is kept, no folder is checked
      # @param registry     [BundleRegistry, nil]    Registered plugins: of the plugin folders and of the gem; `nil` with `folder` `nil`
      # @param reserved     [Array<Symbol>]          Names of the plugins of the gem
      # @param declarations [Hash{String => Hash}]   Declarations of the markets (`url`, `ref`), for the receipts
      # @param engine       [String]                 Version of the plugin API of the engine that loads the plugins (of another host for a pack)
      def initialize(markets:, folder:, registry:, reserved:, declarations: {}, engine: Cli::Info::PLUGIN_API_VERSION)
        @markets = markets
        # Versions imposed, by name of plugin (lock file), and the SHA-256 of their files, see `pin`
        @pins = {}
        @folder = folder.nil? ? nil : File.expand_path(folder)
        @registry = registry
        @reserved = reserved.map(&:to_s)
        @declarations = declarations
        @engine = engine
        @indexes = {}
      end

      # @param market [String] Name of a declared market
      # @return [Hash] Index of the market, read once
      def index(market) = @indexes[market] ||= @markets.fetch(market).index

      # @param market [String] Name of a declared market
      # @param name   [String] Name of a plugin
      # @return [Hash] Entry of the plugin in the index of the market
      # @raise [Error] If the market has no such plugin
      def entry(market, name)
        found = index(market).fetch('plugins', []).find { |plugin| plugin['name'].eql?(name) }
        raise Error, "market #{market} has no plugin #{name}" if found.nil?
        found
      end

      # @param market [String] Name of a declared market
      # @param name   [String] Name of a plugin
      # @return [Array<Hash>] Versions of the plugin in the market, newest first: entry of the index without `versions`,
      #   and each of its `versions` (fields of the entry, those of the version: `version`, `engine`, `commit`, `depends`, `gems`)
      def candidates(market, name)
        found = entry(market, name)
        current = found.except(VERSIONS)
        [current, *found.fetch(VERSIONS, []).map { |version| current.except('depends', 'gems').merge(version) }].sort_by { |item| Gem::Version.new(item['version']) }.reverse
      end

      # @param market  [String] Name of a declared market
      # @param name    [String] Name of a plugin
      # @param version [String] Version
      # @return [Hash] This version of the plugin, see `candidates`
      # @raise [Error] If the market has not this version
      def candidate(market, name, version)
        found = candidates(market, name).find { |item| item['version'].eql?(version) }
        raise Error, "market #{market} has no version #{version} of plugin #{name}" if found.nil?
        found
      end

      # @param step [Step] Plugin of a plan, not kept
      # @return [String] Folder of the bundle of this version in its market (a commit is extracted)
      def bundle_folder(step)
        source = @markets.fetch(step.market)
        return File.join(source.extracted.folder, step.name) if step.commit.nil?
        source.bundle_at(step.name, step.commit)
      end

      # @param plugin [String] `<MARKET>/<PLUGIN>`, or `<PLUGIN>` if a single market has it
      # @return [Array<Step>] The plugin and its dependencies, dependencies first
      # @raise [Error] If the plugin, or a dependency, cannot be installed
      def plan(plugin)
        market, name = locate(plugin)
        steps = []
        resolve(market, name, nil, steps, [])
        steps
      end

      # Impose the version of a plugin (and of a dependency) for the next plans, and check its files when it is installed (lock file)
      # @param name    [String]                     Name of the plugin
      # @param version [String]                     Version
      # @param files   [Hash{String => String}, nil] SHA-256 of each file, by path relative to the bundle, `nil`: not checked
      # @return [nil]
      def pin(name, version, files: nil)
        @pins[name] = {version: version, files: files}
        nil
      end

      # All or nothing: the plan of every member is made before any installation, a member that cannot be installed (e.g. not compatible) fails the plan.
      # @param family [String] `<MARKET>/<FAMILY>`, or `<FAMILY>` if a single market declares it
      # @return [Array<Step>] The plugins of the family (that declare it in their manifest) and their dependencies, dependencies first
      # @raise [Error] If the family is not found, has no plugin, or a plugin cannot be installed
      def family_plan(family)
        label, name = family.split(BundleRegistry::MARKET_SEPARATOR, 2)
        if name.nil?
          name = label
          found = @markets.keys.select { |market| index(market).fetch('families', []).any? { |item| item['name'].eql?(name) } }
          raise Error, "no market has family #{name}" if found.empty?
          raise Error, "family #{name} is in several markets: #{found.join(', ')}: use <MARKET>/#{name}" if found.length > 1
          market = found.first
        else
          market = market_named(label)
          raise Error, "market #{market} has no family #{name}" unless index(market).fetch('families', []).any? { |item| item['name'].eql?(name) }
        end
        members = index(market).fetch('plugins', []).select { |plugin| plugin.fetch('families', []).include?(name) }.map { |plugin| plugin['name'] }
        raise Error, "family #{name} of market #{market} has no plugin" if members.empty?
        steps = []
        members.each { |member| resolve(market, member, nil, steps, []) }
        steps
      end

      # Install the plugins of a plan, the plugin folder locked: the action of each plugin is checked again once the lock is held
      # (e.g. installed by another installation in the meantime: kept)
      # @param steps [Array<Step>] Plan
      # @return [Array<Step>] Plan, with the actions done
      # @raise [Error] If a plugin cannot be installed: the plugins before it are installed
      def install(steps)
        FileUtils.mkdir_p(@folder, mode: 0o755)
        lock do
          steps.map do |step|
            next step if step.action.eql?(:keep)
            step = step.with(action: action(step.market, step.name, candidate(step.market, step.name, step.version)))
            install_bundle(step) unless step.action.eql?(:keep)
            step
          end
        end
      end

      # Status of a plugin installed from a market, against the index of its market
      # @param plugin [BundleRegistry::Plugin] Bundle installed from a market (receipt)
      # @return [Hash] `plugin`, `market`, `installed` (version), `available` (version of the market), `update` (`true` if a newer compatible version
      #   can be installed), `status`: `up to date`, `newer version`, why the newer version cannot be installed, the installed version withdrawn, the market not declared
      def outdated(plugin)
        receipt = Receipt.read(plugin.path) || {}
        market = receipt['market']
        result = {plugin: plugin.name.to_s, market: market, installed: receipt['version'], available: nil, update: false}
        return result.merge(status: "market #{market} is not declared") unless @markets.key?(market)
        name = plugin.name.to_s
        return result.merge(status: "no longer in market #{market}") unless index(market).fetch('plugins', []).any? { |item| item['name'].eql?(name) }
        market_reason = Market.engine_reason(index(market), @engine)
        return result.merge(available: entry(market, name)['version'], status: "#{market_reason}: not checked") unless market_reason.nil?
        versions = candidates(market, name)
        installed = Gem::Version.new(receipt['version'] || '0')
        newest = versions.first
        best = versions.find { |item| short_refusal(market, name, item).nil? }
        result[:available] = newest['version']
        statuses = []
        withdrawn = receipt['version'].nil? ? nil : Market.yanked(index(market), name, receipt['version'])
        statuses.push("installed version withdrawn: #{withdrawn}") unless withdrawn.nil?
        if !best.nil? && Gem::Version.new(best['version']) > installed
          result[:update] = true
          result[:available] = best['version']
          statuses.push(best.equal?(newest) ? 'newer version' : "newer version (#{newest['version']} not installable: #{short_refusal(market, name, newest)})")
        elsif Gem::Version.new(newest['version']) > installed
          statuses.push("newer version not installable: #{short_refusal(market, name, newest)}")
        end
        result.merge(status: statuses.empty? ? 'up to date' : statuses.join('; '))
      end

      # @param steps [Array<Step>] Plan
      # @return [Array<String>] Gems of the plugins of the plan that are not installed
      def missing_gems(steps)
        steps.reject { |step| step.action.eql?(:keep) }.flat_map { |step| candidate(step.market, step.name, step.version).fetch('gems', []) }.uniq
          .select { |gem| Gem::Specification.find_all_by_name(gem).empty? }
      end

      private

      # @param plugin [String] `<MARKET>/<PLUGIN>` or `<PLUGIN>`
      # @return [Array(String, String)] Name of the declared market, and of the plugin
      def locate(plugin)
        label, name = plugin.split(BundleRegistry::MARKET_SEPARATOR, 2)
        return [market_named(label), name] unless name.nil?
        name = label
        found = @markets.keys.select { |market| index(market).fetch('plugins', []).any? { |item| item['name'].eql?(name) } }
        raise Error, "no market has plugin #{name}" if found.empty?
        raise Error, "plugin #{name} is in several markets: #{found.join(', ')}: use <MARKET>/#{name}" if found.length > 1
        [found.first, name]
      end

      # @param label [String] Name of a market: of its declaration, or of its index (`name` of `market.yaml`, used in `depends` of other markets)
      # @return [String] Name of the declaration
      # @raise [Error] If no declared market has this name
      def market_named(label)
        return label if @markets.key?(label)
        found = @markets.keys.find { |market| index(market)['name'].eql?(label) }
        raise Error, "market #{label} is not declared: declared: #{@markets.keys.join(', ')}" if found.nil?
        found
      end

      # Add a plugin and its dependencies to the plan
      # @param market      [String]        Name of the declared market of the plugin
      # @param name        [String]        Name of the plugin
      # @param requirement [String, nil]   Version required by a plugin that depends on it
      # @param steps       [Array<Step>]   Plan, completed
      # @param chain       [Array<String>] Plugins that depend on it, to detect a cycle
      def resolve(market, name, requirement, steps, chain)
        return if planned?(name, requirement, steps, chain.last)
        raise Error, "dependency cycle: #{(chain + [name]).join(' → ')}" if chain.include?(name)
        found = choose(market, name, requirement, chain.last)
        action = action(market, name, found)
        found.fetch('depends', []).each do |dependency|
          dependency = {'name' => dependency} if dependency.is_a?(String)
          *label, dependency_name = dependency['name'].split(BundleRegistry::MARKET_SEPARATOR)
          next if planned?(dependency_name, dependency['version'], steps, name)
          kept = kept(dependency_name, dependency['version'])
          next steps.push(kept) unless kept.nil?
          resolve(label.empty? ? market : market_named(label.first), dependency_name, dependency['version'], steps, chain + [name])
        end
        steps.push(Step.new(name: name, market: market, version: found['version'], action: action, folder: @folder, commit: found['commit']))
      end

      # @param market      [String]      Name of the declared market
      # @param name        [String]      Name of the plugin
      # @param requirement [String, nil] Version required by the plugin that depends on it
      # @param dependent   [String, nil] Plugin that depends on it
      # @return [Hash] The newest version that meets the requirement, is not withdrawn, and is compatible with the engine (see `candidates`)
      # @raise [Error] If no version can be installed: why each one cannot
      def choose(market, name, requirement, dependent)
        reason = Market.engine_reason(index(market), @engine)
        raise Error, "plugin #{name} of market #{market}: #{reason}" unless reason.nil?
        versions = candidates(market, name)
        unless @pins[name].nil?
          versions = versions.select { |item| item['version'].eql?(@pins[name][:version]) }
          raise Error, "market #{market} has no version #{@pins[name][:version]} of plugin #{name} (lock file)" if versions.empty?
        end
        refusals = versions.map { |item| refusal(market, name, item, requirement, dependent) }
        index = refusals.index(&:nil?)
        return versions[index] unless index.nil?
        raise Error, refusals.first if versions.length.eql?(1)
        raise Error, "no version of plugin #{name} of market #{market} can be installed: #{refusals.join('; ')}"
      end

      # @param market      [String]      Name of the declared market
      # @param name        [String]      Name of the plugin
      # @param item        [Hash]        A version of the plugin, see `candidates`
      # @param requirement [String, nil] Version required by the plugin that depends on it
      # @param dependent   [String, nil] Plugin that depends on it
      # @return [String, nil] Why this version cannot be installed, `nil` if it can
      def refusal(market, name, item, requirement, dependent)
        return "#{dependent} requires #{name} #{requirement}, market #{market} has #{item['version']}" unless requirement.nil? || satisfied?(requirement, item['version'])
        reason = short_refusal(market, name, item)
        return if reason.nil?
        Market.yanked(index(market), name, item['version']).nil? ? "plugin #{name} #{item['version']} #{reason}" : "plugin #{name} #{item['version']} is withdrawn from market #{market}: #{reason}"
      end

      # @param market [String] Name of the declared market
      # @param name   [String] Name of the plugin
      # @param item   [Hash]   A version of the plugin, see `candidates`
      # @return [String, nil] Why this version cannot be installed, without requirement of a dependent: the reason of its withdrawal, or the plugin API; `nil` if it can
      def short_refusal(market, name, item)
        withdrawn = Market.yanked(index(market), name, item['version'])
        return withdrawn unless withdrawn.nil?
        "requires plugin API #{item['engine']}, engine provides #{@engine}" unless satisfied?(item['engine'], @engine)
      end

      # @param name        [String]      Name of a plugin
      # @param requirement [String, nil] Version required by a plugin that depends on it
      # @param steps       [Array<Step>] Plan
      # @param dependent   [String, nil] Plugin that depends on it
      # @return [Boolean] `true` if the plugin is already in the plan (in a version that meets the requirement)
      # @raise [Error] If the version in the plan does not meet the requirement
      def planned?(name, requirement, steps, dependent)
        step = steps.find { |item| item.name.eql?(name) }
        return false if step.nil?
        return true if requirement.nil? || (!step.version.nil? && satisfied?(requirement, step.version))
        raise Error, "#{dependent} requires #{name} #{requirement}, the plan has #{step.version || 'a version without number'}"
      end

      # @param name        [String]      Name of a dependency
      # @param requirement [String, nil] Version required
      # @return [Step, nil] The dependency kept: registered (any plugin folder, or the gem) in a version that meets the requirement, and the version of
      #   the lock file if it is pinned; `nil` if not
      def kept(name, requirement)
        return if @registry.nil?
        plugin = @registry[name.to_sym]
        return if plugin.nil?
        return unless requirement.nil? || (!plugin.version.nil? && satisfied?(requirement, plugin.version))
        return unless @pins[name].nil? || @pins[name][:version].eql?(plugin.version)
        receipt = plugin.bundle? ? Receipt.read(plugin.path) : nil
        Step.new(name: name, market: receipt&.fetch('market', nil), version: plugin.version, action: :keep, folder: File.dirname(plugin.path), commit: nil)
      end

      # @param market [String] Name of the declared market
      # @param name   [String] Name of the plugin
      # @param found  [Hash]   Entry of the plugin in the index
      # @return [Symbol] `:install`, `:replace` or `:keep`
      # @raise [Error] If the name is refused
      def action(market, name, found)
        raise Error, "#{name} is the name of a built-in plugin" if @reserved.include?(name)
        return :install if @folder.nil?
        registered = @registry[name.to_sym]
        raise Error, "plugin #{name} exists in #{File.dirname(registered.path)}: not installed in #{@folder}" if !registered.nil? && !same_folder?(File.dirname(registered.path), @folder)
        target = File.join(@folder, name)
        raise Error, "#{target}#{BundleRegistry::RB_EXT} exists: not changed" if File.exist?("#{target}#{BundleRegistry::RB_EXT}")
        return :install unless File.exist?(target)
        receipt = Receipt.read(target)
        raise Error, "#{target} exists, not installed from a market: not changed" if receipt.nil?
        raise Error, "#{target} is installed from market #{receipt['market']}, not from #{market}: not changed" unless receipt['market'].eql?(market)
        receipt['version'].eql?(found['version']) ? :keep : :replace
      end

      # @param requirement [String] Requirement, conditions separated by commas, e.g. `~> 1.0`
      # @param version     [String] Version
      # @return [Boolean] `true` if the version meets the requirement
      def satisfied?(requirement, version) = BundleRegistry.requirement(requirement).satisfied_by?(Gem::Version.new(version))

      # @return [Boolean] `true` if both paths are the same folder
      def same_folder?(one, other) = File.expand_path(one).eql?(File.expand_path(other)) || (File.exist?(one) && File.exist?(other) && File.identical?(one, other))

      # Hold the lock of the plugin folder during the block: another installation in the same folder waits
      def lock(&) = self.class.lock(@folder, &)

      # Copy the bundle from its market to a temporary folder of the plugin folder, write its receipt, then rename it into place
      # @param step [Step] Plugin to install or replace
      def install_bundle(step)
        source = @markets.fetch(step.market)
        bundle = bundle_folder(step)
        raise Error, "market #{step.market}: no folder #{step.name}" unless File.directory?(bundle)
        temp = File.join(@folder, ".#{step.name}.installing-#{SecureRandom.hex(4)}")
        copy_bundle(bundle, temp)
        expected = @pins.dig(step.name, :files)
        differences = expected.nil? ? [] : Installer.differences(expected, Receipt.checksums(temp))
        raise Error, "plugin #{step.name} #{step.version} of market #{step.market}: files differ from the lock file: #{differences.join(', ')}" unless differences.empty?
        Receipt.write(temp, receipt(step, source, temp))
        target = File.join(@folder, step.name)
        if step.action.eql?(:replace)
          changes = Installer.differences((Receipt.read(target) || {}).fetch('files', {}), Receipt.checksums(target))
          old = File.join(@folder, ".#{step.name}.old-#{SecureRandom.hex(4)}")
          File.rename(target, old)
          begin
            File.rename(temp, target)
          rescue SystemCallError
            # The former version back in place
            File.rename(old, target)
            raise
          end
          if changes.empty?
            FileUtils.rm_rf(old)
          else
            # Changes of the user are not lost. Hidden folder: not loaded
            Log.log.warn { "Plugin #{step.name}: files changed since its installation (#{changes.join(', ')}): the former version is kept in #{old}" }
          end
        else
          File.rename(temp, target)
        end
        Log.log.debug { "Installed #{step.name} #{step.version} from market #{step.market} in #{target}" }
      ensure
        FileUtils.rm_rf(temp) if !temp.nil? && File.exist?(temp)
      end

      # Copy the files and folders of a bundle: hidden ones are not copied (e.g. a receipt), links are refused
      # @param from [String] Folder of the bundle in the market
      # @param to   [String] New folder
      def copy_bundle(from, to)
        raise Error, "#{from}: symbolic link, not installed" if File.symlink?(from)
        Dir.mkdir(to, 0o755)
        Dir.glob('**/*', File::FNM_DOTMATCH, base: from).sort.each do |path|
          next if path.split('/').any? { |segment| segment.start_with?('.') }
          source = File.join(from, path)
          raise Error, "#{source}: symbolic link, not installed" if File.symlink?(source)
          if File.directory?(source)
            Dir.mkdir(File.join(to, path), 0o755)
          elsif !File.file?(source)
            raise Error, "#{source}: not a regular file, not installed"
          else
            File.open(File.join(to, path), File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o644) { |file| File.open(source, 'rb') { |input| IO.copy_stream(input, file) } }
          end
        end
      end

      # @param step   [Step]   Plugin installed
      # @param source [Object] Source of its market
      # @param bundle [String] Folder of the new bundle
      # @return [Hash] Receipt of the bundle
      def receipt(step, source, bundle)
        declaration = @declarations.fetch(step.market, {})
        {
          'market'    => step.market,
          'url'       => declaration['url'],
          'ref'       => declaration['ref'],
          'commit'    => step.commit || (source.is_a?(Github) ? source.commit : nil),
          'version'   => step.version,
          'installed' => Time.now.utc.iso8601,
          'files'     => Receipt.checksums(bundle)
        }.compact
      end
    end
  end
end
