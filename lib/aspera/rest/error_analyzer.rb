# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'call_error'
require_relative '../log'
require_relative '../assert'
require_relative '../secret/hider'
require 'singleton'
require 'net/http'
require 'json'

module Aspera
  module Rest
    # Analyze the response of REST calls, and raise a CallError on error
    #
    # A handler recognizes one shape of error in a response, and returns the error found (see `add_handler`).
    # The first handler that finds an error gives it: the handlers of the product of the API (added by its bundle, named by its client `Rest::Client.new(errors:)`)
    # are tried first, in the order of the client, then the generic shapes (`generic: true`), in order of addition (most specific first).
    # The handlers of a product are not tried for the APIs of other products.
    # A response with a code other than 2XX is an error even if no handler finds one: its message is then an excerpt of the body.
    # The message of an error with a code other than 2XX ends with the method, the URL (without query, that can contain credentials) and the HTTP status.
    #
    # @!method self.instance
    #   Returns the singleton instance of ErrorAnalyzer
    #   @return [ErrorAnalyzer] the singleton instance
    class ErrorAnalyzer
      include Singleton

      # Line of the backtrace of a Ruby exception (Exception#full_message), e.g. `\tfrom /app/x.rb:12:in 'y'`
      BACKTRACE_LINE = /^\s+from \S.*:\d+:in /
      # Types of the values of fields given as details of an error
      DETAIL_TYPES = [String, Integer].freeze
      # Maximum length of the excerpt of a body that no handler recognizes
      BODY_EXCERPT_MAX = 300
      # Start of an HTML page (e.g. the error page of a proxy): only its title is given
      HTML_PAGE = /\A\s*<(!doctype|html)/i
      # Control characters, that are not in a text (binary body)
      NOT_TEXT = /[\x00-\x08\x0E-\x1F\x7F]/
      private_constant :BACKTRACE_LINE, :DETAIL_TYPES, :BODY_EXCERPT_MAX, :HTML_PAGE, :NOT_TEXT

      attr_accessor :log_file

      class << self
        # Check the HTTP code only: an API can also return an error with a code 2XX (handlers with `always`)
        # @param context [Hash] Context given to handlers
        # @return [Boolean] `true` if the HTTP code is 2XX
        def success?(context)
          context[:response].code.start_with?('2')
        end

        # Select the fields of an error to show after its message (used by handlers): nested values are not given
        # @param hash    [Hash]  Object with the message of an error
        # @param exclude [Array] Keys not to give as details (message, code)
        # @return [Hash] Fields of `hash` that are details of the error: strings and integers
        def details(hash, exclude)
          hash.reject { |k, v| exclude.include?(k) || !DETAIL_TYPES.include?(v.class) }
        end
      end

      # Create the analyzer without handlers: they are added when the code of the APIs is loaded
      # (generic shapes in `aspera_errors.rb`, handlers of a product by its bundle)
      def initialize
        # Handlers of the generic shapes, in order: `name`, `block`
        @error_handlers = []
        # Handlers of a product, by name: `name`, `block`
        @product_handlers = {}
        @log_file = nil
      end

      # Analyzes the response of a REST call, and raises a CallError if it is an error:
      # the HTTP code is not 2XX, or a handler finds an error (an API can return an error with code 2XX).
      # @param req  [Net::HTTPRequest]  the HTTP request
      # @param data [Object]            the parsed response body
      # @param http [Net::HTTPResponse] the raw HTTP response
      # @param handlers [Array<String>] Names of the handlers of the product of the API, tried before the generic ones
      # @raise [CallError] on error
      def raise_on_error(req, data, http, handlers: [])
        Log.log.debug { "raise_on_error #{req.method} #{req.path} #{http.code}" }
        context = {request: req, response: http, data: data}
        name, error = find_error(context, handlers.map { |handler| @product_handlers.fetch(handler) } + @error_handlers)
        messages = error.nil? ? [] : error_lines(error, http)
        unless self.class.success?(context)
          # The body of an error that no handler recognizes can give its cause
          excerpt = body_excerpt(data, http) if error.nil?
          messages.push("body: #{excerpt}") unless excerpt.nil?
          messages.push(status_line(req, http))
        end
        return if messages.empty?
        messages = messages.map { |message| without_backtrace(message) }
        Log.log.trace1 { "Found error: #{name || 'HTTP status'}: #{messages}" }
        log_error(name, context, messages)
        raise CallError, context.merge(messages: messages, code: error&.[](:code), details: error&.[](:details) || {})
      end

      # Raises the error of a response with a code 2XX whose content is not JSON, whereas its type says it
      # @param req  [Net::HTTPRequest]  the HTTP request
      # @param data [String]            the response body
      # @param http [Net::HTTPResponse] the raw HTTP response
      # @raise [CallError] always
      def raise_invalid_json(req, data, http)
        excerpt = body_excerpt(data, http)
        messages = ['invalid JSON in the response', ("body: #{excerpt}" unless excerpt.nil?), status_line(req, http)].compact
        raise CallError, {request: req, response: http, data: data, messages: messages}
      end

      # Add a handler of a shape of error (done when the code of the API is loaded)
      # @param name    [String]  Name of the handler (unique): a client names the handlers of its product (`Rest::Client.new(errors:)`)
      # @param generic [Boolean] `true` for a shape of error of several products: tried for all APIs, after the handlers of the product
      # @yieldparam context [Hash] `request`, `response`, `data` (parsed body)
      # @yieldreturn [Hash, nil] Error found, `nil` if the response is not of this shape:
      #   `messages` [Array<String>] (empty strings are ignored), `code` (code of error of the product, optional), `details` [Hash] (other fields, optional)
      def add_handler(name, generic: false, &block)
        Aspera.assert(block)
        Aspera.assert(!@product_handlers.key?(name) && @error_handlers.none? { |h| h[:name].eql?(name) }) { "error handler already added: #{name}" }
        handler = {name: name, block: block}
        if generic
          @error_handlers.push(handler)
        else
          @product_handlers[name] = handler
        end
        nil
      end

      # Check the names of handlers given to a REST client (`Rest::Client.new(errors:)`, `call(errors:)`),
      # so that a wrong name is refused when the client is created, not when an error is analyzed
      # @param names [Array<String>] Names of handlers of a product
      # @raise [ArgumentError] if one is not added
      def assert_handlers(names)
        unknown = names - @product_handlers.keys
        raise ArgumentError, "no error handler named: #{unknown.join(', ')}" unless unknown.empty?
      end

      # Add a handler of an error message in a JSON object
      # Its code is the field `code` of the object containing the message, and its details the other string and integer fields
      # @param name    [String]      Name of the handler (for logs)
      # @param path    [Array]       Path of the message in the response
      # @param code    [String, nil] Key of the code of error, in the object containing the message
      # @param always  [Boolean]     `true` to find the error even if the response code is 2XX
      # @param generic [Boolean]     See `add_handler`
      def add_simple_handler(name:, path:, code: 'code', always: false, generic: false)
        path = path.dup.freeze
        add_handler(name, generic: generic) do |context|
          data = context[:data]
          next unless data.is_a?(Hash) && (always || !self.class.success?(context))
          # dig and find hash containing error message
          error_struct = path.length.eql?(1) ? data : data.dig(*path[0..-2])
          next unless error_struct.is_a?(Hash) && error_struct[path.last].is_a?(String)
          {messages: [error_struct[path.last]], code: error_struct[code], details: self.class.details(error_struct, [path.last, code])}
        end
      end

      private

      # Try the handlers in order: the first one that returns at least one message gives the error.
      # A handler that raises an exception is logged and skipped
      # @param context  [Hash]        Context given to handlers
      # @param handlers [Array<Hash>] Handlers to try, in order
      # @return [Array] Name of the handler and error found, or `nil`
      def find_error(context, handlers)
        handlers.each do |handler|
          error = handler[:block].call(context)
          next if error.nil?
          Aspera.assert_type(error, Hash) { "error of handler #{handler[:name]}" }
          error = error.merge(messages: Array(error[:messages]).map(&:to_s).reject(&:empty?))
          return [handler[:name], error] unless error[:messages].empty?
        rescue StandardError => e
          Log.log.error { "ERROR in handler #{handler[:name]}:\n#{e.message}\n#{e.backtrace}" }
        end
        nil
      end

      # Format the error found by a handler: the code of error follows the first message unless it is the HTTP code,
      # a detail with the same value as a message is not repeated
      # @param error [Hash]              Error found by a handler
      # @param http  [Net::HTTPResponse] the raw HTTP response
      # @return [Array<String>] Lines of the message of the error: messages (with code of error), then details
      def error_lines(error, http)
        lines = error[:messages].dup
        code = error[:code].to_s
        lines[0] = "#{lines[0]} (#{code})" unless code.empty? || code.eql?(http.code)
        error[:details]&.each do |key, value|
          lines.push("#{key}: #{value}") unless error[:messages].include?(value.to_s)
        end
        lines
      end

      # Last line of the message of an error found by its HTTP code or by the type of its content.
      # The query is not given: it can contain credentials. The port is given only if not the default one
      # @param req  [Net::HTTPRequest]  the HTTP request
      # @param http [Net::HTTPResponse] the raw HTTP response
      # @return [String] Method, URL without query and HTTP status, e.g. `GET https://example.com/api/v1/users: 404 Not Found`
      def status_line(req, http)
        uri = req.uri
        url =
          if uri.nil?
            # Request created with a path
            "#{req['host']}#{req.path.split('?', 2).first}"
          else
            port = ":#{uri.port}" unless uri.port.nil? || uri.port.eql?(uri.default_port)
            "#{uri.scheme}://#{uri.host}#{port}#{uri.path}"
          end
        "#{req.method} #{url}: #{http.code} #{http.message}".strip
      end

      # Message of an error with a code other than 2XX that no handler recognizes: the body can give its cause.
      # Truncated to `BODY_EXCERPT_MAX` characters
      # @param data [Object]            the parsed response body
      # @param http [Net::HTTPResponse] the raw HTTP response
      # @return [String, nil] Excerpt of the body on one line, secrets hidden, `nil` if it has no text
      def body_excerpt(data, http)
        text = body_text(data, http)
        return if text.nil?
        text = text.gsub(/\s+/, ' ').strip
        return if text.empty?
        text.length > BODY_EXCERPT_MAX ? "#{text[0, BODY_EXCERPT_MAX]}..." : text
      end

      # Convert the body to text: an object in JSON, a text as is, only the title of an HTML page (the rest is markup).
      # A binary body or one not in UTF-8 has no text
      # @param data [Object]            the parsed response body
      # @param http [Net::HTTPResponse] the raw HTTP response
      # @return [String, nil] Text of the body, secrets hidden: JSON, text, or title of an HTML page unless it is the HTTP status
      def body_text(data, http)
        case data
        when Hash, Array
          JSON.generate(Secret::Hider.instance.hidden_copy(data, serialized: true))
        when String
          text = data.dup.force_encoding(Encoding::UTF_8)
          return unless text.valid_encoding? && !text.match?(NOT_TEXT)
          if text.match?(HTML_PAGE)
            text = html_title(text)
            return if text.nil? || text.include?(http.code)
          end
          Secret::Hider.instance.hidden_copy(text, serialized: true)
        end
      end

      # Find the title in one pass: a regular expression with repetitions until `</title>` is polynomial on a long body without it
      # @param page [String] HTML page
      # @return [String, nil] Title of the page, `nil` if it has none
      def html_title(page)
        start = page.index(/<title/i)
        start = page.index('>', start) unless start.nil?
        return if start.nil?
        stop = page.index(%r{</title>}i, start)
        page[(start + 1)...stop] unless stop.nil?
      end

      # A server in Ruby (e.g. Orchestrator) can return the backtrace of the exception: in debug log only
      # @param message [String] Message of error
      # @return [String] Message without the lines of a backtrace
      def without_backtrace(message)
        return message unless message.match?(BACKTRACE_LINE)
        Log.log.debug { "Error with backtrace: #{message}" }
        message.lines.grep_v(BACKTRACE_LINE).join.strip
      end

      # Log the error for further analysis (file must exist to activate)
      # @param name     [String, nil]   Name of the handler that found the error
      # @param context  [Hash]          Context given to handlers
      # @param messages [Array<String>] Lines of the message of the error
      def log_error(name, context, messages)
        return if @log_file.nil? || !File.exist?(@log_file)
        File.open(@log_file, 'a+') do |f|
          f.write("\n=#{name}=====\n#{context[:request].method} #{context[:request].path}\n#{context[:response].code}\n" \
            "#{JSON.generate(context[:data])}\n#{messages.join("\n")}")
        end
      end
    end
  end
end
