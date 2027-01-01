# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'net/http'

module Aspera
  module Rest
    # Request with a large body that the server can refuse before it is sent (header `Expect: 100-continue`): an error, e.g. HTTP 401 or 413, is read.
    # Else the server closes the connection while the body is sent, and the error is lost: `Connection reset by peer`.
    # To extend a `Net::HTTPRequest`, in a session with a `continue_timeout`: `Net::HTTP` then calls `wait_for_continue`.
    #
    # Replaces the one of `Net::HTTP`: with TLS 1.3, it takes the session tickets of the server for an answer. If the server ignores this header,
    # it waits for the answer, and the server waits for the body, until the read timeout.
    module ExpectContinue
      # Name of the header
      HEADER = 'Expect'
      # Its value
      VALUE = '100-continue'
      # Seconds to wait for the server: then the body is sent, as some servers ignore this header
      TIMEOUT = 3

      class << self
        # @param request [Net::HTTPRequest] Request with this header
        # @return [void]
        def extended(request)
          super
          # After a refusal, the server may still expect the body: the connection cannot be used for another request
          request['Connection'] = 'close'
        end
      end

      private

      # Called by `Net::HTTP` between the headers and the body
      # @param socket   [Net::BufferedIO] Connection
      # @param _version [String]          Version of HTTP
      # @return [void]
      # @throw [:response] Final answer: the body is not sent
      def wait_for_continue(socket, _version)
        return unless answered?(socket)
        response = Net::HTTPResponse.read_new(socket)
        return if response.is_a?(Net::HTTPInformation)
        response.decode_content = decode_content
        throw(:response, response)
      end

      # @param socket [Net::BufferedIO] Connection
      # @return [Boolean] `true` if the server sent something: it is then in the buffer of the connection
      def answered?(socket)
        read_timeout = socket.read_timeout
        socket.read_timeout = socket.continue_timeout
        socket.__send__(:rbuf_fill)
        true
      rescue Net::ReadTimeout
        false
      ensure
        socket.read_timeout = read_timeout
      end
    end
  end
end
