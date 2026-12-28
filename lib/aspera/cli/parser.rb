# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'preset_manager'
require_relative 'extended_value'
require_relative 'error'
require_relative 'special_values'
require_relative 'terminal_formatter'
require_relative 'bool_value'
require_relative 'option/type'
require_relative 'option/source'
require_relative 'option/value'
require_relative 'option/registry'
require_relative 'command_line'
require_relative '../prompt'
require_relative '../schema/validator'
require_relative '../log'
require_relative '../assert'
require_relative '../dot_container'
require_relative '../rainbow'
begin
  require 'did_you_mean'
rescue LoadError
  nil # no suggestion
end
using Rainbow

module Aspera
  module Cli
    # Parse command line options and positional arguments.
    #
    # Options are declared incrementally (global, then plugin options).
    # Command line options are applied when their option is declared: explicitly with `parse_options!`,
    # or automatically on next read of an option or argument. Unknown options are kept for later.
    #
    # Option values come from several sources, see `Option::Source`: highest priority wins, whatever the order.
    class Parser
      include Prompt

      class << self
        # Find shortened string value in allowed symbol list
        # @param short_value    [String] Value or prefix to find
        # @param descr          [String] Description for error messages
        # @param allowed_values [Array]  List of allowed values
        # @return [Symbol, Boolean] matched symbol or boolean value
        def get_from_list(short_value, descr, allowed_values)
          Aspera.assert_type(short_value, String)
          # we accept shortcuts
          matching = allowed_values.select { |i| i.to_s.eql?(short_value) }
          matching = allowed_values.select { |i| i.to_s.start_with?(short_value) } unless matching.length.eql?(1)
          raise BadArgument, "Identifier '#{short_value}' used where a #{descr} is expected: place the identifier after the command" if matching.empty? && short_value.match?(REGEX_LOOKUP_ID_BY_FIELD)
          Aspera.assert(!matching.empty?, multi_choice_assert_msg("unknown value for #{descr}: #{short_value}#{did_you_mean(short_value, allowed_values)}", allowed_values), type: BadArgument)
          Aspera.assert(matching.length.eql?(1), multi_choice_assert_msg("ambiguous shortcut for #{descr}: #{short_value}", matching), type: BadArgument)
          return BoolValue.true?(matching.first) if allowed_values.eql?(BoolValue::ALL)
          matching.first
        end

        # Suggestion of the allowed values closest to a mistyped value
        # @param value          [String] Value typed
        # @param allowed_values [Array]  List of allowed values
        # @return [String] `, did you mean: a, b?` or empty string if no close value, or `did_you_mean` not available
        def did_you_mean(value, allowed_values)
          return '' unless defined?(::DidYouMean::SpellChecker)
          close = ::DidYouMean::SpellChecker.new(dictionary: allowed_values.map(&:to_s)).correct(value)
          close.empty? ? '' : ", did you mean: #{close.join(', ')}?"
        end

        # Generates error message with list of allowed values
        # @param error_msg   [String] Error message
        # @param accept_list [Array<Symbol>] List of allowed values
        # @param aliases     [Hash{Symbol=>Symbol}, nil] alias→id map; used to annotate entries with their aliases
        def multi_choice_assert_msg(error_msg, accept_list, aliases: nil)
          # Build reverse map: id → [alias, ...] for annotation
          reverse = aliases&.each_with_object({}) do |(ali, id), h|
            (h[id] ||= []) << ali
          end
          lines = accept_list.map do |choice|
            suffix = reverse&.key?(choice) ? " (alias: #{reverse[choice].join(', ')})" : ''
            "- #{choice}#{suffix}"
          end
          [error_msg, 'Use:', *lines.sort].join("\n")
        end

        # Change option name with dash to name with underscore
        # @param name [String] option name with dash separators
        # @return [String] option name with underscore separators
        def option_line_to_name(name)
          name.gsub(CommandLine::Option::NAME_SEP_LINE, CommandLine::Option::NAME_SEP_SYMBOL)
        end

        # Convert option symbol to CLI line flag format
        # @param name [Symbol, String] option name
        # @return [String] option flag (e.g. "--option-name")
        def option_name_to_line(name)
          "#{CommandLine::Option::PREFIX}#{name.to_s.gsub(CommandLine::Option::NAME_SEP_SYMBOL, CommandLine::Option::NAME_SEP_LINE)}"
        end

        # Parse percent-selector string into field name and value (extended value is parsed in value)
        # @param identifier [String] identifier to parse
        # @return [Hash{Symbol => String}, nil] `{field:,value:}` if identifier is a percent selector, else `nil`
        def percent_selector(identifier)
          Aspera.assert_type(identifier, String)
          if (m = identifier.match(REGEX_LOOKUP_ID_BY_FIELD))
            return {field: m[1], value: ExtendedValue.instance.evaluate(m[2], context: "percent selector: #{m[1]}")}
          end
          nil
        end

        # Convert a value given as text (dotted option, `key=value`) to Boolean, Integer or Float, else evaluate it as extended value.
        # `true` and `yes` are converted to `true`, `false` and `no` to `false`
        # With `types`, only a conversion to one of these types is done. The text is kept otherwise, never an error here:
        # the value is checked with the schema of the option.
        # @param value   [String]  The value to convert to appropriate type
        # @param types   [Array<String>, nil] Types of the value in JSON schema (e.g. `string`, `integer`), `nil` if not known: any conversion
        # @param context [String]  Where the value comes from, for error messages
        # @param allowed [Class, Array, nil] Types accepted for an extended value
        # @return [Boolean, Integer, Float, String, Array, Hash] the converted value
        def smart_convert(value, types: nil, context: 'dotted expression', allowed: nil)
          if types.nil? || types.include?('boolean')
            case value
            when 'true', BoolValue::YES_SYM.to_s then return true
            when 'false', BoolValue::NO_SYM.to_s then return false
            end
          end
          number = Integer(value, 10, exception: false) if types.nil? || types.intersect?(%w[integer number])
          number ||= Float(value, exception: false) if types.nil? || types.include?('number')
          # Too large for a Float: `Infinity`, which has no JSON form
          return number if number&.finite?
          ExtendedValue.instance.evaluate(value, context: context, allowed: allowed)
        end

        # @param value [Object] Value of an option, e.g. of an enumeration
        # @return [Object] Same value as in a structured option: a `Symbol` is a `String`, also in an `Array`
        def symbols_to_strings(value)
          case value
          when Symbol then value.to_s
          when Array then value.map { |v| symbols_to_strings(v) }
          else value
          end
        end

        # @param value [Hash]   Structured value
        # @param other [Object] Another value of the same option
        # @return [Hash] Copy of value without the keys that `other` has, also nested ones
        def except_keys(value, other)
          return value unless other.is_a?(Hash)
          other = other.transform_keys(&:to_s)
          value.each_with_object({}) do |(k, v), result|
            next result[k] = v unless other.key?(k.to_s)
            next unless v.is_a?(Hash) && other[k.to_s].is_a?(Hash)
            nested = except_keys(v, other[k.to_s])
            result[k] = nested unless nested.empty?
          end
        end

        # Types to expect for a value known only by its name.
        # The digits of a secret are kept (e.g. a password `0123`), but not the text `yes`: `reset_password=yes` is a Boolean.
        # @param name [String, Symbol] Name of the value: last key of the path
        # @return [Array<String>, nil] Types, see `smart_convert`, `nil` if any
        def types_by_name(name) = Secret::Hider.instance.secret_name?(name) ? %w[string boolean] : nil
      end

      attr_accessor :ask_missing_mandatory, :ask_missing_optional
      attr_writer :fail_on_missing_mandatory

      # @param program_name [String] Name of the program
      # @param argv [Array<String>, nil] Command line arguments to parse
      def initialize(program_name, argv = nil)
        @registry = Option::Registry.new
        # do we ask missing options and arguments to user ?
        @ask_missing_mandatory = false # STDIN.isatty
        # ask optional options if not provided and in interactive
        @ask_missing_optional = false
        # get_option fails if a mandatory parameter is asked
        @fail_on_missing_mandatory = true
        # Values from presets and env vars, for options not declared yet: option symbol -> [{value:, source:}]
        @pending_values = {}
        # `true` when options were declared or presets added since last parse
        @parse_needed = true
        # options can also be provided by env vars : --param-name -> ASCLI_PARAM_NAME
        env_prefix = program_name.upcase + CommandLine::Option::NAME_SEP_SYMBOL
        ENV.each do |k, v|
          add_pending_value(k.delete_prefix(env_prefix).downcase.to_sym, v, :env, replace: true) if k.start_with?(env_prefix)
        end
        Log.dump(:env, @pending_values)
        @command_line = CommandLine.new(argv || [])
        # Deprecated options: given to keys `interactive` and `ask_optional` of option `ui`, declared by the runner (else they set the same state), read with `#interactive?`
        declare(:interactive, description: 'Use interactive input of missing params', allowed: Option::Type::BOOLEAN, default: false, on_set: method(:ask_missing_mandatory=),
          deprecation: {last: '4.30.0', message: 'use --ui.interactive', key: 'ui.interactive'})
        declare(:ask_options, description: 'Ask even optional options', allowed: Option::Type::BOOLEAN, default: false, on_set: method(:ask_missing_optional=),
          deprecation: {last: '4.30.0', message: 'use --ui.ask_optional', key: 'ui.ask_optional'})
      end

      # @return [Boolean] `true` if missing mandatory options and arguments are asked to the user: `ui.interactive` (or deprecated option `interactive`), or within `#with_interactive`
      def interactive? = @ask_missing_mandatory ? true : false

      # Declare an option
      # @param option_symbol [Symbol] option name
      # @param description   [String, nil] description for help; if nil, derived from schema
      # @param short         [String] short option name
      # @param allowed       [Object] Allowed values, see `Option::Value`.
      #   When `schema:` is provided:
      #   - Omit `allowed:` when the schema has a single type (`type: object/array`): it is inferred automatically.
      #   - Omit `allowed:` when the schema uses `oneOf`/`anyOf` and all branches are `object`: `Hash` is inferred.
      #   - Use `allowed: [Hash, String]` when the option additionally accepts a plain String shorthand;
      #     the schema then documents the Hash form and `=help` still shows it.
      # @param default       [Object] default value
      # @param on_set       [#call]  Called with the new value each time the value is set (e.g. a `Method`, or a lambda).
      #   For a flag (`Option::Type::NONE`): called without argument when the flag is found
      # @param shorthand     [String] For a `Hash` option: a `String` value is stored as `{shorthand => value}`
      # @param convert       [#call]  For a `Hash` option: called with a new `Hash` value, returns the value to store, before merge (e.g. conversion of a deprecated form)
      # @param deprecation   [Hash, nil] deprecation: `{last:, message:}`, see `Deprecation`. With `key:`, the value is given to this key of another option (see `#key_setter`),
      #   and `on_set` is called only if that option is not declared
      # @param schema        [String] schema path documenting the Hash form of this option
      # @param complete      [Symbol, nil] values proposed by shell completion, one of `Complete::KINDS`
      # @param security      [Symbol, nil] most restrictive security level at which the option is available, see `Security`
      # @param sent_to       [Symbol, Array<Symbol>, false, nil] for a secret option: options with the URLs that receive the secret (default: `url`), see `Option::Value`
      # @param help_depth    [Integer] for an option with a schema: levels of keys listed in help, one line each, `0`: none, see `Option::Value#help_keys`
      # @param origin        [String, nil] file where the option is declared (e.g. of a plugin), `nil`: by the engine
      # @param block [Proc] Block to execute when option is found
      def declare(option_symbol, description: nil, short: nil, allowed: nil, default: nil, on_set: nil, shorthand: nil, convert: nil, deprecation: nil, schema: nil, complete: nil, security: nil, sent_to: nil,
        help_depth: Option::Value::DEFAULT_HELP_DEPTH, origin: nil, &block)
        Aspera.assert_type(option_symbol, Symbol)
        Aspera.assert(!@registry.declared?(option_symbol)) { "#{option_symbol} already declared" }
        if on_set && allowed.eql?(Option::Type::NONE)
          Aspera.assert(block.nil?) { "#{option_symbol}: flag with both on_set and block" }
          block = on_set
          on_set = nil
        end
        deprecation = Deprecation.create(deprecation)
        on_set = key_setter(option_symbol, deprecation.key, convert: deprecation.convert, on_set: on_set) unless deprecation&.key.nil?
        # An abbreviation already used on command line must stay unambiguous
        @command_line.abbreviated_option_tokens.each do |tok|
          Aspera.assert(!option_symbol.to_s.start_with?(tok.name), type: BadArgument) do
            "Ambiguous option #{tok.raw}: used as #{self.class.option_name_to_line(tok.abbreviation_of)}, but also matches #{self.class.option_name_to_line(option_symbol)}"
          end
        end
        option = @registry.add(
          Option::Value.new(
            option:      option_symbol,
            description: description,
            allowed:     allowed,
            on_set:      on_set,
            shorthand:   shorthand,
            convert:     convert,
            deprecation: deprecation,
            schema:      schema,
            complete:    complete,
            security:    security,
            sent_to:     sent_to,
            help_depth:  help_depth
          ),
          short: short
        )
        option.default = default
        option.origin = origin
        description = option.description
        Aspera.assert(!description.nil?) { "#{option_symbol}: no description and no schema to derive one from" }
        Aspera.assert(description[-1] != '.') { "#{option_symbol} ends with dot" }
        Aspera.assert(description[0] == description[0].upcase) { "#{option_symbol} description does not start with an uppercase" }
        Aspera.assert(!['hash', 'extended value'].any? { |s| description.downcase.include?(s) }) { "#{option_symbol} shall use :allowed instead of hash/extended value in option description" }
        set_option(option_symbol, default, source: :default, warn_deprecation: false) unless default.nil?
        if option.flag?
          Aspera.assert(block.respond_to?(:call)) { "missing execution block for #{option_symbol}" }
          option.block = block
        end
        @parse_needed = true
        Log.log.trace1 { "declare: #{option_symbol}, group: #{option.group}, short: #{short}" }
      end

      # Set the current help section group name for subsequent declarations
      # @param name [String] group name, shown as section header in help text
      def group(name)
        @registry.group = name
      end

      # Low-level positional argument reader.
      # Prefer `Base#resolve_argument` from action methods.
      # The only direct call from outside `Cli::Parser` and `Cli::Plugins::Base` is to retrieve the list of files.
      # @param descr       [String]  Description for help
      # @param mandatory   [Boolean] `true`: raise error no more argument
      # @param multiple    [Boolean] `true`: return all remaining arguments (Array). String: until marker
      # @param accept_list [Array<Symbol>, nil] list of allowed values
      # @param validation  [Class, Array, nil] Accepted value type(s) or list of Symbols
      # @param aliases     [Hash] map of aliases: key = alias, value = real value
      # @param default     [Object] default value
      # @param evaluate    [Symbol]  `:extended`: extended value, `:smart`: also `true`, `yes`, `false`, `no` and numbers, `:none`: as typed
      # @param types       [Array<String>, nil] With `evaluate: :smart`: types expected, see `Parser.smart_convert`
      # @return [Object, Array, nil] one value, list or nil (if optional and no default)
      def get_next_argument(descr, mandatory: true, multiple: false, accept_list: nil, validation: Option::Type::STRING, aliases: nil, default: nil, schema: nil, evaluate: :extended, types: nil)
        ensure_parsed
        Aspera.assert_array_all(accept_list, Symbol) unless accept_list.nil?
        Aspera.assert_hash_all(aliases, Symbol, Symbol) unless aliases.nil?
        validation = Symbol unless accept_list.nil?
        validation = [validation] unless validation.is_a?(Array) || validation.nil?
        Aspera.assert_array_all(validation, Class) { 'validation' } unless validation.nil?
        descr = "#{descr}#{add_types_info(validation)}"
        result =
          if !@command_line.pending_arguments.empty? then read_arguments(descr, multiple: multiple, validation: validation, accept_list: accept_list, aliases: aliases, evaluate: evaluate, types: types)
          elsif !default.nil? then default
          elsif mandatory then get_interactive(descr, multiple: multiple, accept_list: accept_list, aliases: aliases, schema: schema)
          end
        Log.log.trace1 { "#{descr}=#{result}" }
        result = aliases[result] if aliases&.key?(result)
        result = convert_argument(result, validation)
        (multiple ? result : [result]).each { |value| validate_argument(value, validation: validation, descr: descr, schema: schema) } if validation && (mandatory || !result.nil?)
        result
      end

      # Resource identifier as positional parameter
      #
      # @param description [String]  description of the identifier
      # @param multiple    [Boolean] `true`: read a list of IDs (bulk operation)
      # @param mandatory   [Boolean] `false`: the identifier may be absent, then `default` is returned
      # @param default     [Object]  value when the identifier is absent and not mandatory
      # @param block       [Proc]    block to search for identifier based on attribute value
      # @return [String, Array<String>] identifier or list of IDs (if `multiple`)
      # @yieldparam field [String] The field name from percent selector
      # @yieldparam value [String] The value from percent selector
      # @yieldreturn [String] Resolved identifier
      def instance_identifier(description: 'identifier', multiple: false, mandatory: true, default: nil, &block)
        res_id = get_next_argument(description, multiple: multiple, mandatory: mandatory, default: default)
        # Can be an Array
        if res_id.is_a?(String) && (m = Parser.percent_selector(res_id))
          Aspera.assert(block_given?, type: Cli::BadArgument) { "Percent syntax for #{description} not supported in this context" }
          res_id = yield(m[:field], m[:value])
        end
        res_id
      end

      # Get next positional command argument from accepted list
      # @param command_list [Array<Symbol>] accepted command names
      # @param aliases      [Hash, nil] command aliases
      # @return [Symbol] selected command
      def get_next_command(command_list, aliases: nil)
        command = get_next_argument('command', accept_list: command_list, aliases: aliases)
        @command_line.mark_command
        command
      end

      # Check whether an option has already been declared in this manager
      # @param option_symbol [Symbol] name of the option
      # @return [Boolean]
      def option_declared?(option_symbol)
        @registry.declared?(option_symbol)
      end

      # @return [Hash{Symbol => Option::Value}] all declared options (read-only view)
      def declared_options = @registry.options

      # Get an option definition by name
      # @param option_symbol [Symbol] name of the option
      # @return [Option::Value] Option definition
      # @raise [Cli::BadArgument] if option not found
      def option_def(option_symbol)
        @registry.fetch(option_symbol)
      end

      # Get an option value by name, can return nil
      # ask interactively if requested/required
      # @param option_symbol [Symbol] name of the option to retrieve
      # @param mandatory [Boolean] if true, raise error if option not set
      # @param schema [String, nil] contextual schema path override; when set, raises SchemaRequest
      #   if the option value is 'help' (used for --query whose schema depends on the current command)
      # @param complete [Boolean] `true`: the value is used as is (no other source completes it): checked against the schema of the option, with its `required` properties
      # @api public
      def get_option(option_symbol, mandatory: false, schema: nil, complete: false)
        Aspera.assert_type(option_symbol, Symbol)
        ensure_parsed
        option = option_def(option_symbol)
        result = option.value
        # Contextual schema: raise SchemaRequest when value is 'help'
        raise SchemaRequest.new(:option, option_symbol.to_s, schema) if schema && result.eql?(SchemaRequest::KEYWORD)
        # Do not fail for manual generation if option mandatory but not set
        return :skip_missing_mandatory if result.nil? && mandatory && !@fail_on_missing_mandatory
        if result.nil?
          if !@ask_missing_mandatory
            Aspera.assert(!mandatory, type: Cli::BadArgument) { "Missing mandatory option: #{option_symbol}" }
          elsif @ask_missing_optional || mandatory
            result = get_interactive(option_symbol.to_s, accept_list: option.values, schema: option.schema)
            set_option(option_symbol, result, source: :interactive)
          end
        end
        option.validate_complete(result) if complete
        check_credential_host(option) if result.is_a?(String)
        check_credentials_in(option, result) if result.is_a?(Hash) || result.is_a?(Array)
        result
      end

      # When a secret option is read (by name, see `Option::Value#sent_to`), refuse (at levels medium and high) to send a secret of the server's configuration
      # to a URL that is not in its configuration, e.g. chosen by a client: option `url`, or the options declared by the secret option.
      # @param secret [Option::Value] the secret option being read
      def check_credential_host(secret)
        secret.sent_to.each do |url_symbol|
          next unless option_declared?(url_symbol)
          url = option_def(url_symbol)
          Security.instance.check_credential_host(
            what:          url_symbol.eql?(:url) ? "option #{secret.option}" : "option #{secret.option} (sent to option #{url_symbol})",
            secret:        secret.value,
            secret_source: secret.source,
            url:           url.value,
            url_source:    url.source
          )
        end
      end

      # Refuse (at levels medium and high) to send a secret of the server's configuration that is in the value of an option (`Hash`) to a host that is not in its configuration:
      # keys of the value (`x-sent-to` in the schema of the option, default `url`), and options declared by `sent_to:` (e.g. `cos` `service_credentials` to `identity`).
      # @param option [Option::Value] the option being read
      # @param value  [Hash, Array]   its value
      def check_credentials_in(option, value)
        hosts = option.sent_to.filter_map do |url_symbol|
          next unless option_declared?(url_symbol)
          url = option_def(url_symbol)
          [url.value, url.source]
        end
        Security.instance.check_credentials_in(value, what: "option #{option.option}", schema: option.schema_reader, hosts: hosts)
      end

      # Set an option value by name: store value and call the `on_set` callback
      # String is given to extended value
      # @param option_symbol [Symbol] option name
      # @param value  [String] Value to set
      # @param source [Symbol] `Option::Source` of value
      # @param final [Boolean] Value is final: values from a lower source (preset, environment) are ignored
      # @param configured [Boolean] Value of a preset read from the configuration, see #add_option_preset
      # @param path       [Array<String>, nil] Dot path of the key to set, see `Option::Value#assign_value`
      # @param converted  [Boolean] Value given by another option, see #key_setter
      def set_option(option_symbol, value, source: :code, warn_deprecation: true, final: false, configured: false, path: nil, converted: false)
        Aspera.assert_type(option_symbol, Symbol)
        option_def(option_symbol).assign_value(value, source: source, warn_deprecation: warn_deprecation, final: final, configured: configured, path: path, converted: converted)
      end

      # `on_set` callback of an option with the same state as a key of a `Hash` option (a deprecated option, or a shorthand).
      # The value is given to this key, with its source: the `Hash` option holds the state, and the source with the highest priority wins, whatever the option it uses
      # (e.g. `--ui.interactive=no` with `interactive` in a preset, or the opposite), and whatever the order in which the sources are read (see `Option::Value#merge_by_priority`).
      # The default value of the option is not given: the state has its own.
      # @param option_symbol [Symbol]      Option
      # @param key           [String]      Path of the key, e.g. `ui.interactive`, or name of the option that replaces the whole option, e.g. `http`
      # @param convert       [#call, nil]  Gives the value of the key from the one of the option
      # @param on_set        [#call, nil]  Called instead, if the option of the key is not declared (e.g. a parser without the global options)
      # @param same_source   [Boolean]     With a value of the key from the same source: `false`: the key wins, whatever the order, `true`: the last one wins
      # @return [Proc]
      def key_setter(option_symbol, key, convert: nil, on_set: nil, same_source: false)
        name, *path = key.split('.')
        name = name.to_sym
        Aspera.assert(convert.nil? || !path.empty?) { "#{option_symbol}: a value cannot be converted for a whole option" }
        lambda do |value|
          # A container has an empty value while it is declared
          next unless option_declared?(option_symbol)
          option = option_def(option_symbol)
          next if [nil, :default].include?(option.source)
          next on_set&.call(value) unless option_declared?(name)
          given = option.last_given
          if path.empty?
            # Same keys: only the ones given now, with their own source: the other option merges them
            source = given.source
            configured = given.configured
            value = given.value
          else
            source = option.source
            # Values added from several sources (list): values of the operator only if all of them are
            configured = value.is_a?(Array) ? option.givens.all? { |g| g.configured || g.source.eql?(:default) } : given.configured
            value = convert.call(value) unless convert.nil?
            value = path.reverse.reduce(Parser.symbols_to_strings(value)) { |v, k| {k => v} }
          end
          kept = same_source ? value : keys_not_given(name, value, source)
          next if kept.empty?
          # Dot path (e.g. `--http-options.ssl_options.0=x`): the same key is set
          key_path = given.path if path.empty? && kept.eql?(value)
          set_option(name, key_path.nil? ? kept : given.leaf, source: source, warn_deprecation: false, configured: configured, path: key_path, converted: true)
        end
      end

      # Set option to `nil`
      # @param option_symbol [Symbol] option name
      # @return [nil]
      def clear_option(option_symbol)
        Aspera.assert_type(option_symbol, Symbol)
        option_def(option_symbol).clear
      end

      # Adds each of the keys of specified hash as an option.
      # Values are applied by the next parse, and never override a value from env or command line.
      # @param preset_hash [Hash]    Options to add
      # @param where       [String]  Where the value comes from (for logs)
      # @param override    [Boolean] `false` for plugin default presets: lower priority than other presets
      # @param configured  [Boolean] `true`: preset read from the configuration (by its name), its values are the ones of the operator, as a client cannot change
      #   the configuration at levels `medium` and `high`: not restricted by the security level. `false`: e.g. a `Hash` given by the client
      def add_option_preset(preset_hash, where, override: true, configured: false)
        Aspera.assert_type(preset_hash, Hash)
        Log.log.debug { "add_option_preset: #{preset_hash}, #{where}, #{override}" }
        source = override ? :preset : :plugin_preset
        preset_hash.each do |k, v|
          # Ignore comment/meta keys (e.g. _comment, _description)
          next if k.to_s.start_with?(PresetManager::Key::META_PREFIX)
          add_pending_value(k.to_sym, v, source, replace: override, configured: configured)
        end
        @parse_needed = true
      end

      # Allows a plugin to add an argument as next argument to process
      # @param argument [String] argument value to prepend
      # @return [nil]
      def unshift_next_argument(argument)
        @command_line.unshift_argument(argument)
        nil
      end

      # Check if there are no pending positional arguments
      # @return [Boolean] true if no pending positional arguments
      def command_or_arg_empty?
        ensure_parsed
        @command_line.pending_arguments.empty?
      end

      # Check the next pending positional argument, without consuming it
      # @param values [Array<String>] values to compare with
      # @return [Boolean] true if the next pending positional argument is one of values
      def next_argument_in?(values)
        ensure_parsed
        values.include?(@command_line.pending_arguments.first)
      end

      # Check the next pending positional arguments, without consuming them
      # @param values [Array<String>] values to compare with, in order
      # @param abbreviated [Boolean] `true` to also accept the beginning of each value, as for commands
      # @return [Boolean] true if the next pending positional arguments are values
      def next_arguments?(values, abbreviated: false)
        ensure_parsed
        arguments = @command_line.pending_arguments.first(values.length)
        return arguments.eql?(values) unless abbreviated
        arguments.length.eql?(values.length) && values.zip(arguments).all? { |value, argument| !argument.empty? && value.start_with?(argument) }
      end

      # @return [String, nil] Next positional argument, not consumed; `nil` if none
      def next_argument
        ensure_parsed
        @command_line.pending_arguments.first
      end

      # Check for unprocessed options or arguments error messages
      # @param after_error [Boolean] `true` if an error was already reported: positional arguments are then not consumed because of this error, not reported
      # @return [Array<String>] list of error messages for unprocessed tokens
      def final_errors(after_error: false)
        begin
          ensure_parsed
        rescue StandardError => e
          # already in error processing: report only unprocessed tokens
          Log.log.debug { "final parse: #{e}" }
        end
        result = []
        result.push("unprocessed options: #{@command_line.pending_options}") unless @command_line.pending_options.empty?
        result.push("unprocessed values: #{@command_line.pending_arguments}") unless after_error || @command_line.pending_arguments.empty?
        result
      end

      # Refuse the long options of the command line that are not declared, and cannot be declared later (e.g. mistyped):
      # called before the command is executed, so that it is not executed without them.
      # Not checked here: options declared later and short options (see `final_errors`), values of presets and environment variables.
      # @yieldreturn [Set<Symbol>] Names of the options that may be declared later: evaluated only if a long option is not declared
      # @return [nil]
      # @raise [UnknownOptions] If a long option is not declared, and is not one of these names, or an abbreviation of one
      def refuse_unknown_options
        ensure_parsed
        pending = @command_line.pending_option_tokens.select { |tok| tok.short_char.nil? }
        return if pending.empty?
        names = yield.map(&:to_s)
        # As `Option::Registry#by_long`: no abbreviation with dot-path notation
        unknown = pending.reject { |tok| names.include?(tok.name) || (tok.dot_path.nil? && names.any? { |name| name.start_with?(tok.name) }) }
        raise UnknownOptions, "unprocessed options: #{unknown.map(&:to_s)}" unless unknown.empty?
        nil
      end

      # Get long options with a value from command line, used to generate a config in config file.
      # They are marked as processed.
      # @param after_command [Boolean] `true`: only options placed after the last command word
      # @return [Hash] options with value, dotted notation expanded
      def unprocessed_options_with_value(after_command: false)
        ensure_parsed
        result = {}
        @command_line.each_long_option_with_value(after_command: after_command) do |tok|
          path = [tok.name, *tok.dot_path]
          declare_secrets(path.last, tok.value)
          Log.log.debug { "option #{path.join(DotContainer::SEPARATOR)}=#{Secret::Hider.instance.hidden_copy(tok.value)}" }
          DotContainer.dotted_to_container(path, Parser.smart_convert(tok.value, types: option_value_types(declared_options[tok.name.to_sym], path)), result)
        end
        result
      end

      # @param only_defined [Boolean] if true, only return options that were defined
      # @return [Hash] options as taken from config file and command line just before command execution
      def known_options(only_defined: false)
        result = {}
        @registry.options.each_key do |option_symbol|
          v = get_option(option_symbol)
          result[option_symbol] = v unless only_defined && v.nil?
        rescue => e
          result[option_symbol] = e.to_s
        end
        result
      end

      # Apply values of options declared so far: from presets, env vars and command line.
      # Can be called any number of times: tokens of options not declared yet are kept for a later call.
      # Called automatically on read of option or argument, but must be called explicitly
      # when values set by `on_set` callbacks are used.
      def parse_options!
        Log.log.trace1('parse_options!'.red)
        @parse_needed = false
        apply_pending_values
        @command_line.pending_option_tokens.each { |tok| apply_option_token(tok) }
        # Presets loaded by a command line option (e.g. `-P`)
        apply_pending_values
        Log.log.trace1 { "unprocessed options: #{@command_line.pending_options}" }
      end

      # Execute the block with interactive input of missing mandatory options and arguments, as with `--ui.interactive=yes`.
      # The previous state is restored afterwards, so that interactive input does not leak to the rest of the command.
      # @param enabled [Boolean] `false`: execute the block with current state
      # @return [Object] result of the block
      def with_interactive(enabled: true)
        previous = @ask_missing_mandatory
        @ask_missing_mandatory = true if enabled
        yield
      ensure
        @ask_missing_mandatory = previous
      end

      # Prompt user for missing option or argument, or raise if not interactive
      # @param descr        [String] option name, or argument description
      # @param multiple     [Boolean, String] `true` if multiple values expected
      # @param accept_list  [Array<Symbol>, nil] List of expected values
      # @param aliases      [Hash, nil] aliases of values, for error message
      # @param schema       [String, nil] schema of value, for error message
      # @return [String] user input
      def get_interactive(descr, multiple: false, accept_list: nil, aliases: nil, schema: nil)
        option = @registry.options[descr.to_sym]
        default_prompt = "#{option ? 'option' : 'argument'}: #{descr}"
        if !@ask_missing_mandatory
          message = "Missing #{default_prompt}"
          message = self.class.multi_choice_assert_msg(message, accept_list, aliases: aliases) if accept_list
          message += "\n#{TerminalFormatter.hint}Give `#{SchemaRequest::KEYWORD}` as argument to retrieve the schema of the missing argument." if schema
          raise Cli::MissingArgument, message
        end
        # Ask interactively
        result = []
        $stderr.puts(' (one per line, end with empty line)') if multiple # rubocop:disable Style/StderrPuts
        loop do
          prompt = default_prompt
          prompt = "#{accept_list.join(' ')}\n#{default_prompt}" if accept_list
          entry = prompt_user_input(prompt, sensitive: option&.sensitive)
          break if entry.empty? && multiple
          entry = ExtendedValue.instance.evaluate(entry, context: 'interactive input')
          entry = self.class.get_from_list(entry, descr, accept_list) if accept_list
          return entry unless multiple
          result.push(entry)
        end
        result
      end

      # Read remaining args and build an `Array` or `Hash`
      # When used in an option value, only positional arguments after the option are used.
      # @param end_marker [String] Argument to `@:` extended value
      # @return [Hash, Array] Object representing dot-path values
      def args_as_extended(end_marker)
        end_marker = SpecialValues::EOA if end_marker.empty?
        result = nil
        @command_line.with_arguments_after_current_option do
          get_next_argument('args', multiple: end_marker).each do |argument|
            Aspera.assert(argument.include?(CommandLine::Option::VALUE_SEP), type: BadArgument) { "Argument collected by @: does not include #{CommandLine::Option::VALUE_SEP}: #{argument} (end marker: #{end_marker})" }
            path, value = argument.split(CommandLine::Option::VALUE_SEP, 2)
            path = path.split(DotContainer::SEPARATOR)
            result = DotContainer.dotted_to_container(path, Parser.smart_convert(value, types: Parser.types_by_name(path.last)), result)
          end
        end
        result
      end

      # Generate help text for all declared options, grouped by section.
      # @param banner [String, nil] Optional banner text to prepend
      # @return [String] Formatted help text
      def help_text(banner: nil)
        rows = []
        current_group = nil
        @registry.options.each do |sym, opt|
          # deprecated options are still accepted (with a warning), but not advertised
          next if opt.deprecation
          if opt.group != current_group
            current_group = opt.group
            rows << [{value: "OPTIONS: #{current_group}", colspan: 2}]
          end
          short_part = opt.short ? "-#{opt.short}, " : '    '
          flag = "#{short_part}#{symbol_to_option(sym, option_display_value(opt))}"
          rows << [flag, opt.description]
          help_keys(sym).each { |key| rows << ["      #{key[:name]}#{CommandLine::Option::VALUE_SEP}#{key[:value]}", key[:description]] }
        end
        # Loaded on use: slow
        require 'terminal-table'
        table = Terminal::Table.new(rows: rows, style: {border: help_border, padding_left: 0, padding_right: 2})
        banner.nil? ? table.to_s : "#{banner}\n#{table}"
      end

      # Keys of the `Hash` value of an option listed in help, one line each, see `Option::Value#help_keys`
      # @param option_symbol [Symbol] name of option
      # @return [Array<Hash>] for each key:
      #   `name`: option with dot path of key (e.g. `--out.query`),
      #   `value`: placeholder of its value in help, as `option_display_value`,
      #   `allowed`: allowed values or type, as `Option::Value#allowed_info`, `nil` for any `String`,
      #   `description`: one line
      def help_keys(option_symbol)
        option_def(option_symbol).help_keys.map do |path, node|
          types = Array(node['type']) - ['null']
          type = KEY_TYPES[types.first] if types.one?
          {
            name:        "#{self.class.option_name_to_line(option_symbol)}#{DotContainer::SEPARATOR}#{path}",
            value:       node['enum'] ? key_enum_display(node['enum']) : type&.first || 'VALUE',
            allowed:     node['enum'] ? node['enum'].join('|') : type&.last,
            description: Schema::Reader.summary(node).to_s
          }
        end
      end

      # ======================================================
      private

      # JSON type of a key of a `Hash` option (see `#help_keys`) => placeholder of its value in help, and allowed values or type.
      # A `string`, or a value of several types (e.g. a duration: a number or a string), is any value: `VALUE`.
      # `type` is a list for a nullable value, e.g. `[string, 'null']`.
      KEY_TYPES = {
        'boolean' => ['yes|no', BoolValue::ALL.join('|')],
        'integer' => %w[INT Integer],
        'number'  => %w[FLOAT Float],
        'object'  => %w[HASH Hash],
        'array'   => %w[LIST Array]
      }.freeze

      # @return [Terminal::Table::AsciiBorder] Border with all visible characters removed, for `help_text`
      def help_border
        Terminal::Table::AsciiBorder.new.tap do |b|
          b.top = false
          b.bottom = false
          b.left = false
          b.right = false
          b.remove_verticals
          b.remove_horizontals
        end
      end

      # Parse if options were declared or presets added since last parse
      def ensure_parsed
        parse_options! if @parse_needed
      end

      # Add a type to the message if not special types
      # @param types [Array<Class>] types to add
      # @return [String] Types if relevant
      def add_types_info(types)
        # The standard input is given as `-` or `@stdin:stream`, see `Argument#stdin`
        types -= [StandardInput] if types
        return '' if !types || types.empty? || types.eql?(Option::Type::ENUM) || types.eql?(Option::Type::BOOLEAN) || types.eql?(Option::Type::STRING)
        " (#{types.map(&:name).join(', ')})"
      end

      # Consume positional arguments, and evaluate them as told by `evaluate`
      # @return [Object, Array] one value, or list if `multiple`
      def read_arguments(descr, multiple:, validation:, accept_list:, aliases:, evaluate:, types:)
        values = @command_line.shift_arguments(multiple)
        context = "argument: #{descr}"
        case evaluate
        when :extended then values = values.map { |v| ExtendedValue.instance.evaluate(v, context: context, allowed: validation) }
        when :smart then values = values.map { |v| Parser.smart_convert(v, types: types, context: context, allowed: validation) }
        when :none then nil
        else Aspera.error_unexpected_value(evaluate)
        end
        # If expecting list and only one arg of type array : it is the list
        values = values.first if multiple && values.length.eql?(1) && values.first.is_a?(Array)
        if accept_list
          allowed_values = accept_list + (aliases&.keys || [])
          values = values.map { |v| self.class.get_from_list(v, descr, allowed_values) }
        end
        multiple ? values : values.first
      end

      # Convert argument to expected type, when unambiguous
      # @param value      [Object] argument value
      # @param validation [Array<Class>, nil] accepted types
      # @return [Object] converted value
      def convert_argument(value, validation)
        # if value comes from JSON/YAML, it may come as Integer
        return value.to_s if value.is_a?(Integer) && validation.eql?(Option::Type::STRING)
        return value unless value.is_a?(String) && validation.eql?(Option::Type::INTEGER)
        Integer(value, 10, exception: false).tap { |i| raise Cli::BadArgument, "Invalid integer: #{value}" if i.nil? }
      end

      # Validate a single argument value.
      # @param value      [Object]        the value to validate
      # @param validation [Array<Class>]  accepted types
      # @param descr      [String]        argument description (for error messages)
      # @param schema     [String, nil]   schema path for SchemaRequest and validation
      # @raise [SchemaRequest] when the value is 'help' and validation includes Hash.
      # @raise [BadArgument] when the value's type is not in the validation list.
      # @raise [BadArgument] when the value does not match its schema.
      def validate_argument(value, validation:, descr:, schema:)
        raise SchemaRequest.new(:argument, descr, schema) if validation.include?(Hash) && value.eql?(SchemaRequest::KEYWORD)
        raise BadArgument,
          "Argument #{descr} is a #{value.class} but must be #{'one of: ' if validation.length > 1}#{validation.map(&:name).join(', ')}" \
          unless validation.any? { |t| value.is_a?(t) }
        errors = Schema::Validator.instance.errors(value, schema) if schema && (value.is_a?(Hash) || value.is_a?(Array))
        raise BadArgument, "Argument #{descr}: #{errors.join('; ')} (give `#{SchemaRequest::KEYWORD}` as argument for schema)" unless errors.nil? || errors.empty?
      end

      # @param opt [Option::Value] option descriptor
      # @return [String, nil] placeholder shown in flag column, or nil for flags
      def option_display_value(opt)
        case opt.kind
        when :flag    then nil
        when :boolean then 'yes|no'
        when :integer then 'INT'
        when :float   then 'FLOAT'
        when :enum
          opt.values&.any? && opt.values.length <= 4 ? opt.values.join('|') : 'ENUM'
        else
          if opt.types&.include?(Hash) || !opt.schema.nil?
            'HASH'
          elsif opt.types&.include?(Array)
            'LIST'
          else
            'VALUE'
          end
        end
      end

      # @param values [Array] values of the `enum` of a key
      # @return [String] placeholder of the value in help, as `option_display_value`
      def key_enum_display(values) = values.length <= 4 ? values.join('|') : 'ENUM'

      # Apply a command line option token if its option is declared, else keep it for later.
      # @param tok [Option] option token
      def apply_option_token(tok)
        return if tok.consumed
        option = tok.short_char ? @registry.by_short(tok.short_char) : resolve_long_name(tok)
        return if option.nil?
        if option.flag?
          flags = flag_options(tok, option)
          return if flags.nil?
          @command_line.consume(tok, takes_value: false)
          flags.each { |f| f.block.call }
        else
          value = @command_line.consume(tok, takes_value: true)
          @command_line.with_current_option(tok) do
            if tok.dot_path.nil?
              option.assign_value(value, source: :cmdline)
            else
              # The value is evaluated here, with the types of the key
              option.assign_value(Parser.smart_convert(value, types: option_value_types(option, [tok.name, *tok.dot_path])), source: :cmdline, path: tok.dot_path)
            end
          end
        end
      end

      # @param option [Option::Value, nil] Option, `nil` if not declared
      # @param path   [Array<String>]      Name of the option, and keys of the value in the option, if any
      # @return [Array<String>, nil] Types of the value: from the schema of the option, else from its name, see `Parser.smart_convert`
      def option_value_types(option, path) = option&.key_types(path.drop(1)) || Parser.types_by_name(path.last)

      # Flags to execute for a flag token: `--help`, `-h`, or combined `-hN`
      # @param tok    [Option]      flag token
      # @param option [Option::Value] declared flag option
      # @return [Array<Option::Value>, nil] flags, or `nil` if combined flags are not all declared yet
      # @raise [BadArgument] if a value is given
      def flag_options(tok, option)
        if tok.short_char.nil?
          Aspera.assert(!tok.inline? && tok.dot_path.nil?, type: BadArgument) { "Option #{self.class.option_name_to_line(option.option)} does not take a value" }
          return [option]
        end
        flags = [option, *tok.inline_value.to_s.chars.map { |c| @registry.by_short(c) }]
        return if flags.any?(&:nil?)
        Aspera.assert(flags.all?(&:flag?), type: BadArgument) { "Option -#{tok.short_char} does not take a value: #{tok.raw}" }
        flags
      end

      # Resolve long option name: exact match, or unique abbreviation (recorded on token).
      # @param tok [Option] long option token
      # @return [Option::Value, nil] declared option, or `nil` if not declared yet
      # @raise [BadArgument] if abbreviation is ambiguous
      def resolve_long_name(tok)
        # No abbreviation with dotted notation
        option = @registry.by_long(tok.name, allow_abbreviation: tok.dot_path.nil?)
        tok.abbreviation_of = option.option if !option.nil? && !option.option.to_s.eql?(tok.name)
        option
      end

      # Generate command line option string from option symbol
      # @param symbol  [Symbol]      option name
      # @param opt_val [String, nil] optional value placeholder
      # @return [String] formatted option string (e.g. "--option=VALUE")
      def symbol_to_option(symbol, opt_val = nil)
        result = self.class.option_name_to_line(symbol)
        opt_val.nil? ? result : "#{result}#{CommandLine::Option::VALUE_SEP}#{opt_val}"
      end

      # @param option_symbol [Symbol] `Hash` option
      # @param value         [Hash]   Value given to it by a deprecated option
      # @param source        [Symbol] `Option::Source` of this value
      # @return [Hash] Copy of value without the keys given to the option itself by a source of the same priority
      def keys_not_given(option_symbol, value, source)
        priority = Option::Source.priority(source)
        option_def(option_symbol).givens.reject(&:converted).select { |given| Option::Source.priority(given.source).eql?(priority) }.reduce(value) { |v, given| Parser.except_keys(v, given.value) }
      end

      # Keep value from preset or env until option is declared
      # @param option_symbol [Symbol]  option name
      # @param value         [Object]  value
      # @param source        [Symbol]  `Option::Source`
      # @param replace       [Boolean] replace a pending value from same source
      # @param configured    [Boolean] value of a preset read from the configuration, see #add_option_preset
      def add_pending_value(option_symbol, value, source, replace:, configured: false)
        declare_secrets(option_symbol, value)
        entries = (@pending_values[option_symbol] ||= [])
        index = entries.index { |e| e[:source].eql?(source) }
        if index.nil?
          entries.push({value: value, source: source, configured: configured})
        elsif replace
          entries[index] = {value: value, source: source, configured: configured}
        end
      end

      # Declare secret values of an option not declared yet, by option name (as `Option::Value#store` does for a declared option),
      # so that they are hidden wherever they appear (logs, results), also in a structure (e.g. `{value:, source:}` of a pending value)
      # @param name  [Symbol, String] option name
      # @param value [Object]         value
      def declare_secrets(name, value)
        Secret::Hider.instance.add_named_secrets(name, value)
      end

      # Apply pending values (presets, env) of declared options, lowest priority first
      def apply_pending_values
        ready = @pending_values.select { |k, _| @registry.declared?(k) }
        ready.each_key { |k| @pending_values.delete(k) }
        ready.each do |option_symbol, entries|
          entries.sort_by { |e| Option::Source.priority(e[:source]) }.each do |e|
            set_option(option_symbol, e[:value], source: e[:source], configured: e[:configured])
          end
        end
      end

      # Percent selector: select by this field for this value
      REGEX_LOOKUP_ID_BY_FIELD = /^%([^:]+):(.*)$/

      private_constant :REGEX_LOOKUP_ID_BY_FIELD
    end
  end
end
