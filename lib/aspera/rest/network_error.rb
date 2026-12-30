# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'net/http'
require 'openssl'
require 'socket'
require 'timeout'

module Aspera
  module Rest
    # Errors of the network raised by a call to a server: classes of Ruby, for `rescue *NetworkError::...`.
    # An answer of the server, also with an error, is not one of them (see `CallError`).
    module NetworkError
      # The server got nothing: name not found, connection not open
      NOT_SENT = [
        SocketError, Net::OpenTimeout,
        Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::EHOSTDOWN, Errno::ENETUNREACH, Errno::ENETDOWN
      ].freeze
      # Name resolution, connection and timeout: only errors that nothing else than the network gives (not `EPIPE`: also the output of a command)
      CONNECTION = [*NOT_SENT, Net::ReadTimeout, Net::WriteTimeout, Errno::ECONNRESET, Errno::ECONNABORTED, Errno::ETIMEDOUT].freeze
      # Any error of a call to a server: to rescue only around such a call, as it includes those of files
      ALL = [SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse].freeze
      # Line of the backtrace in the library `net/http`, with the name of the method
      HTTP_FRAME = %r{/net/http\.rb:\d+:in [`'](?:.*[#.])?(?<method>\w+)'}
      # Method of `Net::HTTP` that opens the connection and the TLS session, before the request is sent
      HTTP_CONNECT = 'connect'
      private_constant :HTTP_FRAME, :HTTP_CONNECT

      class << self
        # @param error [Exception] One of `ALL`
        # @return [Boolean] `false` if the request was surely not sent. `true`: the server may have executed it.
        def maybe_sent?(error)
          return false if NOT_SENT.any? { |type| error.is_a?(type) }
          !connecting?(error)
        end

        private

        # The class and the message of an error while the TLS session is opened depend on the system and on the Ruby engine,
        # e.g. `SSLError` or `ECONNRESET`: the place where it was raised does not.
        # `Net::HTTP` does not send a request again (`max_retries` is 0, see `Rest::Util`), so nothing was sent before.
        # @return [Boolean] `true` if the error was raised while the connection was opened
        def connecting?(error)
          frame = error.backtrace&.lazy&.filter_map { |line| HTTP_FRAME.match(line) }&.first
          !frame.nil? && frame[:method].eql?(HTTP_CONNECT)
        end
      end
    end
  end
end
