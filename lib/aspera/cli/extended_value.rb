# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../uri_reader'
require_relative '../environment'
require_relative '../yaml'
require_relative '../log'
require_relative '../assert'
require_relative '../secret/hider'
require_relative 'error'
require_relative '../prompt'
require_relative 'security'
require_relative '../rainbow'
require_relative '../standard_input'
require_relative '../units/timestamp'
require 'json'
require 'base64'
require 'zlib'
require 'singleton'
using Rainbow

module Aspera
  module Cli
    # Command line extended values
    #
    # @!method self.instance
    #   Returns the singleton instance of ExtendedValue
    #   @return [ExtendedValue] the singleton instance
    class ExtendedValue
      include Singleton

      # First is default
      DEFAULT_DECODERS = %i[none json ruby yaml].freeze
      # Modes of `@stdin:`: text, binary, text without the last end of line, or the standard input read by the command (where a file is read)
      STDIN_MODES = ['', 'bin', 'chomp', 'stream'].freeze

      class << self
        # Decode comma separated table text
        def decode_csvt(value)
          col_titles = nil
          hash_array = []
          # Loaded on use: slow
          require 'csv'
          CSV.parse(value).each do |values|
            next if values.empty?
            if col_titles.nil?
              col_titles = values
            else
              hash_array.push(col_titles.zip(values).to_h)
            end
          end
          Log.log.warn('Titled CSV file without any row') if hash_array.empty?
          return hash_array
        end

        # JSON Parser, with more information on error location
        # extract a context: 10 chars before and after the error on the given line and display a pointer "^"
        # :reek:UncommunicativeMethodName
        def JSON_parse(value) # rubocop:disable Naming/MethodName
          JSON.parse(value)
        rescue JSON::ParserError => e
          m = /at line (\d+) column (\d+)/.match(e.message)
          raise if m.nil?
          line = m[1].to_i - 1
          column = m[2].to_i - 1
          lines = value.lines
          raise if line >= lines.size
          error_line = lines[line].chomp
          context_col_beg = [column - 10, 0].max
          context_col_end = [column + 10, error_line.length].min
          context = error_line[context_col_beg...context_col_end]
          cursor_pos = column - context_col_beg
          pointer = ' ' * cursor_pos + '^'.blink
          raise BadArgument, "#{e.message}\n#{context}\n#{pointer}"
        end

        # The value must be empty
        # @param value [String] The value as parameter
        # @param ext_type [Symbol] The method of extended value
        def assert_no_value(value, ext_type)
          Aspera.assert(value.empty?, type: BadArgument) { "no value allowed for extended value type: #{ext_type}" }
        end

        # Ask the user for a secret: on a web page if the user interface is graphical (option `ui`), else on terminal
        # @param prompt [String] Name of the secret, empty for default
        # @return [String] The secret
        def read_secret(prompt)
          prompt = 'secret' if prompt.empty?
          return Prompt.prompt_user_input(prompt, sensitive: true) unless Environment.instance.url_method.eql?(:graphical)
          require_relative 'web_secret'
          WebSecret.ask(prompt)
        end

        # @param mode [String] one of `STDIN_MODES`
        # @return [String, StandardInput] the content of the standard input, or for mode `stream` the standard input itself, read by the command
        def read_stdin(mode)
          case mode
          when '' then $stdin.read
          when 'bin' then $stdin.binmode.read
          when 'chomp' then $stdin.read.chomp
          when 'stream' then StandardInput.new
          else raise BadArgument, "`stdin` supports only: #{STDIN_MODES.map(&:inspect).join(', ')}"
          end
        end
      end

      private

      def initialize
        # Base handlers
        # Other handlers can be set using `on`
        # e.g. `preset` is reader in config plugin
        # @type [Hash{Symbol => Proc}]
        @handlers = {
          val:    lambda { |i| i },
          base64: lambda { |i| Base64.decode64(i) },
          csvt:   lambda { |i| ExtendedValue.decode_csvt(i) },
          date:   lambda { |i| Units::Timestamp.parse(i).getutc.iso8601 },
          env:    lambda { |i| ENV.fetch(i) { raise BadArgument, "environment variable #{i} is not set" } },
          file:   lambda { |i| Security.instance.read_file(i) },
          # Any local file (`file:`, bare path): allowed at level `low` only, see `Security::EXTENDED_VALUE_LEVELS`
          uri:    lambda { |i| UriReader.read(i) },
          json:   lambda { |i| ExtendedValue.JSON_parse(i) },
          lines:  lambda { |i| i.split("\n") },
          list:   lambda { |i| i[1..].split(i[0]) },
          none:   lambda { |i| ExtendedValue.assert_no_value(i, :none); nil }, # rubocop:disable Style/Semicolon
          path:   lambda { |i| File.expand_path(i) },
          re:     lambda { |i| Regexp.new(i, Regexp::MULTILINE) },
          ruby:   lambda { |i| Environment.secure_eval(i, __FILE__, __LINE__) },
          s:      lambda(&:to_s),
          secret: lambda { |i| ExtendedValue.read_secret(i) },
          stdin:  lambda { |i| ExtendedValue.read_stdin(i) },
          yaml:   lambda { |i| YAML.safe_load(i) },
          zlib:   lambda { |i| Zlib::Inflate.inflate(i) },
          extend: lambda { |i| ExtendedValue.instance.evaluate_extend(i) }
        }
        # Descriptions of handlers, for shell completion
        # @type [Hash{Symbol => String}]
        @descriptions = {
          val:    'Value as is: modifiers on the right are not evaluated',
          base64: 'Decode Base64',
          csvt:   'Decode titled CSV: Array of Hash',
          date:   'Date in UTC, ISO 8601: a date, or now, today, yesterday, tomorrow, optionally followed by -<duration> or +<duration>, e.g. now-24h',
          env:    'Value of environment variable',
          file:   'Content of local file',
          uri:    'Content of URL: http:, https:, data:, file:',
          json:   'Decode JSON',
          lines:  'Split lines: Array',
          list:   'Split on first character: Array',
          none:   'Null value',
          path:   'Local path, with ~ expanded',
          re:     'Regular expression',
          ruby:   'Evaluate Ruby code',
          s:      'Convert to String',
          secret: 'Ask secret, with prompt',
          stdin:  'Read standard input: empty, bin, chomp, or stream (read by a command that reads a file)',
          yaml:   'Decode YAML',
          zlib:   'Decompress zlib',
          extend: 'Evaluate embedded @<modifier>:<value>@'
        }
        @regex_single = nil
        @regex_inner = nil
        @default_decoder = nil
        update_regex
      end

      # Update the Regex to match an extended value based on @handlers
      # Single: anchored on the whole value (`\A`, `\z`), not on lines: a multi-line value is extended only if it starts with a modifier.
      # Inner: an extended value embedded in a text, for `@extend:`
      def update_regex
        handler_regex = "#{MARKER_START}(#{Regexp.union(modifiers.map(&:to_s)).source})#{MARKER_END}"
        @regex_single = Regexp.new("\\A#{handler_regex}(.*)\\z", Regexp::MULTILINE)
        @regex_inner = Regexp.new("#{handler_regex}([^#{MARKER_IN_END}]*)#{MARKER_IN_END}")
      end

      public

      attr_reader :default_decoder

      def default_decoder=(value)
        Log.log.debug { "Setting default decoder to (#{value.class}) #{value}" }
        Aspera.assert_values(value, DEFAULT_DECODERS)
        value = nil if value.eql?(:none)
        @default_decoder = value
      end

      # List of Extended Value methods
      def modifiers; @handlers.keys; end

      # @param name [Symbol] Extended Value method
      # @return [String, nil] description of the method, for shell completion
      def description(name) = @descriptions[name]

      # Add a new handler, or replace one
      # @param name        [Symbol]      method, used as `@<name>:`
      # @param description [String, nil] description, for shell completion; `nil` keeps the current one
      def on(name, description: nil, &block)
        Aspera.assert_type(name, Symbol) { 'name' }
        Aspera.assert(block) { "block required when registering handler for #{name}" }
        Log.log.debug { "Setting handler for #{name}" }
        @handlers[name] = block
        @descriptions[name] = description unless description.nil?
        update_regex
      end

      # Disable a handler: its use raises an error.
      # e.g. `@stdin:` in MCP server mode, where the standard input is the JSON-RPC stream: also the argument `-`, which is `@stdin:stream`.
      # @param name   [Symbol] Extended Value method
      # @param reason [String] Why it is disabled, for the error message, e.g. `in MCP server mode`
      def disable(name, reason)
        on(name) { |_| raise BadArgument, "@#{name}: extended value is disabled #{reason}" }
      end

      # @param value [Object] Value, not evaluated
      # @return [Boolean] `true` if the value starts with a modifier, e.g. `@file:key.pem`
      def extended?(value)
        value.is_a?(String) && @regex_single.match?(value)
      end

      # Parses a `String` value to extended value.
      # If it is a String using supported extended value modifiers, then evaluate them.
      # Other value types are returned as is.
      # @param value   [String] the value to parse
      # @param context [String] Context in which evaluation is done
      # @param allowed [Array<Class>,NilClass] Expected types
      # @return [String, Integer, Array, Hash, Boolean] Evaluated value
      def evaluate(value, context:, allowed: nil)
        return value unless value.is_a?(String)
        Aspera.assert_array_all(allowed, Class) unless allowed.nil?
        # use default decoder if not an extended value and expect complex types
        using_default_decoder = allowed&.all? { |t| DEFAULT_PARSER_TYPES.include?(t) } && !@regex_single.match?(value) && !@default_decoder.nil?
        value = [MARKER_START, @default_decoder, MARKER_END, value].join if using_default_decoder
        # First determine decoders, in reversed order
        handlers_reversed = []
        while (m = value.match(@regex_single))
          handler = m[1].to_sym
          handlers_reversed.unshift(handler)
          value = m[2]
          # `@val:` keeps the rest as is; `@extend:` too, unless the rest is a single extended value (e.g. `@extend:@file:x`): decoded first, then extended
          break if SPECIAL_HANDLERS.include?(handler) && (handler.eql?(:val) || @regex_inner.match?(value))
        end
        Log.log.trace1 { "evaluating: #{handlers_reversed}, value: #{value.class}:#{Secret::Hider.instance.hidden_copy(value)}" }
        handlers_reversed.each_with_index do |handler, index|
          # The standard input read by the command is not a value
          raise BadArgument, '@stdin:stream is read by the command, it cannot be decoded: use @stdin:' if value.is_a?(StandardInput)
          Security.instance.check_extended_value(handler)
          # The value read by the previous handler may be a secret
          Security.instance.check_secret_processing("@#{handler}") { Secret::Hider.instance.contains_secret?(value) } if index.positive?
          value = @handlers[handler].call(value)
          # Values read from a secret source are hidden wherever they appear: logs, results
          if SECRET_HANDLERS.include?(handler)
            value.is_a?(String) ? Secret::Hider.instance.add_secret_values(value) : Secret::Hider.instance.add_secrets_in(value)
          end
        rescue StandardError, ScriptError => e
          # ScriptError: syntax error in `@ruby:`
          raise BadArgument, "Evaluation of #{MARKER_START}#{handler}#{MARKER_END} for #{context}: #{e.message}"
        end
        # Only where a command reads a file, see `Argument#stdin`
        raise BadArgument, "@stdin:stream is only for a command that reads a file, not for #{context}: use @stdin:" if value.is_a?(StandardInput) && !allowed&.include?(StandardInput)
        return value
      end

      # Find inner extended values
      # Evaluated values are inserted as is: not evaluated again
      # Only used in above lambda
      def evaluate_extend(value)
        value.gsub(@regex_inner) do
          m = Regexp.last_match
          sub_value = "@#{m[1]}:#{m[2]}"
          Log.log.debug { "evaluating #{sub_value}" }
          sub_value = evaluate(sub_value, context: 'composite extended value')
          # In a text, a secret is not the whole value
          Security.instance.check_secret_processing('@extend') { Secret::Hider.instance.contains_secret?(sub_value) }
          sub_value.to_s
        end
      end
      # marker "@"
      MARKER_START = '@'
      # marker ":"
      MARKER_END = ':'
      # marker "@"
      MARKER_IN_END = '@'

      # Special handlers stop processing of handlers on right
      # :extend includes processing of other handlers in itself, except if the value on right has no embedded value
      # :val keeps the value intact
      SPECIAL_HANDLERS = %i[extend val].freeze
      # Handlers that read a secret
      SECRET_HANDLERS = %i[secret vault].freeze

      # Array and Hash types:
      DEFAULT_PARSER_TYPES = [Array, Hash].freeze
      private_constant :MARKER_START, :MARKER_END, :MARKER_IN_END, :SPECIAL_HANDLERS, :SECRET_HANDLERS, :DEFAULT_PARSER_TYPES
    end
  end
end
