# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'info'
require_relative '../bundle_registry'

module Aspera
  module Cli
    # Declares an option referenced by name from command declarations.
    # Mirrors the existing `options.declare` call but associates the option with
    # the command(s) that use it.
    #
    # @!attribute name        [Symbol]               Option name (same symbol used in options.declare)
    # @!attribute description [String, nil]          User-facing description; nil derives it from schema:
    # @!attribute allowed     [Array, nil]           Allowed values (forwarded to options.declare)
    # @!attribute default     [Object, nil]          Default value
    # @!attribute short       [String, nil]          Single-character short form (e.g. 'x')
    # @!attribute on_set     [Symbol, Proc, #call, nil] Called with the new value each time the value is set
    #   (for a flag: called without argument when the flag is found)
    #   - Symbol: method of the plugin instance
    #   - Proc:   executed with instance_exec on the plugin instance
    #   - other:  object responding to `call`, e.g. `Log.instance.method(:level=)`
    #   - nil:    no callback, the value is read with `get_option`
    # @!attribute shorthand   [String, nil]          For a `Hash` option: a `String` value is stored as `{shorthand => value}`
    # @!attribute deprecation [Hash, nil]            Forwarded to options.declare as deprecation: `{last:, message:}`, and optionally `key:`, `convert:`;
    #   for an option declared in a bundle with a `version`, `last` is a version of the bundle (see `Deprecation`)
    # @!attribute schema      [String, nil]          JSON schema name; also derives description when nil
    # @!attribute complete    [Symbol, nil]          Values proposed by shell completion, one of `Complete::KINDS` (e.g. `:file`)
    # @!attribute security    [Symbol, nil]          Most restrictive security level at which the option is available (`:low`: executes code), see `Security`
    # @!attribute sent_to     [Symbol, Array<Symbol>, false, nil] For a secret option, or an option with a schema: options with the URLs that receive the secret(s), see `Option::Value`
    # @!attribute help_depth  [Integer, nil]         For an option with a schema: levels of keys listed in help, `nil`: default, see `Option::Value#help_keys`
    # @!attribute origin      [String, nil]          File where the option is declared (e.g. in the folder of a bundle)
    Option = Struct.new(
      :name,
      :description,
      :allowed,
      :default,
      :short,
      :on_set,
      :shorthand,
      :deprecation,
      :schema,
      :complete,
      :security,
      :sent_to,
      :help_depth,
      :origin,
      keyword_init: true
    ) do
      class << self
        # @param origin [String, nil] File where an option is declared
        # @return [String] Who declares it: the plugin of the file (bundle or single file), else the engine
        def owner_of(origin)
          plugin = origin.nil? ? nil : BundleRegistry.instance.plugin_of_file(origin)
          plugin.nil? ? Info::CMD_NAME : plugin.name.to_s
        end

        # @param name     [Symbol]                Option
        # @param declared [Array(Hash, String)]   Definition of the option already declared (see `Option::Value#definition`), and who declared it
        # @param other    [Array(Hash, String)]   Definition of the new declaration, and who declares it
        # @return [String, nil] Why both declarations cannot be on one parser, `nil`: same definition
        def conflict(name, declared, other)
          different = declared.first.keys.reject { |key| declared.first[key].eql?(other.first[key]) }
          return if different.empty?
          "option #{Parser.option_name_to_line(name)} declared by #{declared.last} and by #{other.last} with different definitions: " +
            different.map { |key| "#{key} #{definition_text(declared.first[key])} / #{definition_text(other.first[key])}" }.join(', ')
        end

        private

        # @return [String] Value of a field of a definition, e.g. `Integer|String`
        def definition_text(value)
          text = Array(value).map { |item| item.is_a?(Module) ? item.name : item.to_s }.join('|')
          text.empty? ? 'none' : text
        end
      end

      # @return [String] Who declares the option, see `Option.owner_of`
      def owner = Option.owner_of(origin)

      # @return [Hash] Definition of the option, see `Option::Value#definition`
      def definition
        Option::Value.new(option: name, allowed: allowed, shorthand: shorthand, schema: schema, security: security, sent_to: sent_to)
          .tap { |value| value.default = default }.definition
      end

      # Declare this option on a parser, resolving the `on_set` callback.
      # An option already declared (e.g. by the engine or by another plugin of the run) is not declared again: same definition, else error.
      # @param parser [Parser] Parser to declare the option on
      # @param target [Object, nil] Object for Symbol and Proc `on_set` callbacks (plugin instance); nil: such callbacks are not bound
      # @return [void]
      # @raise [Cli::Error] The option is declared with another definition
      def declare_on(parser, target: nil)
        if parser.option_declared?(name)
          declared = parser.declared_options[name]
          reason = Option.conflict(name, [declared.definition, Option.owner_of(declared.origin)], [definition, owner])
          raise Cli::Error, reason unless reason.nil?
          return
        end
        parser.declare(
          name,
          description: description,
          short:       short,
          allowed:     allowed,
          default:     default,
          on_set:      resolved_on_set(target),
          shorthand:   shorthand,
          deprecation: resolved_deprecation(target),
          schema:      schema,
          complete:    complete,
          security:    security,
          sent_to:     sent_to,
          help_depth:  help_depth || Option::Value::DEFAULT_HELP_DEPTH,
          origin:      origin
        )
      end

      private

      # @param target [Object, nil] Object for Symbol and Proc `on_set` callbacks
      # @return [#call, nil] `on_set` callback for `Parser#declare`
      def resolved_on_set(target)
        case on_set
        when Symbol then target&.method(on_set)
        when Proc
          return if target.nil?
          proc_on_set = on_set
          ->(*value) { target.instance_exec(*value, &proc_on_set) }
        else on_set
        end
      end

      # @param target [Object, nil] Object for a Symbol `convert`; nil: the value is not given to `key`
      # @return [Hash, nil] Deprecation for `Parser#declare`: of the bundle that declares the option if it has a `version`
      #   (released apart from the gem), else of the gem
      def resolved_deprecation(target)
        return if deprecation.nil?
        result = deprecation.to_h
        bundle = origin.nil? ? nil : BundleRegistry.instance.plugin_of_file(origin)
        result = result.merge(plugin: bundle.name.to_s, version: bundle.version) unless bundle&.version.nil?
        return result unless result[:convert].is_a?(Symbol)
        target.nil? ? result.except(:key, :convert) : result.merge(convert: target.method(result[:convert]))
      end
    end
  end
end
