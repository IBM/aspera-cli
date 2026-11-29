# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'call_error'
require_relative '../log'
require_relative '../assert'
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
    # A response with a code other than 2XX is an error even if no handler finds one: its message is the HTTP status.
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
      private_constant :BACKTRACE_LINE, :DETAIL_TYPES

      attr_accessor :log_file

      class << self
        # @param context [Hash] Context given to handlers
        # @return [Boolean] `true` if the HTTP code is 2XX
        def success?(context)
          context[:response].code.start_with?('2')
        end

        # @param hash    [Hash]  Object with the message of an error
        # @param exclude [Array] Keys not to give as details (message, code)
        # @return [Hash] Fields of `hash` that are details of the error: strings and integers
        def details(hash, exclude)
          hash.reject { |k, v| exclude.include?(k) || !DETAIL_TYPES.include?(v.class) }
        end
      end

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
        # add generic information
        messages.push("#{req['host']} #{http.code} #{http.message}") unless self.class.success?(context)
        return if messages.empty?
        messages = messages.map { |message| without_backtrace(message) }
        Log.log.trace1 { "Found error: #{name}: #{messages}" }
        log_error(name, context, messages)
        raise CallError, context.merge(messages: messages, code: error&.[](:code), details: error&.[](:details) || {})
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
