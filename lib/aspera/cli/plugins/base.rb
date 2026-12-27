# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../parser'
require_relative '../../assert'
require_relative '../result'
require_relative '../command/dispatcher'
require_relative '../command/entities'
require_relative '../command/registry'
require_relative '../option/declarator'
require_relative '../security'
require_relative '../session_store'
require_relative '../../bundle_registry'
require_relative '../../log'
require_relative '../../schema/registry'
require_relative '../../string_ext'
using Aspera::StringExt

module Aspera
  module Cli
    module Plugins
      # Base class for command plugins
      class Base
        include Command::Dispatcher
        include Command::Entities

        class << self
          include Option::Declarator

          # Option sources added with `use_options`, with their `on_set` target.
          # @return [Hash{Class, Module => Proc, nil}]
          def used_option_sources
            @used_option_sources ||= {}
          end

          # Include options from another plugin or Option::Declarator module.
          # @param source [Class, Module]
          # @param target [Proc, nil] Executed on the plugin instance, returns the object for Symbol and Proc `on_set` callbacks
          #                           of `source` (e.g. `-> { http_config }`); nil: the plugin instance
          # @api public
          def use_options(source, target: nil)
            used_option_sources[source] = target unless used_option_sources.key?(source)
          end

          # Descriptions given by this plugin class to options declared elsewhere (see `describe_option`).
          # @return [Hash{Symbol => String}]
          def option_descriptions
            @option_descriptions ||= {}
          end

          # Give this plugin its own description for an option declared by a shared source (`use_options`, module included like `BasicAuth`):
          # only the description changes, the option name, type and behavior are those of the source.
          # Inherited by subclasses; a subclass may give another description. The option shall be declared by a source of the plugin (checked by `declare_options`).
          # @param name        [Symbol] Option name
          # @param description [String] Description shown by `--help` and `config options`
          # @api public
          def describe_option(name, description)
            raise ArgumentError, "#{self}: description of option :#{name} already given" if option_descriptions.key?(name)
            option_descriptions[name] = description
          end

          # Per-class DSL registry (not inherited: each subclass gets its own instance).
          # @return [Command::Registry]
          def command_registry
            @command_registry ||= Command::Registry.new
          end

          # DSL class method: register a command in this plugin's registry.
          # Inherits parent from the enclosing commands_under block when parent: is omitted.
          # @param id     [Symbol]
          # @param before [Symbol, nil] Command of the same parent before which this one is placed (e.g. by a mounted module), `nil`: after the others
          # @param kwargs [Hash] forwarded to [Command]
          # @api public
          def command(id, before: nil, **kwargs)
            kwargs[:parent] = @current_parent if kwargs[:parent].nil? && @current_parent
            kwargs[:security] = mounted_level(kwargs[:security])
            command_registry.register(Command.new(id: id, **kwargs), before: before)
          end

          # DSL class method: define an instance method whose name is derived from a path array.
          # Equivalent to: define_method(Command.action_method(path), &block)
          # @param path [Array<Symbol>] command path segments, e.g. [:admin, :user, :list]
          # @yieldparam [Hash] keyword context forwarded from dispatch
          def define_action_method(path, &block)
            define_method(Command.action_method(path), &block)
          end

          # DSL class method: scope block that sets a default parent for nested command() calls.
          # Fully re-entrant: blocks may be nested for multi-level parent paths.
          # If the terminal node of `parent` has not been declared yet, it is auto-declared
          # as an intermediate command with description: "Manage <name>" (or the given description:).
          #
          # `parent` is always resolved relative to the current scope:
          #   Array(@current_parent) + Array(parent)
          #
          # @param parent      [Symbol, Array<Symbol>] one or more path segments, relative to current scope
          # @param description [String, nil]           Description of entity for the auto-declared node
          # @yieldreturn [void]
          # @api public
          def commands_under(parent, description: nil)
            # Always relative: append the given segments to the current scope.
            path = Array(@current_parent) + Array(parent)
            unless command_registry[path]
              id = path.last
              desc = description || "Manage #{entity_noun(id, singular: false)}"
              parent_path = path[0..-2]
              saved = @current_parent
              @current_parent = parent_path.empty? ? nil : parent_path
              command(id, description: desc)
              @current_parent = saved
            end
            previous = @current_parent
            @current_parent = path
            yield
          ensure
            @current_parent = previous
          end

          # Options of this plugin class (`option` DSL, see Option::Declarator).
          # Metadata is stored as an Option at class-load time; the actual
          # options.declare call happens in Base#initialize once the instance exists.
          # @return [Hash{Symbol => Option}]
          def option_specs
            command_registry.option_specs
          end

          # Store an Option in the command registry.
          # Raises ArgumentError at class-load time if the same option name is already
          # declared by any ancestor class, preventing silent shadowing.
          # @param spec   [Option]
          # @param before [Symbol, nil] Name of an option of this class to place it before (see `Command::Registry#register_option`)
          def register_option_spec(spec, before: nil)
            ancestor_owner = ancestors.drop(1).find do |klass|
              klass.is_a?(Class) && klass <= Base &&
                klass.instance_variable_defined?(:@command_registry) &&
                klass.command_registry.option_registered?(spec.name)
            end
            raise ArgumentError, "#{self}: option :#{spec.name} already declared in ancestor #{ancestor_owner}" if ancestor_owner
            spec.security = mounted_level(spec.security)
            command_registry.register_option(spec, before: before)
          end

          # Classes and modules whose options apply to this plugin:
          # this class, its plugin ancestors and sources added via `use_options`.
          # @return [Hash{Class, Module => Proc, nil}] key responds to `option_specs`, value: `on_set` target (see `use_options`)
          def option_sources
            sources = {}
            ancestors.each do |klass|
              next unless klass.is_a?(Class) && klass <= Base
              sources[klass] = nil if klass.instance_variable_defined?(:@command_registry) && !sources.key?(klass)
              klass.used_option_sources.each { |src, src_target| sources[src] = src_target unless sources.key?(src) }
            end
            sources
          end

          # Declare all options of `option_sources` onto a Parser instance.
          # An option already declared on the parser (shared by the engine and the plugins of a run) is not declared again: same definition, else error (see `Option#declare_on`).
          # @param options [Aspera::Cli::Parser]
          # @param target  [Base, nil] plugin instance for Symbol and Proc `on_set` callbacks; nil: such callbacks are not bound
          # @param parse   [Boolean] whether to call parse_options! after declaring
          def declare_options(options, target: nil, parse: false)
            # Descriptions of plugin ancestors, the class itself last
            descriptions = ancestors.reverse.select { |klass| klass.is_a?(Class) && klass <= Base }.reduce({}) { |all, klass| all.merge(klass.option_descriptions) }
            unknown = descriptions.keys
            option_sources.each do |src, src_target|
              src_target = src_target.nil? ? target : target&.instance_exec(&src_target)
              src.option_specs.each_value do |spec|
                unknown.delete(spec.name)
                spec = spec.dup.tap { |copy| copy.description = descriptions[spec.name] } if descriptions.key?(spec.name)
                spec.declare_on(options, target: src_target)
              end
            end
            raise ArgumentError, "#{self}: description given for unknown option(s): #{unknown.join(', ')}" unless unknown.empty?
            options.parse_options! if parse
          end

          # Plugin classes of which a command of this plugin may create an instance, that declares its options during the command:
          # the plugins of its mounts (see `Command::Mount`). A plugin that creates other plugins overrides it.
          # @return [Array<Class>]
          def used_plugin_classes
            command_registry.mounts.map(&:plugin).uniq
          end

          # Why this plugin cannot be used with a parser: one of its options, or of the plugins of its mounts (see `Command::Mount`), and so on,
          # is declared with another definition by the parser (e.g. by the engine) or by another of these plugins.
          # Not the plugins that a command creates instead of a mount (see `used_plugin_classes` of `Config`): one of them for a command, checked when created.
          # @param parser [Parser] Parser with the options declared before the plugin (e.g. by the engine)
          # @return [String, nil] Reason (see `Option.conflict`), `nil`: no conflict
          def option_conflict(parser)
            definitions = parser.declared_options.transform_values { |value| [value.definition, Option.owner_of(value.origin)] }
            pending = [self]
            walked = Set.new
            until pending.empty?
              klass = pending.shift
              next unless walked.add?(klass)
              klass.option_sources.each_key do |source|
                source.option_specs.each_value do |spec|
                  declared = definitions[spec.name]
                  other = [spec.definition, spec.owner]
                  if declared.nil?
                    definitions[spec.name] = other
                  else
                    reason = Option.conflict(spec.name, declared, other)
                    return reason unless reason.nil?
                  end
                end
              end
              pending.concat(klass.command_registry.mounts.map(&:plugin))
            end
            nil
          end

          # Names of the options that a command of this plugin may declare: those of its option sources (see `option_sources`),
          # and of the plugins it uses (see `used_plugin_classes`), and so on.
          # @param walked [Set<Class>] Plugin classes already walked: a plugin may mount itself, or a plugin that uses it
          # @return [Set<Symbol>]
          def declarable_option_names(walked = Set.new)
            names = Set.new
            return names unless walked.add?(self)
            option_sources.each_key { |source| names.merge(source.option_specs.keys) }
            used_plugin_classes.each { |klass| names.merge(klass.declarable_option_names(walked)) }
            names
          end

          # Name of the plugin: its top level command, set by `Factory` when it loads the class: name of the file (single file) or of the bundle.
          # Default (class not loaded by `Factory`, e.g. `Config`): from the class name `Aspera::Cli::Plugins::<Name>` or `Aspera::Plugins::<Name>::Commands`.
          # @return [String]
          def plugin_name
            @plugin_name || (name[/\AAspera::Plugins::(\w+)::Commands\z/, 1] || name.split('::').last).capital_to_snake
          end

          # @!attribute [w] plugin_name
          #   @param value [String] Name of the plugin, set by `Factory`
          attr_writer :plugin_name

          # Include the modules that bundles mount on this plugin (manifest `mounts`), each once, by name of bundle, then in the order of the manifest.
          # The `included` hook of a module declares its commands and options in this class, as an `include` of the module at this place of the class body would.
          # Called by `Factory` when it loads the class: mounted commands come after the ones of the class body; a class body may call it to place them.
          # The module of a bundle whose source is refused at the current security level is not loaded; the commands and options declared by a module
          # get the security level of its source, if more restrictive.
          # @param registry [BundleRegistry] Registry of the bundles
          # @return [nil]
          def include_mounts(registry = BundleRegistry.instance)
            @included_mounts ||= []
            registry.mounts(plugin_name.to_sym).each do |mount|
              next if @included_mounts.include?(mount) || !registry.allowed?(mount.bundle)
              @included_mounts.push(mount)
              mounted = registry.load_entry(mount)
              Aspera.assert(mounted.instance_of?(Module)) { "plugin #{mount.bundle}: #{mount.constant} is not a module" }
              @mount_security = registry[mount.bundle].security
              include(mounted)
            rescue BundleRegistry::Unavailable, AssertError, NameError, ScriptError, ArgumentError => e
              # A broken module (wrong constant, syntax error, failing hook) is skipped as an unavailable bundle: the target plugin still works
              Log.log.warn { "Commands of plugin #{mount.bundle} are not added to #{plugin_name}: #{e.message}" }
            ensure
              @mount_security = nil
            end
            nil
          end

          # DSL class method: declare the human-readable application name shown in wizards.
          # When called with an argument, sets the name. When called with no argument, returns it.
          # Falls back to the plugin name in CamelCase if never set.
          # @param name [String, nil]
          # @return [String]
          # @api public
          def application_name(name = nil)
            @application_name = name unless name.nil?
            @application_name || plugin_name.snake_to_capital
          end

          # Build a filter lambda from a match expression (String glob, Regexp, Proc, or nil).
          # @param match_expression [String, Regexp, Proc, NilClass] as in FILTER_ARGS
          # @return [Proc] lambda(entry) -> Boolean
          def file_matcher(match_expression)
            case match_expression
            when Proc    then match_expression
            when Regexp  then ->(f) { f['name'].match?(match_expression) }
            when String  then ->(f) { File.fnmatch(match_expression, f['name'], File::FNM_DOTMATCH) }
            when NilClass then ->(_) { true }
            else Aspera.error_unexpected_value(match_expression.class.name, type: ParameterError)
            end
          end

          private

          # @param level [Symbol, nil] Security level of a command or option declared in this class
          # @return [Symbol, nil] The most restrictive of this level and the one of the source of the module being mounted (see `include_mounts`)
          def mounted_level(level)
            return level if @mount_security.nil?
            return @mount_security if level.nil?
            [level, @mount_security].min_by { |item| Security::LEVELS.index(item) }
          end
        end

        # Shared positional argument for commands that accept an optional file name filter.
        # Accepted types: String (shell glob matched against entry name), Regexp, or Proc.
        # Used by node files find, and preview scan/events/trevents.
        FILTER_ARGS = [{name: :filter, type: [String, Regexp, Proc], description: 'File name filter: String (glob), Regexp, or Proc', mandatory: false, default: nil}].freeze

        option :query, description: 'Query parameters sent to the API by some commands (list/delete), not a filter of the output (see --out.query)', allowed: [Hash, Array, NilClass]
        option :bulk,  description: 'Bulk operation (only some)',                            allowed: Option::Type::BOOLEAN, default: false
        option :bfail, description: 'Bulk operation error handling',                         allowed: Option::Type::BOOLEAN, default: true
        option :poll,  description: 'Repeat a read-only command', schema: Schema::Registry::POLL_OPTIONS

        def initialize(context:)
          Aspera.assert_type(context, Context) { 'context' }
          Aspera.assert_type(context.man_header, TrueClass, FalseClass) { 'context.man_header' }
          @context = context
          # Switch to the plugin-specific options group so that all options declared
          # below (DSL-registered and imperative) appear under the plugin section in
          # --help output, separate from the global options.
          options.group(self.class.plugin_name) if @context.man_header
          # Auto-declare all options registered via the DSL `option` class method,
          # including those of modules that give theirs when included (e.g. Oauth, BasicAuth) and `use_options` sources.
          self.class.declare_options(options, target: self)
        end

        # Global objects
        # @api public
        attr_reader :context
        # Path reached in the command tree at the moment --help was intercepted.
        # Nil until set by dispatch_from_registry.
        attr_reader :help_path

        # @return [Aspera::Cli::Parser]
        # @api public
        def options; @context.options; end
        # Plugins of bundles use `Aspera::Plugins::Xfer::Helper#transfer` (bundle `xfer`)
        # @return [Object] Service `transfer` of the context (`Aspera::Plugins::Xfer::TransferAgent`)
        def transfer; @context.transfer; end
        # @return [Aspera::Cli::Plugins::Config]
        def config; @context.config; end
        # @return [Aspera::Cli::Formatter]
        # @api public
        def formatter; @context.formatter; end
        # @return [Aspera::PersistencyFolder]
        # @api public
        def persistency; @context.persistency; end
        # @return [Aspera::Cli::PresetManager]
        def presets; @context.presets; end
        # @return [Aspera::Cli::Http]
        def http_config; @context.http_config; end
        # @return [Aspera::Cli::TransferProgress, nil]
        def progress_bar; @context.progress_bar; end

        # Session of this plugin, saved by its command `login`: `load`, `save`, `delete` (see `SessionStore`)
        # @return [SessionStore]
        # @api public
        def session_store
          @session_store ||= SessionStore.new(persistency: persistency, plugin: self.class.plugin_name)
        end

        # Result of a command `api` (any path of the API, for development): `api <PATH>`, the path with its query, e.g. `v1/items?limit=10`
        # @param path [String] Path relative to the API, with its query: a leading `/` is removed, the query is decoded
        # @yieldparam subpath [String]    Path without its query
        # @yieldparam query   [Hash, nil] Parameters of the query, `nil` when there is none
        # @yieldreturn [Object] Answer of the API: structure, or text
        # @return [Result] Result of the answer (see `Result.auto`)
        # @api public
        def api_result(path)
          subpath, query = path.delete_prefix('/').split('?', 2)
          Result.auto(yield(subpath, query && URI.decode_www_form(query).to_h))
        end

        # Execute the command given on the command line, after the name of the plugin (see `Command::Dispatcher`).
        # @return [Result] Result of the command
        # @api public
        def execute_action
          @help_path = nil
          validate_registry
          dispatch_from_registry([])
        end
      end
    end
  end
end
