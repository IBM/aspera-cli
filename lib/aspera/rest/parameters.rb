# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'singleton'
require_relative '../assert'

module Aspera
  module Rest
    # Global settings for Rest::Client
    # For example to remove certificate verification globally:
    # `Parameters.instance.session_cb = lambda{|http|http.verify_mode=OpenSSL::SSL::VERIFY_NONE}`
    #
    # @!method self.instance
    #   Returns the singleton instance of Parameters
    #   @return [Parameters] the singleton instance
    class Parameters
      include Singleton

      # @return [String] HTTP request header: `User-Agent`
      attr_accessor :user_agent
      # @return [String] Suffix of file being downloaded, removed when download is complete
      attr_accessor :download_partial_suffix
      # @return [Boolean] Retry on any error (network or HTTP)
      attr_accessor :retry_on_error
      # @return [false, Array<String>] Retry on connection timeout (`false`: no), and on read timeout for these HTTP methods, see `#retry_on_timeout=`
      attr_reader :retry_on_timeout
      # @return [Boolean] Retry on HTTP code 503 (service unavailable)
      attr_accessor :retry_on_unavailable
      # @return [Boolean] Retry on HTTP code 429 (too many requests)
      attr_accessor :retry_on_rate_limit
      # @return [Integer] Maximum number of retries on error (first call not included)
      attr_accessor :retry_max
      # @return [Integer] Seconds to wait before retry, unless the server tells (header `Retry-After`)
      attr_accessor :retry_sleep
      # @return [Proc, nil] Called on new HTTP session, with the `Net::HTTP` as argument, e.g. to set timeouts or certificate verification
      attr_accessor :session_cb
      # @return [Proc, nil] Called before anything is sent to a server, by any protocol of the library (also SSH, transfer agents), and before a private key signs a token request,
      #   with `url:` or `host:`, and the parts of the request before serialization: `auth:`, `path:`, `headers:`, `query:`, `body:`,
      #   e.g. to check where secrets go: the request is not sent if it raises an exception
      attr_accessor :egress_cb
      # @return [Proc, nil] Called with the delay in seconds asked by a server (header `Retry-After`) before a request is retried: not retried if it returns `false`
      attr_accessor :retry_delay_cb
      # @return [Object, nil] Progress bar, receives `event` calls during download
      attr_accessor :progress_bar
      # @return [Proc] Called with `(title = nil, action: :spin)` to display progress of long operations (default: no display)
      attr_accessor :spinner_cb

      # A connection timeout is retried for all HTTP methods (the request was not sent).
      # A read timeout (no response) is retried for the given HTTP methods: the server may have processed the request (e.g. created a resource).
      # @param value [Boolean, Array<String>] `true`: methods of `READ_TIMEOUT_METHODS`, `false`: no retry on timeout, or HTTP methods
      def retry_on_timeout=(value)
        @retry_on_timeout =
          case value
          when true then READ_TIMEOUT_METHODS
          when false then false
          when Array then value.map { |method| method.to_s.upcase }.freeze
          else Aspera.error_unexpected_value(value) { 'retry_on_timeout' }
          end
      end

      # HTTP methods retried on read timeout with `retry_on_timeout` set to `true`
      READ_TIMEOUT_METHODS = %w[GET].freeze

      private

      # Set default values
      def initialize
        @user_agent = 'RubyAsperaRest'
        @download_partial_suffix = '.http_partial'
        @retry_on_error = false
        self.retry_on_timeout = true
        @retry_on_unavailable = true
        @retry_on_rate_limit = true
        @retry_max = 1
        @retry_sleep = 4
        @session_cb = nil
        @egress_cb = nil
        @retry_delay_cb = nil
        @progress_bar = nil
        @spinner_cb = ->(_title = nil, action: :spin) {}
      end
    end
  end
end
