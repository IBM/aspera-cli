# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../schema/registry'
require_relative 'option/declarator'
require_relative 'option/type'
require_relative 'special_values'
require_relative 'terminal_formatter'
require_relative 'table_fitter'
require_relative 'terminal_image'
require_relative 'security'
require_relative '../secret/hider'
require_relative '../environment'
require_relative '../uri_reader'
require_relative '../log'
require_relative '../assert'
require_relative '../markdown'
require_relative '../dot_container'
require_relative '../rainbow'
require_relative '../hash_ext'
require 'base64'
require 'uri'
require 'json'
require 'yaml'
require 'pp'
using Rainbow
using Aspera::HashExt

module Aspera
  module Cli
    # Take care of CLI output on terminal
    class Formatter
      extend Option::Declarator

      # `-` remove a fields from the list
      FIELDS_LESS = '-'
      # supported output formats
      DISPLAY_FORMATS = %i[text nagios ruby json jsonpp yaml table csv image].freeze
      # Formats rendering the data structure itself
      STRUCTURED_FORMATS = %i[ruby json jsonpp yaml].freeze
      # user output levels
      DISPLAY_LEVELS = %i[info data error].freeze
      # column names for single object display in table
      SINGLE_OBJECT_COLUMN_NAMES = %i[field value].freeze
      # Terminal: vertical separator for list of strings.
      STR_LST_SEP_VERT = "\n"
      private_constant :FIELDS_LESS, :DISPLAY_FORMATS, :DISPLAY_LEVELS, :SINGLE_OBJECT_COLUMN_NAMES, :STR_LST_SEP_VERT

      option :out,          description: 'Output rendering options', schema: Schema::Registry::OUT_OPTIONS
      option :display,      description: 'Output only some information', allowed: DISPLAY_LEVELS, default: :data, deprecation: {last: '4.27.0', message: 'use --out.level'}
      option :format,       description: 'Output format (also: --out.format)', allowed: DISPLAY_FORMATS, default: :table
      option :output,       description: 'Destination for results', deprecation: {last: '4.27.0', message: 'use --out.file'}, complete: :file, security: :low
      option :fields,       description: "Comma separated list of: fields, or #{SpecialValues::ALL}, or #{SpecialValues::DEF} (also: --out.fields)", allowed: [String, Array, Regexp, Proc], default: SpecialValues::DEF
      option :select,       description: 'Select only some items in lists: column, value (also: --out.select)', allowed: [Hash, Proc]
      option :table_style,  description: '(Table) Display style',                                                                             allowed: [Hash], deprecation: {last: '4.27.0', message: 'use --out.table'}
      option :flat_hash,    description: '(Table) Display deep values as additional keys',                                                    allowed: Option::Type::BOOLEAN, default: true,                    deprecation: {last: '4.27.0', message: 'use --out.flat'}
      option :multi_single, description: '(Table) Control how object list is displayed as single table, or multiple objects',                 allowed: %i[no yes single], default: :no,                 deprecation: {last: '4.27.0', message: 'use --out.table.pivot'}
      option :show_secrets, description: 'Show secrets on command output',                                                                    allowed: Option::Type::BOOLEAN, default: false,                   deprecation: {last: '4.27.0', message: 'use --out.secrets'}, security: :low
      option :image,        schema: Schema::Registry::IMAGE_OPTIONS, deprecation: {last: '4.27.0', message: 'use --out.img'}
      # All formatter options are handled by `option_handler`, executed on the formatter instance
      option_specs.each_value { |spec| spec.on_set = ->(value) { option_handler(spec.name, value) } }

      class << self
        # Replace special values with a readable version on terminal
        # @param input_hash            [Hash]   Object to display (not modified)
        # @param string_list_separator [String] Separator of the items of a list of strings
        # @return [Hash] Copy of input_hash with special values replaced, also in nested objects
        def replace_specific_for_terminal(input_hash, string_list_separator)
          input_hash.transform_values do |value|
            case value
            when NilClass then TerminalFormatter.special_format('null')
            when String then value.empty? ? TerminalFormatter.special_format('empty string') : value
            when Proc then TerminalFormatter.special_format('lambda')
            when Array
              if value.empty? then TerminalFormatter.special_format('empty list')
              elsif value.all?(String) then value.join(string_list_separator)
              else value.map { |item| item.is_a?(Hash) ? replace_specific_for_terminal(item, string_list_separator) : item }
              end
            when Hash
              value.empty? ? TerminalFormatter.special_format('empty dict') : replace_specific_for_terminal(value, string_list_separator)
            else value
            end
          end
        end

        # Check the syntax of a JMESPath expression, e.g. of `--out.query`, before the command is executed
        # @param expression [String] JMESPath expression
        # @param label      [String, nil] Name of the option, for the error message
        # @raise [Cli::BadArgument] if the syntax is invalid
        # @return [nil]
        def check_jmespath(expression, label = nil)
          require 'jmespath'
          JMESPath::Parser.new.parse(expression)
          nil
        rescue JMESPath::Errors::SyntaxError => e
          raise Cli::BadArgument, "#{"#{label}: " if label}JMESPath: #{e.message}"
        end

        # @param fields [Array<String>] List of fields to not display
        # @return [Array<String>] List of fields to display, including special values (`ALL`) and tagged (`-`) fields
        def all_but(*fields)
          Aspera.assert_array_all(fields, String)
          fields.map { |i| "#{FIELDS_LESS}#{i}" }.unshift(SpecialValues::ALL)
        end
      end

      # initialize the formatter
      def initialize
        @options = {}
        # Colors auto-detected at load time (aspera/rainbow), restored when `--out.colors` is reset
        @colors_detected = Rainbow.enabled
        # Value of `--out.colors`: `true`, `false`, or `nil` for detection
        @colors = nil
        # File where results are written (`--out.file`), `nil`: standard output
        @output_file = nil
        # Destination of results without file: standard output, or the one of the command in `mcp server` (see `Mcp::Tool::Streams`)
        @standard_output = $stdout
        @spinner = nil
      end

      # Display item count if total is provided
      def display_item_count(count, total)
        return if total.nil?
        count = count.to_i
        total = total.to_i
        return if total.eql?(0) && count.eql?(0)
        count_msg = "Items: #{count}/#{total}"
        count_msg = count_msg.bg(:red) unless count.eql?(total)
        display_status(count_msg)
      end

      # Spinner of a long operation, on a terminal only (not with `--out.level=error` or `data`).
      # The first call with `action: :spin` starts it after a delay, the next ones update its title, `:success` or `:fail` stops it.
      # @param title  [String, nil] Text shown next to the spinner
      # @param action [Symbol]      `:spin`, `:success` or `:fail`
      # @return [nil]
      # @api public
      def long_operation(title = nil, action: :spin)
        return unless Environment.terminal?
        return if %i[error data].include?(@options[:display])

        # Handle the "delayed start" state
        return @spinner = :starting if action == :spin && @spinner.nil?

        # Cleanup if we try to stop a spinner that never actually started
        @spinner = nil if action != :spin && @spinner == :starting
        return if @spinner.nil?

        # Initialize the real TTY object if it's currently just the :starting symbol
        if @spinner == :starting
          # Loaded on use, only on a terminal
          require 'tty-spinner'
          @spinner = TTY::Spinner.new('[:spinner] :title', format: :classic)
          @spinner.update(title: '')
          @spinner.start
        end

        @spinner.update(title: title) if title

        case action
        when :spin
          @spinner.spin
        when :success, :fail
          action == :success ? @spinner.success : @spinner.error
          @spinner.stop
          @spinner = nil
        end
      end

      # Declare formatter options on the parser, with `on_set` callbacks executed on this instance.
      # Called from Runner after Formatter.new.
      # @param parser [Aspera::Cli::Parser]
      # @return [nil]
      def declare_options(parser)
        # Used by `option_handler` to dispatch `--out` sub-options
        @parser = parser
        self.class.declare_options(parser, target: self)
        nil
      end

      # `on_set` callback called by the option manager for all formatter options
      # @param option_symbol [Symbol]      Option name (one of :out, :format, :output, :display, :fields, :select, :table_style, :flat_hash, :multi_single, :show_secrets, :image)
      # @param value         [Object, nil] New value
      # @return [nil]
      def option_handler(option_symbol, value)
        return dispatch_out(value) if option_symbol.eql?(:out)
        @options[option_symbol] = value
        # special handling of some options
        case option_symbol
        when :format
          # The default output level depends on the format, unless the level is set explicitly (e.g. `--out.level`)
          @options[:display] = value.eql?(:table) ? :info : :data if @parser.nil? || @parser.option_def(:display).source.eql?(:default)
        when :output
          close_output_file
          $stdout = @output_file = File.open(value, 'w') unless value.eql?('-')
          apply_colors
        when :image
          # get list if key arguments of method
          allowed_options = TerminalImage.method(:build).parameters.select { |i| i[0].eql?(:key) }.map { |i| i[1] }
          # check that only supported options are given
          unknown_options = value.keys.map(&:to_sym) - allowed_options
          Aspera.assert(unknown_options.empty?, type: Cli::BadArgument) { "Invalid parameter(s) for option image: #{unknown_options.join(', ')}, use #{allowed_options.join(', ')}" }
        end
        nil
      end

      # Results go to the standard output again, and the file of `--out.file` is closed, if any: what was written is in the file.
      # For commands executed in a process that goes on after them (`mcp server`): one file would stay open for each command.
      # On the command line, the file is closed at the end of the process.
      # @return [nil]
      def close_output_file
        return if @output_file.nil?
        $stdout = @standard_output
        file = @output_file
        @output_file = nil
        file.close
        nil
      end

      # Option `out` is a composite Hash: each key given sets the individual option, with validation, and with the source of the value:
      # e.g. a key of `out` in a preset does not replace an individual option of the command line, nor of a preset with a higher priority.
      # @param out [Hash] Value of option `out`: the keys given, merged with the previous ones
      # @return [nil]
      def dispatch_out(out)
        Aspera.assert_type(out, Hash)
        # Initial value: the option is being declared
        return if out.empty?
        given = @parser.option_def(:out).last_given
        given.value.each_key do |k|
          v = out[k]
          case k.to_sym
          when :format   then set_from_out(:format, v, given)
          when :level    then set_from_out(:display, v, given)
          when :file     then set_from_out(:output, v, given)
          when :fields   then set_from_out(:fields, v, given)
          when :select   then set_from_out(:select, v, given)
          when :table
            Aspera.assert_type(v, Hash)
            table_hash = v.transform_keys(&:to_sym)
            set_from_out(:multi_single, table_hash.delete(:pivot), given) if table_hash.key?(:pivot)
            set_from_out(:table_style, table_hash, given) unless table_hash.empty?
          when :flat     then set_from_out(:flat_hash, v, given)
          when :secrets  then set_from_out(:show_secrets, v, given)
          when :img      then set_from_out(:image, v, given)
          when :query    then self.query = v
          when :utf8     then Environment.unicode = v
          when :colors
            @colors = v
            apply_colors
          else Aspera.error_unexpected_value(k) { 'out sub-option' }
          end
        end
        nil
      end

      # @param option_symbol [Symbol]               Individual option
      # @param value         [Object]               Value of the key of `out`
      # @param given         [Option::Value::Given] Where the value of `out` comes from
      # @return [nil]
      def set_from_out(option_symbol, value, given)
        @parser.set_option(option_symbol, value, source: given.source, configured: given.configured, warn_deprecation: false)
        nil
      end

      # Enable colors as set by `--out.colors`, else as detected, but not when results go to a file
      # @return [nil]
      def apply_colors
        Rainbow.enabled = @colors.nil? ? @colors_detected && @output_file.nil? : @colors
        nil
      end

      # Set the query of `--out.query`, syntax of a JMESPath expression is checked before the command is executed
      # @param expression [String, Proc, nil] JMESPath expression, or Ruby lambda, or `nil` for none
      def query=(expression)
        Aspera.assert_type(expression, String, Proc, NilClass, type: Cli::BadArgument) { 'out.query' }
        self.class.check_jmespath(expression) if expression.is_a?(String)
        @options[:query] = expression
      end

      # Main output method for displaying messages to the user
      # This method is used by Result classes to output formatted data
      # @param message_level [Symbol] The level of the message - must be one of: :data, :info, :error
      # @param message [String] The message to display
      # @param hide_secrets [Boolean] Whether to hide secrets in the message (default: true)
      # @return [nil]
      # @note Message display behavior depends on the message_level:
      #   - `:data` messages are displayed unless display level is `:error`
      #   - `:info` messages are only displayed when display level is `:info`
      #   - `:error` messages are always displayed on `stderr`
      def display_message(message_level, message, hide_secrets: true)
        message = Secret::Hider.instance.hide_secrets_in_string(message) if hide_secrets && message.is_a?(String) && hide_secrets?
        case message_level
        when :data then $stdout.puts(message) unless @options[:display].eql?(:error)
        when :info then $stdout.puts(message) if @options[:display].eql?(:info)
        when :error then $stderr.puts(message) # rubocop:disable Style/StderrPuts
        else Aspera.error_unexpected_value(message_level)
        end
      end

      # Display a message of information, not a result of the command: only at level `info` (`--out.level`, default with format `table`).
      # @param status [String] Message
      # @param kwargs [Hash]   `hide_secrets:` (default `true`), see {#display_message}
      # @return [nil]
      # @api public
      def display_status(status, **kwargs)
        display_message(:info, status, **kwargs)
      end

      # Check if secrets should be hidden: always, unless explicitly requested (`--out.secrets=yes`)
      def hide_secrets?
        !@options[:show_secrets]
      end

      # @param data [Object] Data of a result
      # @return [Object] Copy of data with secrets hidden (by key name, and declared values), or data itself if secrets are shown
      def hide_secrets(data)
        hide_secrets? ? Secret::Hider.instance.hidden_copy(data) : data
      end

      # Display results using the Visitor pattern
      # Each Result subclass knows how to format itself by calling the appropriate
      # formatter method, eliminating the need for type checking in the formatter.
      # @param result [Result] Result object to display
      def display_results(result)
        require_relative 'result'
        Aspera.assert_type(result, Cli::Result) { 'result must be a Result object' }

        Log.log.debug { "display_results: result class=#{result.class.name}" }
        Log.dump(:data, result.data, level: :trace1)
        Log.dump(:fields, result.fields, level: :trace1)

        result = prepare(result, hide: hide_secrets?)

        # Use the Visitor pattern: delegate formatting to the result object
        result.format(self)
      end

      # First steps on a result, the same on the command line and in the MCP server: secrets hidden, then `--out.query`.
      # The next ones are `select` and `fields`: `#filter_on_fields` (structured data), or `#display_table`.
      # @param result [Result]  Result of a command (not modified)
      # @param hide   [Boolean] Hide secrets
      # @return [Result]
      def prepare(result, hide: true)
        # Hide secrets in a copy of data: it may be shared (e.g. a preset of the configuration)
        result = result.with_data(Secret::Hider.instance.hidden_copy(result.data)) if hide
        # Secrets are hidden before the expression may rename their keys
        query_result(result)
      end

      # Public methods exposed to Result classes for formatting

      # Display a value in one of `STRUCTURED_FORMATS`
      # @param value [Object] Value to render
      # @return [nil]
      def display_structured(value)
        text =
          case format_type
          when :ruby   then PP.pp(value, +'')
          when :json   then JSON.generate(value)
          when :jsonpp then JSON.pretty_generate(value)
          when :yaml   then YAML.dump(value)
          else Aspera.error_unexpected_value(format_type) { 'structured format' }
          end
        display_message(:data, text)
      end

      # Display an image: in the terminal, or in the browser if it is a URL and the user interface is graphical
      # @param image [String, nil] URL, local path, or content (binary or base64)
      # @return [nil]
      def display_image(image)
        return display_message(:data, special_format('null (no image)')) if image.nil?
        Aspera.assert_type(image, String) { 'image: URL or blob' }
        blob =
          begin
            # just validate
            uri = URI.parse(image)
            return open_image(image, uri) unless Environment.instance.url_method.eql?(:text)
            # A bare path or `file:` URL reads a local file: it may come from a server, so check it against the security level
            local_path = UriReader.local_path(image)
            local_path.nil? ? UriReader.read(image) : File.read(Security.instance.readable_path(local_path))
          rescue URI::InvalidURIError
            image
          end
        # try base64
        blob = begin
          Base64.strict_decode64(blob)
        rescue ArgumentError
          blob
        end
        display_message(:data, TerminalImage.build(blob, **image_options))
      end

      # Get the current format type
      def format_type
        @options[:format]
      end

      # Hide secrets in a string
      def hide_secrets_in_string(string)
        Secret::Hider.instance.hide_secrets_in_string(string)
      end

      # Get special format string
      def special_format(text)
        TerminalFormatter.special_format(text)
      end

      # Check if flat_hash option is enabled
      def flat_hash?
        @options[:flat_hash]
      end

      # Get image options
      def image_options
        @options[:image].symbolize_keys
      end

      # Compute the list of all fields for all provided objects
      # @param data [Array<Hash>] objects
      # @return [Array<String>] All fields of all objects in list of objects
      def all_fields(data)
        data.flat_map(&:keys).uniq
      end

      # Given the list of objects (with all fields) and a default filter, including `DEF`, `ALL` and `-`,
      # expand and compute the actual list of fields to display.
      # @param data [Array<Hash>] Data to display
      # @param default [Array<String>, Proc] List of fields to display by default (may contain special values)
      # @return [Array<String>] List of fields to display
      def compute_fields(data, default)
        Log.log.debug { "compute_fields: data:#{data.class} default:#{default.class} #{default}" }
        Log.dump(:compute_fields_default, default, level: :trace1)
        # the requested list of fields, but if can contain special values
        request =
          case @options[:fields]
          # when NilClass then [SpecialValues::DEF]
          when String then @options[:fields].split(',')
          when Array then @options[:fields]
          when Regexp then return all_fields(data).select { |i| i.match(@options[:fields]) }
          when Proc then return all_fields(data).select { |i| @options[:fields].call(i) }
          else Aspera.error_unexpected_value(@options[:fields])
          end
        Aspera.assert_array_all(request, String, type: Cli::BadArgument) { 'option fields' }
        # Each item: [name, explicit], explicit is false for the fields of `DEF` and `ALL`
        request = request.map { |i| [i, true] }
        result = []
        until request.empty?
          item, explicit = request.shift
          removal = false
          if item[0].eql?(FIELDS_LESS)
            removal = true
            item = item.delete_prefix(FIELDS_LESS)
          end
          case item
          when SpecialValues::ALL
            # get the list of all column names used in all lines, not just first one, as all lines may have different columns
            request.unshift(*all_fields(data).map { |i| [i, false] })
          when SpecialValues::DEF
            default = all_fields(data).select { |i| default.call(i) } if default.is_a?(Proc)
            default = all_fields(data) if default.nil?
            request.unshift(*default.map { |i| [i, false] })
          else
            if removal
              result.delete(item)
            elsif explicit
              # A field named explicitly is placed at this position, also if already in the list (e.g. `DEF,b` moves `b` to the end)
              result.delete(item)
              result.push(item)
            else
              # A field of `DEF` or `ALL` already in the list keeps its position (e.g. `b,DEF` keeps `b` first)
              result.push(item) unless result.include?(item)
            end
          end
        end
        Log.dump(:compute_fields, result, level: :trace1)
        return result
      end

      # Filter data on options `select` (list of objects) and `fields` (list of objects, or single object), for formats other than `table` and `csv`.
      # With these formats, all fields are displayed by default: `DEF` is all the fields.
      # Fields are named by a String: a Symbol key (e.g. of `config plugins show`) is the field of its String, the keys of a filtered item are Strings.
      # @param data [Object] Data of the result
      # @return [Object] Filtered data: with a single field, only its value (single object), or the list of its values (list of objects)
      def filter_on_fields(data)
        case data
        when Hash
          return data if @options[:fields].eql?(SpecialValues::DEF)
          data = data.transform_keys(&:to_s)
          selected_fields = compute_fields([data], nil)
          return data[selected_fields.first] if selected_fields.length == 1
          data.slice(*selected_fields)
        when Array
          # by default, keep all data intact
          return data if @options[:fields].eql?(SpecialValues::DEF) && [nil, {}].include?(@options[:select])
          Aspera.assert_array_all(data, Hash) { 'filter or select' }
          data = filter_columns_on_select(data.map { |item| item.transform_keys(&:to_s) })
          return data if @options[:fields].eql?(SpecialValues::DEF)
          selected_fields = compute_fields(data, nil)
          return data.map { |i| i[selected_fields.first] } if selected_fields.length == 1
          data.map { |i| i.slice(*selected_fields) }
        else
          data
        end
      end

      # Filter the list of items on the select option
      # @param data [Array<Hash>] List of items (not modified)
      # @return [Array<Hash>] Selected items
      def filter_columns_on_select(data)
        case @options[:select]
        when Proc
          begin
            data.select { |i| @options[:select].call(i) }
          rescue StandardError => e
            raise Cli::BadArgument, "Error in user-provided ruby lambda code during select: #{e.message}"
          end
        when Hash
          data.select do |item|
            # Not flattened with a structured format: a dot-path key is looked up in the flattened item, as in a table
            flat = nil
            @options[:select].all? do |k, v|
              value = item.key?(k) ? item[k] : (flat ||= DotContainer.new(item).to_dotted)[k]
              # A Symbol value (e.g. name of a plugin) is displayed as a String: selected by the String of the command line
              value.eql?(v) || (value.is_a?(Symbol) && value.to_s.eql?(v))
            end
          end
        else data
        end
      end

      # Apply the query of `--out.query` to the data of an object or list result
      # @param result [Result] Result of command
      # @return [Result] Result with the value of the expression, or `result` if no query, or not an object or list
      def query_result(result)
        return result if @options[:query].nil?
        data =
          case result
          when Result::SingleObject, Result::ObjectList, Result::ValueList then result.data
          when Result::Empty then []
          else return result
          end
        value =
          if @options[:query].is_a?(Proc)
            begin
              # JSON view of the value, as with JMESPath: keys, and objects like `Time`, become strings
              JSON.parse(JSON.generate(@options[:query].call(data)))
            rescue StandardError => e
              raise Cli::BadArgument, "Error in user-provided ruby lambda code during query: #{e.message}"
            end
          else
            begin
              JMESPath.search(@options[:query], data)
            rescue JMESPath::Errors::Error => e
              raise Cli::BadArgument, "JMESPath: #{e.message}"
            end
          end
        # Lists of objects, and lists of scalar values are displayed as tables
        return Result.auto(value) unless value.is_a?(Array) && !value.all?(Hash) && !value.all? { |i| Result::SCALAR_TYPES.include?(i.class) }
        Aspera.assert(STRUCTURED_FORMATS.include?(@options[:format]), type: Cli::BadArgument) do
          "Result of query is a list of lists or of mixed values: use a JMESPath multi-select hash (e.g. `[].{a: x, b: y}`), or a format among: #{STRUCTURED_FORMATS.join(', ')}"
        end
        Result.new(data: value)
      end

      # Displays a list of objects
      # @param object_array [Array<Hash>] Array of hash
      # @param fields [Array<String>] List of column names
      # @param single [Boolean] Contains a single object to display
      # @return [nil]
      def display_table(object_array, fields, single: false)
        Aspera.assert_array_all(object_array, Hash)
        Aspera.assert_array_all(fields, String)
        # select before the empty check: no item may remain
        object_array = filter_columns_on_select(object_array)
        if object_array.empty?
          # no  display for csv
          display_message(:info, TerminalFormatter.special_format('empty')) if @options[:format].eql?(:table)
          return
        end
        format_style = @options[:table_style].symbolize_keys
        string_list_separator = format_style.delete(:str_lst_sep) || STR_LST_SEP_VERT
        # convert data to string, and keep only display fields
        object_array = object_array.map { |i| self.class.replace_specific_for_terminal(i, string_list_separator) }
        # if table has only one element, and only one field, display the value
        if object_array.length == 1 && fields.length == 1
          Log.log.debug("single element, field: #{fields.first}")
          data = object_array.first[fields.first]
          unless data.is_a?(Array) && data.all?(Hash)
            display_message(:data, data)
            return
          end
          object_array = data
          fields = all_fields(object_array)
          single = false
        end
        Log.dump(:object_array, object_array)
        Log.dump(:fields, fields)
        # convert data to string, and keep only display fields
        final_table_rows = object_array.map { |r| fields.map { |c| r[c].to_s } }
        # remove empty rows
        final_table_rows.select! { |i| !(i.is_a?(Hash) && i.empty?) }
        # fields: list of column names to display
        case @options[:format]
        when :table
          format_style[:border] = :unicode_round if Environment.terminal_supports_unicode?
          # fit in the requested maximum width, or in the terminal
          width = format_style.delete(:width) || Environment.terminal_columns
          if single || @options[:multi_single].eql?(:yes) ||
              (@options[:multi_single].eql?(:single) && final_table_rows.length.eql?(1))
            # display multiple objects as multiple transposed tables
            final_table_rows.each do |row|
              display_message(:data, TableFitter.table(
                headings:  SINGLE_OBJECT_COLUMN_NAMES,
                rows:      fields.zip(row),
                style:     format_style,
                width:     width
              ))
            end
          else
            # display the table as single table
            display_message(:data, TableFitter.table(
              headings:  fields,
              rows:      final_table_rows,
              style:     format_style,
              width:     width
            ))
          end
        when :csv
          add_headers = format_style.delete(:headers)
          # Loaded on use: slow
          require 'csv'
          output = CSV.generate(**format_style) do |csv|
            csv << fields if add_headers
            final_table_rows.each do |row|
              csv << row
            end
          end
          display_message(:data, output)
        else
          raise "not expected: #{@options[:format]}"
        end
        nil
      end

      private

      # The browser is a local program, and `open` of a local path or of a value starting with `-` runs a program or an option
      # @param image [String] URL
      # @param uri   [URI]    Same, parsed
      # @return [nil]
      def open_image(image, uri)
        Security.instance.check_level(:medium, 'display of an image in a browser')
        Aspera.assert(%w[http https].include?(uri.scheme), type: Cli::BadArgument) { 'image to open in a browser shall be an http(s) URL' } unless Security.instance.allowed?(:low)
        Environment.instance.open_uri(image)
        display_message(:info, "Opened URL in browser: #{image}")
      end
    end
  end
end
