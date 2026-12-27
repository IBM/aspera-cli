# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative '../assert'
require_relative '../nagios'
require_relative '../log'
require_relative '../environment'
require_relative '../uri_reader'
require_relative 'terminal_image'
require_relative 'security'
require_relative '../dot_container'
require 'base64'
require 'uri'
require 'pp'
require 'json'
require 'yaml'

module Aspera
  module Cli
    # Base class for all result types
    # Each result type is now a separate class instead of using a type field
    class Result
      attr_reader :data, :fields

      # @param data [nil, Object] The result data
      # @param fields [nil, Array<String>, Proc] Specification of fields to include
      def initialize(data: nil, fields: nil)
        Aspera.assert_type(fields, NilClass, Array, Proc)
        Aspera.assert_array_all(fields, String) if fields.is_a?(Array)
        @data = data
        @fields = fields
      end

      # @param data [Object] New data
      # @return [Result] Copy of this result, with other data (e.g. with secrets hidden)
      def with_data(data)
        dup.tap { |r| r.data = data }
      end

      # Format this result using the provided formatter
      # This method implements the Visitor pattern, allowing each Result subclass
      # to define how it should be formatted without the Formatter needing to know
      # about all Result types.
      # Base implementation handles common formats: text, nagios, ruby, json, jsonpp, yaml
      # Subclasses should call super first, then handle their specific formats
      # @param formatter [Formatter] The formatter to use
      # @return [nil]
      def format(formatter)
        # Apply field filtering once for formats that need it
        filtered_data = formatter.filter_on_fields(@data)
        case formatter.format_type
        when :nagios then Nagios.process(@data)
        when :text   then formatter.display_message(:data, @data.to_s)
        when *STRUCTURED_FORMATS then display_structured(formatter, filtered_data)
        when :image
          if @data.nil?
            formatter.display_message(:data, formatter.special_format('null (no image)'))
            return
          end
          Aspera.assert_type(@data, String) { 'image: URL or blob' }
          # Check if URL
          data =
            begin
              # just validate
              URI.parse(@data)
              if Environment.instance.url_method.eql?(:text)
                # A bare path or `file:` URL reads a local file: it may come from a server, so check it against the security level
                local_path = UriReader.local_path(@data)
                local_path.nil? ? UriReader.read(@data) : File.read(Security.instance.readable_path(local_path))
              else
                # The browser is a local program, and `open` of a local path or of a value starting with `-` runs a program or an option
                Security.instance.check_level(:medium, 'display of an image in a browser')
                Aspera.assert(%w[http https].include?(URI.parse(@data).scheme), type: Cli::BadArgument) { 'image to open in a browser shall be an http(s) URL' } unless Security.instance.allowed?(:low)
                Environment.instance.open_uri(@data)
                formatter.display_message(:info, "Opened URL in browser: #{@data}")
                :done
              end
            rescue URI::InvalidURIError
              @data
            end
          unless data.eql?(:done)
            # try base64
            data = begin
              Base64.strict_decode64(data)
            rescue ArgumentError
              data
            end
            # here, data is the image blob
            formatter.display_message(:data, TerminalImage.build(data, **formatter.image_options))
          end
        else Aspera.error_unexpected_value(formatter.format_type) { 'format' }
        end
      end

      # Formats rendering the data structure itself
      STRUCTURED_FORMATS = %i[ruby json jsonpp yaml].freeze
      # Types of a single value result (Text), or of items of a value list
      SCALAR_TYPES = [String, Integer, Float, Symbol, TrueClass, FalseClass].freeze

      protected

      # Used by `with_data`
      attr_writer :data

      private

      # Display a value in one of STRUCTURED_FORMATS
      # @param formatter [Formatter] The formatter to use
      # @param value     [Object]    Value to render
      # @return [nil]
      def display_structured(formatter, value)
        text =
          case formatter.format_type
          when :ruby   then PP.pp(value, +'')
          when :json   then JSON.generate(value)
          when :jsonpp then JSON.pretty_generate(value)
          when :yaml   then YAML.dump(value)
          else Aspera.error_unexpected_value(formatter.format_type) { 'structured format' }
          end
        formatter.display_message(:data, text)
      end
    end

    # Special result types - each has its own class
    class Result
      # Base class for special results
      # The type is automatically derived from the class name
      class Special < Result
        # Result without data: its type is the name of the class, e.g. `Result::Empty.new` (nothing found)
        # @api public
        def initialize
          # Convert class name to symbol: Empty -> :empty, Nothing -> :nothing
          type = self.class.name.split('::').last.gsub(/([a-z])([A-Z])/, '\1_\2').downcase.to_sym
          super(data: type)
        end

        def format(formatter)
          case formatter.format_type
          when :text, :nagios
            formatter.display_message(:data, @data.to_s)
          when *STRUCTURED_FORMATS
            # An empty list, or no value
            display_structured(formatter, @data.eql?(:empty) ? [] : nil)
          when :table, :csv
            if @data.eql?(:nothing)
              Log.log.debug('no result expected')
              return
            end
            formatter.display_message(:info, formatter.special_format(@data.to_s))
          else
            super
          end
        end
      end

      # Empty list result
      class Empty < Special
      end

      # Nothing expected result
      class Nothing < Special
      end

      # Null result
      class Null < Special
      end

      # Status result (success, complete, etc.)
      class Status < Result
        # @param data [String] Status of the command, e.g. `modified`: secrets hidden
        # @api public
        def initialize(data)
          Aspera.assert_type(data, String) { 'status result data' }
          super(data: data)
        end

        def format(formatter)
          data = formatter.hide_secrets? ? formatter.hide_secrets_in_string(@data) : @data
          case formatter.format_type
          when :text, :nagios
            formatter.display_message(:data, data)
          when *STRUCTURED_FORMATS
            display_structured(formatter, data)
          when :table, :csv
            formatter.display_message(:info, data)
          else
            super
          end
        end
      end

      # Success status result
      class Success < Status
        # Status `complete`
        # @api public
        def initialize
          super('complete')
        end
      end

      # Text result
      class Text < Result
        # @param data [String, Numeric, Symbol, Boolean] The value, hidden if it is a secret declared to `Secret::Hider`
        # @api public
        def initialize(data)
          Aspera.assert_type(data, *SCALAR_TYPES, type: ArgumentError) { 'text result data' }
          super(data: data)
        end

        def format(formatter)
          data = @data.is_a?(String) && formatter.hide_secrets? ? formatter.hide_secrets_in_string(@data) : @data
          case formatter.format_type
          when :text, :nagios
            formatter.display_message(:data, data.to_s)
          when *STRUCTURED_FORMATS
            display_structured(formatter, data)
          when :table, :csv
            formatter.display_message(:data, data)
          else
            super
          end
        end
      end

      # Image result (URL or blob)
      class Image < Result
        def initialize(data)
          Aspera.assert_type(data, String, NilClass) { 'image result data' }
          super(data: data)
        end

        def format(formatter)
          # Force image format for Image results
          formatter.format_type = :image
          super
        end
      end

      # Single object result (Hash)
      class SingleObject < Result
        # @param data   [Hash]                       The object
        # @param fields [nil, Array<String>, Proc]   Fields shown by default (`DEF` of option `fields`), `nil`: all
        # @api public
        def initialize(data, fields: nil)
          Aspera.assert_type(data, Hash) { 'single object result data' }
          super(data: data, fields: fields)
        end

        def format(formatter)
          case formatter.format_type
          when :image
            # Extract single field for image display
            data_array = [@data]
            fields = formatter.compute_fields(data_array, @fields)
            Aspera.assert(fields.length == 1, 'select a single field to display', type: Cli::BadArgument)
            Aspera.assert(@data.key?(fields.first), 'no such field', type: Cli::BadArgument)
            # Create an Image result and format it
            Image.new(@data[fields.first]).format(formatter)
          when :table, :csv
            Aspera.assert_type(@data, Hash) { 'result' }
            if @data.empty?
              formatter.display_message(:data, formatter.special_format('empty dict'))
            else
              # Fields are named by a String, also a Symbol key
              data = formatter.flat_hash? ? DotContainer.new(@data).to_dotted : @data.transform_keys(&:to_s)
              formatter.display_table([data], formatter.compute_fields([data], @fields), single: true)
            end
          else
            super
          end
        end
      end

      # Object list result (Array of Hash)
      # @note The `total` parameter is used to display pagination information (e.g., "Items: 10/100")
      class ObjectList < Result
        attr_reader :total

        # @param data [Array<Hash>] Array of hash objects to display
        # @param fields [Array<String>, Proc, nil] Fields to display in table/csv format
        # @param total [Integer, nil] Total number of items available (for pagination display)
        # @api public
        def initialize(data, fields: nil, total: nil)
          Aspera.assert_array_all(data, Hash, type: ArgumentError) { 'object list result data' }
          Aspera.assert_type(total, Integer, NilClass) { 'total' }
          super(data: data, fields: fields)
          @total = total
        end

        def format(formatter)
          formatter.display_item_count(@data.length, @total)
          case formatter.format_type
          when :image
            # Extract single field for image display
            Aspera.assert(@data.length == 1, 'image display requires a single result', type: Cli::BadArgument)
            SingleObject.new(@data.first).format(formatter)
          when :table, :csv
            Aspera.assert_array_all(@data, Hash) { 'result' }
            # Fields are named by a String, also a Symbol key
            data = formatter.flat_hash? ? @data.map { |obj| DotContainer.new(obj).to_dotted } : @data.map { |obj| obj.transform_keys(&:to_s) }
            formatter.display_table(data, formatter.compute_fields(data, @fields), single: false)
          else
            super
          end
        end
      end

      # Value list result (Array of values with a name)
      class ValueList < Result
        attr_reader :name

        # List of values, not objects: displayed as a table with one column
        # @param data [Array]  Values
        # @param name [String] Name of the column
        # @api public
        def initialize(data, name: 'id')
          Aspera.assert_type(data, Array) { 'value list result data' }
          Aspera.assert_type(name, String) { 'value list name' }
          super(data: data)
          @name = name
        end

        def format(formatter)
          case formatter.format_type
          when :table, :csv
            formatter.display_table(@data.map { |i| {@name => i} }, [@name])
          when :text
            formatter.display_message(:data, @data.join("\n"))
          when *STRUCTURED_FORMATS
            display_structured(formatter, @data)
          else
            super
          end
        end
      end

      class << self
        # Execute a bulk operation over a list of already-resolved items and return a CLI result.
        # This is a pure helper: it reads nothing from the CLI.
        # @param items   [Array]   List of items to process (one element when non-bulk)
        # @param is_bulk [Boolean] Whether the caller is in bulk mode
        # @param command [Symbol]  Operation name (:create, :delete, …) used to build the past-tense status string
        # @param id_result [String] Key in the result Hash used as item identifier
        # @param fields   [Object] Fields hint passed to the Result constructor (non-bulk only, when not :default)
        # @param bfail    [Boolean] When true, re-raise errors; when false, capture them as a status string
        # @yieldparam item [Object] Each item in `items`
        # @yieldreturn [Hash, Array, nil] REST response; a Hash replaces the default id-keyed result
        # @return [Result::ObjectList, Result::SingleObject]
        def bulk(items, is_bulk:, command:, id_result: 'id', fields: :default, bfail: true)
          Aspera.assert(block_given?, 'missing block')
          Log.log.warn('Empty list given for bulk operation') if items.empty?
          Log.dump(:bulk_operation, items)
          result_list = []
          items.each do |item|
            result = {id_result => item}
            begin
              res = yield(item)
              result = res if res.is_a?(Hash)
              # TODO: remove when faspio gw api fixes this
              result = res.first if res.is_a?(Array) && res.first.is_a?(Hash)
              # Ensure the id_result key is always present even when the API response uses a different key name
              result[id_result] = item unless result.key?(id_result)
              result['status'] = "#{command}#{'e' unless command.to_s.end_with?('e')}d".gsub(/yed$/, 'ied')
            rescue StandardError => e
              raise e if bfail
              result['status'] = e.to_s
            end
            result_list.push(result)
          end
          display_fields = [id_result, 'status']
          if is_bulk
            return ObjectList.new(result_list, fields: display_fields)
          else
            display_fields = fields unless fields.eql?(:default)
            return SingleObject.new(result_list.first, fields: display_fields)
          end
        end

        # Class method to automatically determine result type from data
        # @param data [Object] the data to analyze and format
        # @return [Result]
        # @api public
        def auto(data)
          case data
          when NilClass
            Null.new
          when Hash
            SingleObject.new(data)
          when Array
            all_types = data.map(&:class).uniq
            return ObjectList.new(data) if all_types.eql?([Hash])

            unsupported_types = all_types - SCALAR_TYPES
            return ValueList.new(data, name: 'list') if unsupported_types.empty?

            Aspera.error_unexpected_value(unsupported_types) { 'list item types' }
          when *SCALAR_TYPES
            Text.new(data)
          else
            Aspera.error_unexpected_value(data.class.name) { 'result type' }
          end
        end
      end
    end
  end
end
