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
      # In the message of an error raised while the TLS session is opened
      TLS_OPENING = 'SSL_connect'
      private_constant :TLS_OPENING

      class << self
        # @param error [Exception] One of `ALL`
        # @return [Boolean] `false` if the request was surely not sent. `true`: the server may have executed it.
        def maybe_sent?(error)
          return false if NOT_SENT.any? { |type| error.is_a?(type) }
          !(error.is_a?(OpenSSL::SSL::SSLError) && error.message.include?(TLS_OPENING))
        end
      end
    end
  end
end
