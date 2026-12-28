# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../option'
require_relative 'type'
require_relative 'source'
require_relative '../bool_value'
require_relative '../complete'
require_relative '../error'
require_relative '../extended_value'
require_relative '../security'
require_relative '../deprecation'
require_relative '../../secret/hider'
require_relative '../../schema/registry'
require_relative '../../schema/validator'
require_relative '../../units/duration'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../dot_container'
require_relative '../../hash_ext'
using Aspera::HashExt

module Aspera
  module Cli
    class Option
      # Declared option: type, value, and where the value is stored.
      class Value
        # Default levels of keys of a `Hash` option listed in help, see `#help_keys`
        DEFAULT_HELP_DEPTH = 1
        # [Symbol] Name of option
        attr_reader :option
        # [Array<Class>, nil] List of allowed types, `nil` for no validation
        attr_reader :types
        # [#call, nil] Called with the new value each time the value is set
        attr_reader :on_set
        # [Symbol] How values are converted: :flag, :boolean, :integer, :float, :enum, :enum_list, :string_list, :other
        attr_reader :kind
        # [Symbol, nil] `Option::Source` of current value, `nil` if never set
        attr_reader :source
        attr_reader :sensitive, :schema, :deprecation
        # [Symbol, nil] Most restrictive security level at which the option is available, `nil`: all levels, see `Security`
        attr_reader :security
        # [Array<Symbol>] For a secret option: options with the URLs that receive the secret (or what is obtained with it), see `Parser#check_credential_host`
        attr_reader :sent_to
        # [String, nil] For a `Hash` option: key of a `String` value
        attr_reader :shorthand
        # [Symbol, nil] Values proposed by shell completion, one of `Complete::KINDS`
        attr_reader :complete
        # [Integer] Levels of keys of the `Hash` value listed in help, from the schema, see `#help_keys`
        attr_reader :help_depth
        # [Array] List of allowed values (Symbols and specific values)
        attr_accessor :values
        # [String] Help section group name (set by Option::Registry)
        attr_accessor :group
        # [String, nil] Short option char (set by Option::Registry)
        attr_accessor :short
        # [Proc, nil] Block to call for flag options
        attr_accessor :block
        # [Object, nil] Default value of the declaration (set by `Parser#declare`)
        attr_accessor :default
        # [Array<Given>] Values given to the option by the sources, in order of arrival: the value of a `Hash` is these values merged by priority,
        # whatever this order (e.g. the preset of `-P` comes after the command line), see `#merge_by_priority`
        attr_reader :givens
        # [String, nil] File where the option is declared, `nil`: by the engine (set by `Parser#declare`)
        attr_accessor :origin

        # Value given to an option by a source, before it is merged with the other ones
        # @!attribute value      [Object]             The keys given by the source only: for a dot path, `Hash` with this key
        # @!attribute source     [Symbol]             `Option::Source`
        # @!attribute configured [Boolean]            See `#assign_value`
        # @!attribute path       [Array<String>, nil] Dot path of the key given (e.g. `--tls.ignore.0=x`), `nil`: whole value
        # @!attribute leaf       [Object]             With `path`: value of this key
        # @!attribute converted  [Boolean]            See `#assign_value`
        Given = Struct.new(:value, :source, :configured, :path, :leaf, :converted, keyword_init: true)

        # @param option [Symbol] Name of option
        # @param description [String, nil] Description for help; if nil, derived from schema
        # @param allowed [nil,Class,Array<Class>,Array<Symbol>] Allowed values
        # @param on_set [#call, nil] Called with the new value each time the value is set
        # @param shorthand [String, nil] For a `Hash` option: a `String` value is stored as `{shorthand => value}`
        # @param convert [#call, nil] For a `Hash` option: called with a new `Hash` value, returns the value to store, before merge (e.g. conversion of a deprecated form)
        # @param deprecation [Hash, Deprecation, nil] Deprecation: `{last:, message:}`, see `Deprecation`
        # @param schema [String] Declaration of schema
        # @param complete [Symbol, nil] Values proposed by shell completion, one of `Complete::KINDS`
        # @param security [Symbol, nil] Most restrictive security level at which the option is available (e.g. `:low`: executes code), see `Security`
        # @param sent_to [Symbol, Array<Symbol>, false, nil] For a secret option (by name, see `Secret::Hider#secret?`): options with the URLs that receive the secret,
        #   `nil`: option `url`, `false`: none (sent to a fixed host, or used locally).
        #   For an option with a schema: options with the URLs that receive the secrets of its value, in addition to its keys of `x-sent-to` (`nil`: none),
        #   see `Security#check_credentials_in`
        # @param help_depth [Integer] For an option with a schema: levels of keys listed in help (one line each), `0`: none, see `#help_keys`
        # `allowed`:
        # - `nil` No validation, so just a string
        # - `Class` The single allowed Class
        # - `Array<Class>` Multiple allowed classes
        # - `Array<Symbol>` List of allowed values
        def initialize(option:, description: nil, allowed: Type::STRING, on_set: nil, shorthand: nil, convert: nil, deprecation: nil, schema: nil, complete: nil, security: nil, sent_to: nil, help_depth: DEFAULT_HELP_DEPTH)
          Log.log.trace1 { "option: #{option}, allowed: #{allowed}" }
          @option = option
          @description = description
          @group = nil
          @short = nil
          @block = nil
          # by default passwords and secrets are sensitive, else specify when declaring the option
          @sensitive = Secret::Hider.instance.secret?(@option, '')
          Aspera.assert(sent_to.nil? || @sensitive || !schema.nil?) { "#{@option}: sent_to is for a secret option, or an option with a schema" }
          @sent_to =
            case sent_to
            when nil then @sensitive ? [:url] : []
            when false then []
            else Array(sent_to)
            end
          @deprecation = Deprecation.create(deprecation)
          @schema = schema
          @shorthand = shorthand
          Aspera.assert(convert.nil? || convert.respond_to?(:call)) { "#{@option}: convert must respond to call" }
          @convert = convert
          Aspera.assert_values(complete, Complete::KINDS + [nil]) { "#{@option}: complete" }
          @complete = complete
          Aspera.assert_values(security, Security::LEVELS + [nil]) { "#{@option}: security" }
          @security = security
          Aspera.assert(help_depth.is_a?(Integer) && !help_depth.negative?) { "#{@option}: help_depth must be an Integer, 0 or more" }
          @help_depth = help_depth
          @source = nil
          @value = nil
          @givens = []
          Aspera.assert(on_set.nil? || on_set.respond_to?(:call)) { "#{@option}: on_set callback must respond to call" }
          @on_set = on_set
          @types = nil
          @values = nil
          @kind = :other
          allowed = infer_allowed_from_schema(schema, allowed) if schema
          apply_allowed(allowed) unless allowed.nil?
        end

        # @return [Schema::Reader, nil] Schema of the value, `nil` if none
        def schema_reader = @schema && Schema::Registry.instance.reader(@schema)

        # @param keys [Array<String>] Path of a key in the value of the option
        # @return [Array<String>, nil] Types of the key in the schema of the option (in any variant), `nil` if not known
        def key_types(keys) = schema_reader&.key_types(keys)

        # What two declarations of the option on one parser must share (e.g. by the engine and by a plugin, or by two plugins of a run).
        # Not the description (each plugin can give its own), the callbacks, the completion and the deprecation.
        # @return [Hash] Types and values allowed, default, schema, shorthand, security level, options with the URLs that receive the secret
        def definition = {types: @types, values: @values, default: @default, schema: @schema, shorthand: @shorthand, security: @security, sent_to: @sent_to}

        # @return [String] description of the option: explicit one, or title of the schema, or first sentence of its description
        def description
          return @description unless @description.nil?
          return if @schema.nil?
          Schema::Reader.summary(Schema::Registry.instance.reader(@schema).current)
        end

        # Keys of the `Hash` value listed in help, one line each: `properties` of the schema, down to `help_depth` levels.
        # Keys of variants (`oneOf`) are not listed: they depend on the variant, e.g. on the agent for option `transfer`.
        # @return [Array<Array(String, Hash)>] dot path of each key, and its schema
        def help_keys
          return [] if @schema.nil?
          schema_keys(Schema::Registry.instance.reader(@schema), '', @help_depth)
        end

        # @return [String, nil] allowed values, or expected types when not plain `String`, e.g. `Hash|String`
        def allowed_info
          return @values.join('|') if @values&.any?
          types = @types&.reject { |t| t.eql?(NilClass) }
          return if types.nil? || types.empty? || types.eql?(Type::STRING)
          types.map(&:name).join('|')
        end

        # @return [Boolean] `true` if option takes no value
        def flag? = @kind.eql?(:flag)

        # @param value [Object] value given to option
        # @return [Boolean] `true` if value asks for the schema of option
        def schema_request?(value) = value.eql?(SchemaRequest::KEYWORD) && @types&.include?(Hash)

        # @return [Given, nil] Last value given to the option by a source, for an `on_set` callback that sets other options from it
        def last_given = @givens.last

        # Reset stored value to nil
        # @return [nil]
        def clear
          @givens.clear
          store(nil, nil)
        end

        # Get current option value
        # @param log [Boolean] whether to log the value retrieval
        # @return [Object] current value
        def value(log: true)
          Log.log.trace1 { "#{@option} -> (#{@value.class})#{Secret::Hider.instance.hidden_copy(@value)}" } if log
          @value
        end

        # Assign value to option.
        # Value can be a `String`, then evaluated with `ExtendedValue`, or directly a value.
        # `Hash` values are merged by priority of their source, `Array` values are added.
        # @param value [String, Object] Value to assign to option
        # @param source [Symbol] `Option::Source` of value
        # @param warn_deprecation [Boolean] Emit deprecation warning (false for internal transfers)
        # @param final [Boolean] The value is final: values from a lower source (preset, environment) are ignored, not merged nor checked
        # @param configured [Boolean] Value of a preset read from the configuration (by its name): set by the operator, not restricted by the security level
        #   (a client cannot change the configuration at levels `medium` and `high`), see `Parser#add_option_preset`
        # @param path [Array<String>, nil] Dot path of the key to set in the current value (e.g. `--ui.interactive=no`): `value` is the one of this key, already evaluated.
        #   Only this key is checked against the security level: the other keys are from their own source (e.g. the environment)
        # @param converted [Boolean] Value given by another option, that this one replaces, see `Parser#key_setter`
        # @return [nil]
        # @raise [SchemaRequest] if value is `help` and schema is known
        def assign_value(value, source:, warn_deprecation: true, final: false, configured: false, path: nil, converted: false)
          # Value from a source with lower priority than current value: only fills containers
          lower = !@source.nil? && Option::Source.priority(source) < Option::Source.priority(@source)
          # Final value (set by the program for the whole run): a lower source is ignored, even for a container
          if lower && @final
            Log.log.debug { "#{source}: #{@option}: ignored, final value set from #{@source}" }
            return
          end
          if lower && ![Hash, Array].include?(@types&.first)
            Log.log.debug { "#{source}: #{@option}: ignored, already set from #{@source}" }
            return
          end
          Aspera.assert(!@deprecation, type: :warn) { "Option #{@option} is #{@deprecation}" } if warn_deprecation
          # Values set by the program, the environment or the configuration are not restricted: those from command line, a preset given by the client, interactive input are
          restricted = restricted_source?(source) && !configured
          Security.instance.check_level(@security, "option #{@option}") if restricted
          if path.nil? && schema_request?(value)
            return if lower
            raise SchemaRequest.new(:option, @option, @schema) unless @schema.nil?
            # Schema depends on command: kept as-is, raised by Parser#get_option(schema:)
            store(value, source)
            return
          end
          given = Given.new(source: source, configured: configured, path: path, converted: converted)
          if path.nil?
            given.value = coerce(ExtendedValue.instance.evaluate(value, context: "option: #{@option}", allowed: @types))
          else
            given.leaf = value
            given.value = DotContainer.dotted_to_container(path, value)
          end
          check_sub_options_security(given.value) if restricted
          declare_provenance(given.value, source, configured)
          if path.nil?
            given.value = {@shorthand => shorthand_value(given.value)} if @shorthand && given.value.is_a?(String)
            declare_secrets(given.value)
            Log.log.trace1 { "#{source}: #{@option} <- (#{given.value.class})#{Secret::Hider.instance.hidden_copy(given.value)}" }
            Aspera.assert_type(given.value, *@types, type: BadArgument) { "Option #{@option}" } if @types
            given.value = @convert.call(given.value) if @convert && given.value.is_a?(Hash)
          end
          # Current value has priority: a lower source does not fill a value explicitly emptied, or that is not a container
          return if lower && !(@value.is_a?(given.value.class) && !@value.empty?)
          @givens.push(given)
          new_value =
            if !lower then apply_given(given, @value)
            elsif given.value.is_a?(Hash) then merge_by_priority
            else given.value + @value
            end
          # A value set by the program is not checked, e.g. `--out.img` sets option `image` with a value checked as part of option `out`
          validate_schema(new_value, partial: true) unless source.eql?(:code)
          store(new_value, lower ? @source : source)
          @final = true if final
          nil
        end

        # Validate the value of the option once all sources are applied: `required` of the schema is enforced.
        # @param value [Object] Value of the option
        # @raise [BadArgument] if value does not match schema
        def validate_complete(value)
          validate_schema(value, partial: false)
        end

        # Check that the option, and the sub-options present in a `Hash` value (`x-security` and `x-security-max` in schema), are available at current security level.
        # Used for a value that is not assigned yet, e.g. to store in a preset.
        # @param value [Object] Value of the option
        # @raise [BadArgument] If refused at current level
        def check_security(value)
          Security.instance.check_level(@security, "option #{@option}")
          check_sub_options_security(value)
        end

        private

        # Value of a `Hash` option: the values given by the sources, from the lowest priority to the highest.
        # From the same source: in order of arrival.
        # @return [Hash]
        def merge_by_priority
          @givens.each_with_index.sort_by { |given, index| [Option::Source.priority(given.source), index] }.map(&:first).reduce({}) { |current, given| apply_given(given, current) }
        end

        # @param given   [Given]  Value given by a source
        # @param current [Object] Value given by the sources with a lower priority, not modified (`on_set` callback already received it)
        # @return [Object] Value, with the one given
        def apply_given(given, current)
          return apply_path(given, current) unless given.path.nil?
          return given.value unless [Hash, Array].any? { |type| given.value.is_a?(type) && current.is_a?(type) }
          return current.deep_merge(given.value) if current.is_a?(Hash)
          # An `Array` default value is replaced, not appended to
          [given.source, @source].include?(:default) ? given.value : current + given.value
        end

        # Set one key in a copy of the current value.
        # Keys given one by one (e.g. `--opt.a=1 --opt.b=2`) are converted together: the conversion starts again from the value before the previous one.
        # @param given   [Given]  Value given by a source, with a path
        # @param current [Object] Value given by the sources with a lower priority
        # @return [Object] Complete value (e.g. `--opt.0=a --opt.1=b`)
        def apply_path(given, current)
          current = @before_convert if !@before_convert.nil? && current.equal?(@after_convert)
          # Keys of `Hash` only: also replaces a value of the path that is not a container
          by_keys = current.is_a?(Hash) && !given.leaf.is_a?(Hash) && given.path.none? { |key| Integer(key, exception: false) }
          result = coerce(by_keys ? current.deep_merge(given.value) : DotContainer.dotted_to_container(given.path, given.leaf, copy_containers(current)))
          declare_secrets(result)
          Log.log.trace1 { "#{given.source}: #{@option} <- (#{result.class})#{Secret::Hider.instance.hidden_copy(result)}" }
          Aspera.assert_type(result, *@types, type: BadArgument) { "Option #{@option}" } if @types
          return result unless @convert && result.is_a?(Hash)
          @before_convert = result
          @after_convert = @convert.call(result)
        end

        # Copy nested `Hash` and `Array` containers, keep other values as-is (e.g. a `Proc` cannot be marshalled)
        # @param value [Object] value to copy
        # @return [Object] copy
        def copy_containers(value)
          case value
          when Hash then value.transform_values { |v| copy_containers(v) }
          when Array then value.map { |v| copy_containers(v) }
          else value
          end
        end

        # Declare the values of the operator, so that a secret can be sent to its URLs, and only to them, see `Security#check_egress`
        # @param value      [Object]  Value given by the source, evaluated
        # @param source     [Symbol]  `Option::Source`
        # @param configured [Boolean] Value of a preset read from the configuration
        # @return [nil]
        def declare_provenance(value, source, configured)
          if source.eql?(:env) || configured
            # Set by the one who starts the process, or in a preset (declared again: evaluated, e.g. the key in `@file:<path>`)
            Security.instance.add_configured(value, key: @option)
          elsif source.eql?(:default) && value.is_a?(String) && value.match?(%r{\Ahttps?://[^/]})
            # URL of a service, known by the plugin
            Security.instance.service_url(value)
          end
          nil
        end

        # Values set by the program, or by the environment of the process (under control of the one who starts it), are not restricted:
        # those from command line, presets and interactive input are, unless the preset is read from the configuration (`configured:` of #assign_value).
        # @param source [Symbol] `Option::Source`
        # @return [Boolean] `true` if a value from this source is checked against security level
        def restricted_source?(source)
          !%i[default code env].include?(source)
        end

        # @param value [String] Plain value given to a `Hash` option with a shorthand
        # @return [Object] Value with the type of the shorthand property in the schema: an `Integer` for `integer` (e.g. `--lock=12345`), else as is
        def shorthand_value(value)
          return value if @schema.nil?
          return value unless Schema::Registry.instance.reader(@schema).dig('properties', @shorthand).current['type'].eql?('integer')
          # Not an integer: the schema validation reports the error
          Integer(value, 10, exception: false) || value
        end

        # A key not declared in the schema has the `x-security` of `additionalProperties` (a schema) at the top level of the option, e.g. a setter of `Net::HTTP` in `http`.
        # A plain value is the one of the shorthand key (e.g. `--temp=/tmp` is `temp.folder`): it has the level of this key.
        # @param value [Object] Value of the option
        # A key with `x-security-max` has a maximum value at other levels than `low`.
        # @raise [BadArgument] If a sub-option with `x-security` in the schema is present and refused at current level, or is above its maximum
        def check_sub_options_security(value)
          value = {@shorthand => value} if @shorthand && value.is_a?(String)
          return unless @schema && value.is_a?(Hash)
          reader = Schema::Registry.instance.reader(@schema)
          declared = Set.new
          reader.each_property do |property, _name, full_name, _required|
            declared.add(full_name.split('.').first)
            level, maximum = %w[x-security x-security-max].map { |keyword| property[keyword] }
            next if level.nil? && maximum.nil?
            # Value of the sub-option, if given (a `nil` value clears it)
            given = full_name.split('.').reduce(value) { |node, key| node.is_a?(Hash) ? node.find { |k, _| k.to_s.eql?(key) }&.last : nil }
            next if given.nil?
            what = "option #{@option}.#{full_name}"
            Security.instance.check_level(level.to_sym, what) unless level.nil?
            Security.instance.check_maximum(maximum, what) { number(given, what) } unless maximum.nil?
          end
          additional = reader.current['additionalProperties']
          return unless additional.is_a?(Hash) && additional.key?('x-security')
          value.each do |key, given|
            next if given.nil? || declared.include?(key.to_s)
            Security.instance.check_level(additional['x-security'].to_sym, "option #{@option}.#{key}")
          end
        end

        # @param value [Object] Value of a sub-option: a number, or a text (number, or duration, e.g. `1m 30s`)
        # @param what  [String] For the error message
        # @return [Numeric] The number, in seconds for a duration
        # @raise [BadArgument] if it is not a number
        def number(value, what)
          return value if value.is_a?(Numeric)
          Units::Duration.new(value.to_s).to_unit('ms') / 1000.0
        rescue ParameterError => e
          raise BadArgument, "#{what}: #{e.message}"
        end

        # @param reader [Schema::Reader] schema of an object
        # @param prefix [String]         dot path of the object, with final dot, empty for the value of the option
        # @param depth  [Integer]        levels of keys to list
        # @return [Array<Array(String, Hash)>] dot path of each key, and its schema, followed by its own keys
        def schema_keys(reader, prefix, depth)
          return [] if depth.zero? || !reader.current['properties'].is_a?(Hash)
          reader.current['properties'].each_key.flat_map do |name|
            property = reader.dig('properties', name)
            [["#{prefix}#{name}", property.current], *schema_keys(property, "#{prefix}#{name}.", depth - 1)]
          end
        end

        # Validate a structured value against the schema of the option.
        # `null` values (removal of an entry) are ignored.
        # @param value   [Object]  value to validate
        # @param partial [Boolean] `true`: value may be completed by other sources, so `required` is not enforced
        # @raise [BadArgument] if value does not match schema
        def validate_schema(value, partial:)
          return unless @schema && (value.is_a?(Hash) || value.is_a?(Array))
          errors = Schema::Validator.instance.errors(value, @schema, partial: partial, ignore_null: true)
          raise BadArgument, "Option #{@option}: #{errors.join('; ')} (use --#{@option.to_s.tr('_', '-')}=#{SchemaRequest::KEYWORD} for schema)" unless errors.empty?
        end

        # Derive the `allowed:` value from the schema when not explicitly provided.
        # Returns `allowed` unchanged when the schema provides no usable type information.
        # @param schema  [String] schema identifier
        # @param allowed [Object] caller-supplied allowed value (may be nil or Type::STRING)
        # @return [Object] resolved allowed (Hash, Array, or the original value)
        def infer_allowed_from_schema(schema, allowed)
          return allowed unless allowed.nil? || allowed.eql?(Type::STRING)

          schema_reader = Schema::Registry.instance.reader(schema) rescue nil
          schema_node   = schema_reader&.current
          return allowed unless schema_node

          case schema_node['type']
          when 'object' then return Hash
          when 'array'  then return Array
          end
          # No top-level type: inspect oneOf/anyOf branches; if all resolve to 'object', infer Hash
          composite_key = (%w[oneOf anyOf] & schema_node.keys).first
          return allowed unless composite_key

          branch_types = schema_node[composite_key].map do |branch|
            resolved = branch['$ref'] ? schema_reader.resolve_ref(branch['$ref']).current : branch
            resolved['type']
          end
          if branch_types.all?('object')
            Hash
          else
            Aspera.assert(
              !allowed.nil? && !allowed.eql?(Type::STRING),
              "option :#{@option}: schema '#{schema}' has mixed-type oneOf branches #{branch_types.uniq}: specify allowed: explicitly"
            )
            allowed
          end
        end

        # Initialize @types, @values and @kind from the resolved `allowed` specifier.
        # @param allowed [Class, Array<Class>, Array<Symbol>] resolved allowed value (never nil)
        def apply_allowed(allowed)
          allowed = [allowed] if allowed.is_a?(Class)
          Aspera.assert_type(allowed, Array)
          if allowed.eql?(Type::NONE)
            @kind = :flag
            @types = Type::NONE
          elsif allowed.take(Type::SYMBOL_ARRAY.length) == Type::SYMBOL_ARRAY
            # Array of defined symbol values
            @kind = :enum_list
            @types = Type::SYMBOL_ARRAY
            @values = allowed[Type::SYMBOL_ARRAY.length..]
          elsif allowed.all?(Symbol)
            @kind = :enum
            @types = Type::ENUM
            @values = allowed
          elsif allowed.all?(Class)
            @types = allowed
            @kind =
              if allowed.sort_by(&:name).eql?(Type::BOOLEAN) then :boolean
              elsif allowed.eql?(Type::INTEGER) then :integer
              elsif allowed.eql?(Type::FLOAT) then :float
              elsif allowed.eql?(Type::STRING_ARRAY) then :string_list
              else :other
              end
            @values = BoolValue::ALL if @kind.eql?(:boolean)
          else
            Aspera.error_unexpected_value(allowed)
          end
          # Containers start empty, unless nil is allowed
          default = {Array => [], Hash => {}}[@types.first]
          store(default, :default) if !default.nil? && !@types.include?(NilClass) && @value.nil?
        end

        # Convert value from command line, env or preset (String) to the type of option
        # @param value [Object] evaluated value
        # @return [Object] converted value
        def coerce(value)
          case @kind
          when :enum
            # Boolean from dot-path value, e.g. `no` for `%i[no header read]`
            value = (value ? BoolValue::YES_SYM : BoolValue::NO_SYM).to_s if BoolValue::TYPES.include?(value.class)
            value.is_a?(String) ? Parser.get_from_list(value, @option, @values) : value
          when :boolean
            BoolValue.true?(value.is_a?(String) ? Parser.get_from_list(value, @option, BoolValue::ALL) : value)
          when :integer
            # Decimal, also with leading zeros (e.g. `08`)
            if value.is_a?(String)
              Integer(value, 10, exception: false).tap { |i| raise BadArgument, "Option #{@option}: invalid integer: #{value}" if i.nil? }
            else
              value.nil? ? value : Integer(value)
            end
          when :float
            if value.is_a?(String)
              Float(value, exception: false).tap { |f| raise BadArgument, "Option #{@option}: invalid number: #{value}" if f.nil? }
            else
              value.nil? ? value : Float(value)
            end
          when :string_list
            value = [value] if value.is_a?(String)
            # Not an `Array`: refused by the type check of `assign_value`
            Aspera.assert_array_all(value, String, type: BadArgument) { "Option #{@option}" } if value.is_a?(Array)
            value
          when :enum_list
            value = [value] if value.is_a?(String)
            Aspera.assert_array_all(value, String, type: BadArgument)
            value.map { |v| Parser.get_from_list(v, @option, @values) }
          else
            # nil on a Hash/Array option resets to empty container
            value.nil? && [Hash, Array].include?(@types&.first) ? @types.first.new : value
          end
        end

        # Secret values are hidden wherever they appear: logs, results
        # @param value [Object] value of option
        def declare_secrets(value)
          if @sensitive
            Secret::Hider.instance.add_secret_values(value)
          else
            Secret::Hider.instance.add_secrets_in(value)
          end
        end

        # @param new_value [Object] value to store
        # @param source [Symbol, nil] `Option::Source` of value
        def store(new_value, source)
          declare_secrets(new_value)
          @value = new_value
          @source = source
          @on_set&.call(new_value)
        end
      end
    end
  end
end
