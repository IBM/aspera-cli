# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../command'
require_relative '../error'
require_relative '../extended_value'
require_relative '../mailer'
require_relative '../parser'
require_relative '../poll'
require_relative '../security'
require_relative '../special_values'
require_relative '../../standard_input'
require_relative '../../assert'
require_relative '../../dot_container'
require_relative '../../schema/registry'

module Aspera
  module Cli
    class Command
      # Execution of the command given on the command line: walk of the tree of commands (`Registry`), arguments, setups, mounts and action.
      # Included by `Plugins::Base`, whose `execute_action` starts it.
      module Dispatcher
        # Two-phase dispatcher: run setup on the current node (Phase A), then either
        # execute a leaf directly or consume the next argument and recurse (Phase B).
        # @param current_path [Array<Symbol>] path of the node currently being dispatched
        # @param ctx [Hash] accumulated context passed down from parent nodes
        # @return [Object] result suitable for CLI output
        def dispatch_from_registry(current_path, ctx = {})
          registry = self.class.command_registry
          spec     = registry[current_path]
          is_leaf  = spec && registry.children_of(current_path).empty?

          if @context.help_requested
            # help_requested on an intermediate node: drain positional args without validation
            # so that dispatch_child can still consume the correct sub-command token
            if !is_leaf
              registry.arguments_at(current_path).each do |arg_spec|
                next if ctx.key?(arg_spec.name)
                options.get_next_argument(arg_spec.name.to_s, mandatory: false)
              end
            end
          else
            Security.instance.check_level(spec.security, "command #{current_path.join(' ')}") if spec
            # Before anything is executed (setup, arguments, action)
            poll = poll_result(current_path, spec) if is_leaf
            # Phase A - for intermediate nodes only: resolve all Argument declared on this node
            # before dispatching to children (leaf nodes resolve their arguments inside execute_leaf).
            ctx = resolve_arguments(spec.arguments, ctx) if !is_leaf && spec&.arguments
            ctx = ctx.merge(send(spec.setup, **ctx)) if spec&.setup
          end

          # Phase B - leaf fast-path or child dispatch
          if is_leaf
            dispatch_leaf(current_path, spec, ctx, poll: poll)
          else
            dispatch_child(current_path, registry, ctx)
          end
        end

        # Phase B, leaf branch: execute a spec that is already a leaf (no children).
        # Intercepts --help before calling execute_leaf.
        # @param current_path [Array<Symbol>]
        # @param spec [Command]
        # @param ctx [Hash]
        # @param poll [Result::Poll, nil] With option `poll`: result that executes the action when displayed
        # @return [Object]
        def dispatch_leaf(current_path, spec, ctx, poll: nil)
          if @context.help_requested
            @help_path = current_path
            raise Cli::HelpRequest, self
          end
          execute_leaf(spec, ctx, poll: poll)
        end

        # With option `poll`, check that the command is read-only, and the parameters of `poll`
        # @param current_path [Array<Symbol>] path of the leaf command
        # @param spec         [Command]   leaf command
        # @return [Result::Poll, nil] `nil` if option `poll` is not set
        # @raise [Cli::BadArgument] if the command is not read-only, or a parameter is invalid
        def poll_result(current_path, spec)
          parameters = options.get_option(:poll)
          return if parameters.nil? || parameters.empty?
          command = [self.class.plugin_name, *current_path].join(' ')
          Aspera.assert(spec.read_only?, type: Cli::BadArgument) do
            "Option poll: refused on `#{command}`: only a read-only command can be repeated (e.g. list, show, status)"
          end
          # Options that make a read-only command change state at each run
          Aspera.assert(!options.get_option(:once_only), type: Cli::BadArgument) { 'Option poll: refused with option once_only: it saves state at each run' }
          Aspera.assert(Mailer.notify_to(options).nil?, type: Cli::BadArgument) { 'Option poll: refused with option notify.to: it sends emails at each run' }
          Result::Poll.new(parameters, format: formatter&.format_type)
        end

        # Phase B, child branch: consume the next command argument, then either continue
        # on a mounted plugin instance, or recurse into the child.
        # --help is intercepted at two points:
        #   1. Before get_next_command when no positional arg is pending: raises HelpRequest
        #      immediately so the subcommand list with descriptions is shown rather than a
        #      MissingArgument error.
        #   2. After get_next_command when no further args remain: raises HelpRequest scoped
        #      to the consumed command (e.g. `aoc files find -h`).
        # @param current_path [Array<Symbol>]
        # @param registry     [Command::Registry]
        # @param ctx          [Hash]
        # @return [Object]
        def dispatch_child(current_path, registry, ctx)
          children  = registry.children_of(current_path)
          # condition: methods belong to the class declaring the spec: only evaluate local ones
          # (mounted children are only walked here for --help, see below).
          # With --help, conditions are not evaluated: they may need the API, which is not built for help.
          available = children.reject { |id, c| c.condition && !@context.help_requested && registry.local?(current_path + [id]) && !send(c.condition) }
          # Aliases of available commands only: an alias must not bypass the condition of its command
          aliases   = available.values.each_with_object({}) do |c, h|
            Array(c.aliases).each { |a| h[a] = c.id } if c.aliases
          end

          # Intercept --help before consuming the command token when no arg is pending.
          # This avoids MissingArgument being raised by get_next_command before HelpRequest.
          if @context.help_requested && options.command_or_arg_empty?
            @help_path = current_path
            raise Cli::HelpRequest, self
          end

          command = options.get_next_command(available.keys, aliases: aliases.empty? ? nil : aliases)

          # Intercept --help after a command was consumed but no further args remain.
          # (e.g. `aoc files find -h`). When further args remain, keep recursing.
          if @context.help_requested && options.command_or_arg_empty?
            @help_path = current_path + [command]
            raise Cli::HelpRequest, self
          end

          # Mounted child: continue on the target plugin instance, in its own namespace.
          # For --help, keep walking the (mount-aware) registry of this class instead, so that
          # no target instance (and thus no API connection) is needed.
          child_path = current_path + [command]
          return dispatch_mount(registry.mount_of(current_path), command, ctx) unless @context.help_requested || registry.local?(child_path)

          # Both intermediate and leaf: arguments + setup are handled by Phase A of the next call
          dispatch_from_registry(child_path, ctx)
        end

        # Hand over dispatch of a mounted child to the target plugin instance.
        # Setups of the mount point `at` and of its ancestors in the target are not executed:
        # the seed ctx returned by the host's `instance` method replaces them.
        # The mount's own arguments (if any) are read first, and passed to `instance` in ctx.
        # @param mount   [Command::Mount]
        # @param command [Symbol] mounted child id, already consumed
        # @param ctx     [Hash]   host context, passed to the `instance` method
        # @return [Object]
        def dispatch_mount(mount, command, ctx)
          ctx = resolve_arguments(mount.arguments, ctx)
          target = send(mount.instance, **ctx)
          target, seed = target if target.is_a?(Array)
          Aspera.assert_type(target, mount.plugin)
          target.validate_registry
          target.dispatch_from_registry(mount.at + [command], seed || {})
        end

        # Validate the registry once per class (memoised by the ivar check).
        # Passes the plugin class so implicit action methods can be verified.
        def validate_registry
          return if self.class.instance_variable_defined?(:@registry_validated)
          self.class.command_registry.validate!(plugin_class: self.class)
          self.class.instance_variable_set(:@registry_validated, true)
        end

        # Resolve the action for a leaf Command.
        # Returns spec.action (Symbol or Proc) if explicitly set; otherwise derives a Symbol
        # from the full path as :action_<path_segment_1>_<path_segment_2>_...
        # (e.g. [:access_key, :list] -> :action_access_key_list).
        # @param spec [Command]
        # @return [Symbol, Proc]
        def action_for(spec)
          spec.action || spec.action_method_name
        end

        # Invoke an action (Symbol method or Proc block) with the given positional
        # arguments and keyword context.
        # Procs are executed via instance_exec so they share the plugin's `self`.
        # @param action [Symbol, Proc]
        # @param args   [Array]  positional arguments
        # @param ctx    [Hash]   keyword context
        # @return [Object]
        def invoke_action(action, args, ctx)
          if action.is_a?(Proc)
            instance_exec(*args, **ctx, &action)
          else
            send(action, *args, **ctx)
          end
        end

        # Execute a leaf Command: resolve arguments and call action.
        # Arguments already present in `ctx` (e.g. provided by a caller or a mount seed) are skipped:
        # they are not read again from the command line.
        # @param spec [Command] a leaf node (no children)
        # @param ctx  [Hash]        accumulated context (pre-resolved keys are not re-consumed)
        # @param poll [Result::Poll, nil] With option `poll`: the action is executed when this result is displayed
        # @return [Object]
        def execute_leaf(spec, ctx, poll: nil)
          a = action_for(spec)
          # Always resolve declared arguments (even when transfer_paths is set — those arguments
          # are consumed first; ts_source_paths then reads whatever remains in the queue).
          ctx = resolve_arguments(spec.arguments, ctx) if spec.arguments
          return invoke_action(a, [], ctx) if poll.nil?
          # Arguments are resolved once, the action is executed at each run
          poll.action = -> { invoke_action(a, [], ctx) }
          poll
        end

        # Resolve positional arguments from the CLI argument stream, in order.
        # Arguments already present in `ctx` (e.g. injected by a setup method) are not read from the command line.
        # If the next CLI argument is that same value, or `ALL`, it is skipped, so that it is not mistaken for a later argument
        # (e.g. `faspex5 packages receive ALL` with a public link to a package).
        # For type: :identifier, the percent-selector lookup receives the ctx accumulated so far.
        # @param arg_specs [Array<Argument>]
        # @param ctx       [Hash] accumulated context
        # @return [Hash] ctx merged with the resolved arguments
        def resolve_arguments(arg_specs, ctx)
          arg_specs.each do |arg_spec|
            if ctx.key?(arg_spec.name)
              options.get_next_argument(arg_spec.name.to_s, mandatory: false) if options.next_argument_in?([ctx[arg_spec.name].to_s, SpecialValues::ALL])
              next
            end
            # Not given: not passed to the action, which uses its own default
            next if arg_spec.omit_absent && options.command_or_arg_empty?
            lookup_cb = arg_spec.lookup if arg_spec.type.eql?(:identifier)
            current = ctx
            block =
              case lookup_cb
              when nil    then nil
              when Symbol then ->(f, v) { send(lookup_cb, f, v, **current) }
              else ->(f, v) { instance_exec(f, v, **current, &lookup_cb) }
              end
            name = ctx[arg_spec.value_of] if arg_spec.value_of
            types = Parser.types_by_name(name.split(DotContainer::SEPARATOR).last.to_s) if name.is_a?(String)
            value = check_argument_access(arg_spec, resolve_argument(arg_spec, types: types, &block))
            check_argument_credentials(arg_spec, value)
            ctx = ctx.merge(arg_spec.name => value)
          end
          ctx
        end

        # A secret of the configuration in an argument (e.g. a preset given whole, `@preset:<NAME>`, sent as the body of a request) is checked as in an option
        # (see `Security#check_credentials_in`): at levels `medium` and `high`, it cannot go to a host that is not in the configuration:
        # a host given in the value (key `url`, or the keys named by `x-sent-to` in the schema of the argument), or option `url` of the plugin.
        # @param arg_spec [Argument] declaration of the argument
        # @param value    [Object]   resolved value: a `Hash` or an `Array` is checked (each item of a bulk argument)
        # @raise [BadArgument] If a secret of the configuration in the value goes to a host that is not in the configuration
        def check_argument_credentials(arg_spec, value)
          security = Security.instance
          return if security.level.eql?(:low)
          hosts = []
          if options.option_declared?(:url)
            url = options.option_def(:url)
            hosts.push([url.value, url.source])
          end
          # `x-sent-to` is in the schemas of the options of `ascli`, which are owned: not in the OpenAPI documents of a server
          schema = Schema::Registry.instance.reader(arg_spec.schema) if arg_spec.schema.is_a?(String) && Schema::Registry.owned?(arg_spec.schema)
          (arg_spec.bulk ? Array(value) : [value]).each do |item|
            next unless item.is_a?(Hash) || item.is_a?(Array)
            security.check_credentials_in(item, what: "argument #{arg_spec.name}", schema: schema, hosts: hosts)
          end
        end

        # A local path given as an argument (`access: :read` or `:write`) is checked against the security level when it is read,
        # and replaced by its real path, so that the action receives a checked path (see `Cli::Security`).
        # For an argument with `stdin: true`, `-` is not a local path: it is `@stdin:stream`, the standard input read by the command (`StandardInput`),
        # refused where `@stdin:` is disabled (MCP server mode). Elsewhere, `-` is a path, checked as any other.
        # @param arg_spec [Argument] declaration of the argument
        # @param value    [Object]   resolved value (a path, a `StandardInput`, an Array of those, or nil)
        # @return [Object] the value, with each path checked and resolved, and `-` replaced by a `StandardInput`
        def check_argument_access(arg_spec, value)
          return value if value.nil?
          security = Security.instance
          resolver =
            case arg_spec.access
            when nil, :none then return value
            when :read      then security.method(:readable_path)
            when :write     then security.method(:writable_path)
            else Aspera.error_unexpected_value(arg_spec.access) { "access of argument #{arg_spec.name}" }
            end
          mapper = lambda do |one|
            next one unless one.is_a?(String)
            next resolver.call(one) unless arg_spec.stdin && one.eql?(StandardInput::NAME)
            ExtendedValue.instance.evaluate('@stdin:stream', context: "argument #{arg_spec.name} (#{StandardInput::NAME})", allowed: arg_spec.type)
          end
          value.is_a?(Array) ? value.map(&mapper) : mapper.call(value)
        end

        # Resolve a single positional argument from the CLI argument stream.
        # When arg_spec.bulk is true, always returns an Array (normalized to [value] when non-bulk).
        # Only such arguments are read as a list with `--bulk=yes`: others (e.g. the id of a parent node) are single values.
        # For type: :identifier, an optional block provides the percent-selector lookup.
        # @param arg_spec [Argument]
        # @param types    [Array<String>, nil] With `evaluate: :smart`: types expected, see `Parser.smart_convert`
        # @yieldparam field [String]  field name from a percent-selector (%field:value)
        # @yieldparam value [String]  value from a percent-selector
        # @yieldreturn [String]       resolved identifier
        # @return [Object] the resolved value, or Array when arg_spec.bulk is true
        def resolve_argument(arg_spec, types: nil, &block)
          if arg_spec.bulk
            is_bulk = options.get_option(:bulk)
            if arg_spec.type.eql?(:identifier)
              val = options.instance_identifier(description: arg_spec.name.to_s, multiple: is_bulk, &block)
            else
              val = options.get_next_argument(
                arg_spec.name.to_s,
                mandatory: arg_spec.mandatory,
                validation: is_bulk ? Array : arg_spec.type,
                default:   arg_spec.default,
                schema:    arg_spec.schema
              )
              if is_bulk
                Aspera.assert_array_all(val, arg_spec.type, type: Cli::BadArgument) { 'type' } unless arg_spec.type.nil?
              end
            end
            # Always return an Array when bulk: true
            is_bulk ? val : [val]
          else
            case arg_spec.type
            when :identifier
              options.instance_identifier(description: arg_spec.name.to_s, mandatory: arg_spec.mandatory, default: arg_spec.default, &block)
            else
              # Class or Array<Class> -> pass as validation type
              # When interactive: true, prompt for this argument only when no CLI argument is provided
              # (mandatory is forced to true and default ignored: a non-nil default would short-circuit the prompt).
              options.with_interactive(enabled: arg_spec.interactive) do
                options.get_next_argument(
                  arg_spec.name.to_s,
                  mandatory:   arg_spec.interactive ? true : arg_spec.mandatory,
                  multiple:    arg_spec.multiple || false,
                  validation:  arg_spec.type,
                  accept_list: arg_spec.allowed,
                  default:     arg_spec.interactive ? nil : arg_spec.default,
                  schema:      arg_spec.schema,
                  evaluate:    arg_spec.evaluate,
                  **{types: types}.compact
                )
              end
            end
          end
        end
      end
    end
  end
end
