# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require_relative '../assert'
require_relative '../schema/registry'
require_relative '../exec_spec'
require 'yaml'
module Aspera
  module Transfer
    # Helper class to build command line from a parameter list (key-value hash)
    # Constructor takes hash: `{ 'param1':'value1', ...}`
    # `process_param` is called repeatedly with all known parameters
    # `add_to_exec_spec` is called to get resulting param list and env var (also checks that all params were used)
    class CommandLineBuilder
      # Supported keys in JSON schema
      PROPERTY_KEYS = [
        'description',    # [String]       Description
        'type',           # [String,Array] Accepted type(s) for non-enum
        'default',        # [String]       Default value if not specified
        'enum',           # [Array]        Set with list of values for enum types accepted in transfer spec
        'items',          # [Array]
        'properties',     # [Array]
        'additionalProperties', # [Boolean] `true`: other keys are accepted
        'required',       # [Array]
        '$comment',       # [String]
        'x-cli-envvar',   # [String]       Name of env var
        'x-cli-option',   # [String]       Command line option (starts with "-")
        'x-cli-false',    # [String].      Option to use when switch value is false
        'x-cli-short',    # [String]       Command line option (starts with "-")
        'x-cli-switch',   # [Boolean]      `true` if option has no arg, else by default option has a value
        'x-cli-special',  # [Boolean]      `true` if special handling (deferred)
        'x-cli-convert',  # [String,Hash]  Method name for Convert object or Conversion for enum ts to arg
        'x-cli-complete', # [String]       Values proposed by shell completion: `file`, `folder` (see `Cli::Complete::KINDS`)
        'x-security',     # [String]       Most restrictive security level that allows the key (see `Cli::Security`); enforced when the option is set; a peer does not set the key (see `Spec.restrict_to_peer`)
        'x-local-effect', # [Array]        Directions of the command (`send`, `receive`) in which the parameter acts on the local host: a peer does not set it then (see `Spec.restrict_to_peer`)
        'x-local-path',   # [String]       (async) Local file or folder: `read`, `write`, or `sync` (the synchronized folder), see `Sync::Operations.local_parameters`
        'x-local-path-unless', # [Hash]    (async) Key of the same object => its values for which the value is not a local path, see `Sync::Operations.local_parameters`
        'x-agents',       # [Array]        Supported agents (for doc only), if not specified: all
        'x-agent-read',   # [Hash]         Agent => `name` and `values` read by that agent, if not as the schema (see `Spec.for_agent`)
        'x-ts-name',      # [Boolean,String] (async) true if same name in transfer spec, else real name in transfer spec, else ignored
        'x-ts-convert',   # [String]       (async) Name of methods to convert value from transfer spec to `conf` API.
        'x-unit',         # [String]       (async) Time unit of the integer value in `conf` (e.g. `ms`), command line option is a DURATION
        'x-deprecation',  # [String]       Deprecation message for doc
        'x-replaced-by'   # [String]       Parameter that replaces this deprecated one (see `Spec.replace_deprecated`)
      ].freeze

      private_constant :PROPERTY_KEYS

      class << self
        # Called by provider of definition before constructor of this class so that schema has all mandatory fields
        # @param name_sym [Symbol]  name of the schema to read
        # @param ascp     [Boolean] `true` if `ascp` mode
        # @return [Aspera::Schema::Reader] validated schema reader
        def read_schema(name_sym, ascp: false)
          validate_schema(Schema::Registry.instance.reader(name_sym), ascp: ascp)
        end

        # @param agent      [Symbol] Transfer agent name
        # @param properties [Hash]   Transfer spec parameter information
        # @return [Boolean] `true` if given agent supports that field
        def supported_by_agent(agent, properties)
          !properties.key?('x-agents') || properties['x-agents'].include?(agent.to_s)
        end

        # Documentation of the command line option of a property: `annotate` of `Schema::Documentation`
        # @param node      [Hash]               Schema of the property
        # @param formatter [FormatterInterface] Formatter of the documentation
        # @return [Array<String>] Lines added to the description, empty if no option
        def doc_lines(node, formatter)
          envvar_prefix = ''
          cli_option =
            if node.key?('x-cli-envvar')
              envvar_prefix = 'env:'
              node['x-cli-envvar']
            elsif node['x-cli-switch']
              false_part = node.key?('x-cli-false') ? " / #{node['x-cli-false']}" : ''
              "#{node['x-cli-option']}#{false_part}"
            elsif node['x-cli-option']
              arg_type = node.key?('enum') ? '{enum}' : "{#{[node['type']].flatten.join('|')}}"
              conversion_tag = node.key?('x-cli-convert') ? 'conversion' : nil
              sep = node['x-cli-option'].start_with?('--') ? '=' : ' '
              "#{node['x-cli-option']}#{sep}#{"(#{conversion_tag})" if conversion_tag}#{arg_type}"
            end
          return [] unless cli_option
          short = node.key?('x-cli-short') ? "(#{node['x-cli-short']})" : nil
          ["(#{'special:' if node['x-cli-special']}#{envvar_prefix}#{formatter.markdown_text("`#{cli_option}`")})#{short}"]
        end

        private

        # `ascp`: mandatory type
        DIRECT_PROPERTIES = %w[x-cli-option x-cli-envvar x-cli-special].freeze

        # Fill default values for some fields in the schema
        # @param schema [Schema::Reader] The JSON schema
        # @param ascp [Boolean] `true` if `ascp`
        # @return [Schema::Reader] The JSON schema
        def validate_schema(schema, ascp: false)
          Aspera.assert_type(schema, Schema::Reader) { 'schema' }
          Aspera.assert(schema.current.key?('properties')) { "Schema must have 'properties': #{schema}" }
          schema.each_property do |property_schema, name, _full_name|
            node = property_schema.current
            unsupported_keys = node.keys - PROPERTY_KEYS
            Aspera.assert(unsupported_keys.empty?) { "Unsupported definition keys: #{unsupported_keys}" }
            Aspera.assert(node.key?('type') || node.key?('enum')) { "Missing type for #{name} in #{schema.current.dig('description').current}" }
            Aspera.assert(node['type'].eql?('boolean')) { "switch must be bool: #{name}" } if node['x-cli-switch'] && !node['x-cli-special']
            Aspera.assert(node['x-cli-switch']) { "boolean direct option must have x-cli-switch: #{name}" } if node['type'].eql?('boolean') && node.key?('x-cli-option') && supported_by_agent(:direct, node) && !node['x-cli-special']
            node['x-cli-option'] = "--#{name.to_s.tr('_', '-')}" if node['x-cli-option'].eql?(true) || (node['x-cli-switch'].eql?(true) && !node.key?('x-cli-option'))
            Aspera.assert(supported_by_agent(:direct, node)) { "#{name}: x-cli-option requires agent direct (or nil)" } if node['x-cli-option']
            Aspera.assert(DIRECT_PROPERTIES.any? { |i| node.key?(i) }, name, type: :warn) if ascp && supported_by_agent(:direct, node)
            node.freeze
          end
          schema
        end
      end

      # @param object [Hash] object with parameters
      # @param schema [Schema::Reader] JSON schema
      # @param convert [Object] function to convert value
      def initialize(object, schema, convert)
        @object = object # keep reference so that it can be modified by caller before calling `process_params`
        @schema = schema
        # Names of the mandatory parameters: a copy, the schema is shared
        @required = Array(schema['required']).dup
        @convert = convert
        @result = ExecSpec.new
        @processed_parameters = []
      end

      # Change required-ness of a parameter, for this command line
      def required(name, required)
        if required
          @required.push(name) unless @required.include?(name)
        else
          @required.delete(name)
        end
      end

      # Add processed parameters to env and args, warns about unused parameters
      # @param exec_spec [ExecSpec]
      def add_to_exec_spec(exec_spec)
        Log.dump(:exec_spec, @result)
        # warn about non translated arguments
        @object.each_pair do |name, value|
          Log.log.warn { "Unknown transfer spec parameter: #{name} = \"#{value}\"" } unless @processed_parameters.include?(name)
        end
        # set result
        exec_spec.env.merge!(@result.env)
        exec_spec.args.concat(@result.args)
        return
      end

      # Add options directly to command line
      def add_command_line_options(*options)
        options = options.first if options.first.is_a?(Array) && options.length.eql?(1)
        Aspera.assert_type(options, Array)
        options.each { |o| @result.args.push(o.to_s) }
      end

      def process_params
        @schema['properties'].each_key do |k|
          process_param(k)
        end
      end

      def read_param(name)
        return process_param(name, read: true)
      end

      private

      # Process a parameter from transfer specification and generate command line param or env var
      # @param name [String] of parameter
      # @param read [TrueClass,FalseClass] read and return value of parameter instead of normal processing (for special)
      def process_param(name, read: false)
        properties = @schema['properties'][name]
        # should not happen
        if properties.nil?
          Log.log.warn { "Unknown parameter #{name}" }
          return
        end
        # check mandatory parameter (nil is valid value), TODO: change exception ?
        Aspera.assert(!(@required.include?(name) && !properties['x-cli-special'] && !@object.key?(name)), type: Transfer::Error) { "Missing mandatory parameter: #{name}" }
        parameter_value = @object[name]
        # no default setting
        # parameter_value=properties['default'] if parameter_value.nil? and properties.has_key?('default')
        # Check parameter type
        expected_classes =
          [properties['type']].flatten.map do |type|
            case type
            when 'string' then [String]
            when 'array' then [Array]
            when 'object' then [Hash]
            when 'integer' then [Integer]
            when 'boolean' then [TrueClass, FalseClass]
            else Aspera.error_unexpected_value(properties['type']) { "Property #{name}" }
            end
          end.flatten
        # check that value is of expected type
        raise Transfer::Error, "#{name} is #{parameter_value.class} (#{parameter_value}), shall be #{properties['type']}, " \
          unless parameter_value.nil? || expected_classes.include?(parameter_value.class)
        # special processing will be requested with type get_value
        @processed_parameters.push(name) if !properties['x-cli-special'] || read

        # process only non-nil values
        return if parameter_value.nil?

        # check that value is of an accepted type (string, integer, boolean)
        Aspera.assert(!(properties.key?('enum') && !properties['enum'].include?(parameter_value)), type: ParameterError) { "Enum value #{parameter_value} is not allowed for #{name}" }

        # convert some values if value on command line needs processing from value in structure
        if (convert = properties['x-cli-convert'])
          converted_value =
            case convert
            when Hash then convert[parameter_value]
            when String then @convert.send(convert, parameter_value)
            else Aspera.error_unexpected_value(convert) { "Conversion type for #{name} is Hash or String only." }
            end
          Aspera.assert(!converted_value.nil?, type: ParameterError) { "No conversion for: #{name}=#{parameter_value}" }
          parameter_value = converted_value
        end

        return unless self.class.supported_by_agent(:direct, properties)

        if read
          # just get value (deferred)
          return parameter_value
        elsif properties['x-cli-special']
          # process later
          return
        elsif properties.key?('x-cli-envvar')
          # set in env var
          @result.env[properties['x-cli-envvar']] = parameter_value
        elsif properties['x-cli-switch']
          case parameter_value
          when true
            add_command_line_options(properties['x-cli-option'])
          when false
            add_command_line_options(properties['x-cli-false']) if properties.key?('x-cli-false')
          else Aspera.error_unexpected_value(parameter_value) { name }
          end
        else
          # transform into command line option with value
          # parameter_value=parameter_value.to_s if parameter_value.is_a?(Integer)
          parameter_value = Array(parameter_value)
          # if transfer_spec value is an array, applies option many times
          parameter_value.each { |v| add_command_line_options(properties['x-cli-option'], v) }
        end
      end
    end
  end
end
