# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  module Rest
    # raised on error after REST call
    class CallError < StandardError
      # @return [Hash] What the error was created with, see `initialize`
      attr_reader :context

      def request
        @context[:request]
      end

      def response
        @context[:response]
      end

      def data
        @context[:data]
      end

      # @return [String, Integer, nil] Code of error of the product (not the HTTP code), e.g. `invalid_grant`, `BXNIM0408E`
      def error_code
        @context[:code]
      end

      # @return [Hash] Other fields of the error in the response, e.g. `internal_message`, `request_id`
      def details
        @context[:details] || {}
      end

      # @param context [Hash, String] Message, or `messages` (lines of the message), and optional `request`, `response`, `data`, `code`, `details`
      def initialize(context)
        context = {messages: [context]} if context.is_a?(String)
        @context = context
        super(@context[:messages].join("\n"))
      end
    end
  end
end
