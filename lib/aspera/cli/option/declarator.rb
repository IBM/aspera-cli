# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../option'

module Aspera
  module Cli
    class Option
      # Mixin providing declarative CLI option definitions (`option :name, ...`)
      # and batch declaration onto a Parser instance (`declare_options(parser)`).
      module Declarator
        # Registry of Option objects defined on this class/module.
        # @return [Hash{Symbol => Option}]
        def option_specs
          @option_specs ||= {}
        end

        # Declare an option in this class's registry.
        #
        # @param name        [Symbol]                  Option name
        # @param description [String, nil]             User-facing description; if nil, derived from schema: title/description
        # @param short       [String, nil]             Single-character short form (without leading '-')
        # @param allowed     [Object, nil]             Allowed values (see Option::Value)
        # @param default     [Object, nil]             Default value
        # @param on_set     [Symbol, Proc, #call, nil] `on_set` callback (see Option)
        # @param shorthand   [String, nil]             For a `Hash` option: a `String` value is stored as `{shorthand => value}`
        # @param deprecation [Hash, nil]               Deprecation `{last:, message:}` forwarded to options.declare (see `Deprecation`):
        #                                              in a bundle with a `version`, `last` is a version of the bundle, else of the gem.
        #                                              For an option replaced by a key of a `Hash` option: also `key:`, e.g. `'out.level'`
        # @param schema      [String, nil]             Schema reference (e.g. "opts:components.schemas.Foo");
        #                                              when description: is nil, the schema title or first description line is used
        # @param complete    [Symbol, nil]             Values proposed by shell completion, one of `Complete::KINDS`
        # @param security    [Symbol, nil]             Most restrictive security level at which the option is available (see `Security`)
        # @param sent_to     [Symbol, Array<Symbol>, false, nil] For a secret option: options with the URLs that receive the secret (default: `url`); for an option with a schema: options that receive the secrets of its value; see `Option::Value`
        # @param help_depth  [Integer, nil]            For an option with a schema: levels of keys listed in help, one line each, `0`: none, `nil`: default, see `Option::Value#help_keys`
        # @param before      [Symbol, nil]             Option of a plugin class to place this one before, e.g. option of a module mounted on another plugin (see `Command::Registry#register_option`)
        # @api public
        def option(name, description: nil,
          short: nil, allowed: nil, default: nil,
          on_set: nil, shorthand: nil, deprecation: nil, schema: nil, complete: nil, security: nil, sent_to: nil, help_depth: nil, before: nil)
          register_option_spec(
            Option.new(
              name:        name,
              description: description,
              short:       short,
              allowed:     allowed,
              default:     default,
              on_set:      on_set,
              shorthand:   shorthand,
              deprecation: deprecation,
              schema:      schema,
              complete:    complete,
              security:    security,
              sent_to:     sent_to,
              help_depth:  help_depth,
              origin:      caller_locations(1, 1).first&.absolute_path
            ),
            before: before
          )
        end

        # Store an Option in this class's registry.
        # @param spec   [Option]
        # @param before [nil]        Placement: only for the options of plugin classes (see `Plugins::Base.register_option_spec`)
        # @raise [ArgumentError] on duplicate option name
        def register_option_spec(spec, before: nil)
          raise ArgumentError, "Option #{spec.name.inspect}: placement is only for options of plugins" unless before.nil?
          raise ArgumentError, "Duplicate option: #{spec.name.inspect}" if option_specs.key?(spec.name)
          option_specs[spec.name] = spec
        end

        # Declare all options registered on this class onto a Parser instance.
        # An option already declared on the parser is not declared again: same definition, else error (see `Option#declare_on`).
        #
        # @param parser [Aspera::Cli::Parser]
        # @param target [Object, nil] default target object for Symbol and Proc `on_set` callbacks (defaults to self)
        # @return [void]
        def declare_options(parser, target: self)
          option_specs.each_value do |spec|
            spec.declare_on(parser, target: target)
          end
        end
      end
    end
  end
end
