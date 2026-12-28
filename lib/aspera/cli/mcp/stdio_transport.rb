# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'json'
require 'mcp'

module Aspera
  module Cli
    module Mcp
      # Transport `stdio`: the standard input and output of the process are the stream of the protocol, for this transport only.
      # While the server runs, a program started by a command (e.g. `async`), or a library, that writes on the standard output writes on the standard error,
      # and has no standard input. Streams of a command executed in the process: see `Tool::Streams`.
      class StdioTransport < MCP::Server::Transports::StdioTransport
        # Serve the client, until it closes the standard input
        def open
          # Not inherited by the programs started (close on exec)
          @input = STDIN.dup
          @output = STDOUT.dup
          STDIN.reopen(File::NULL)
          STDOUT.reopen(STDERR)
          # Read by the base class
          $stdin = @input
          super
        ensure
          $stdin = STDIN
          {STDIN => @input, STDOUT => @output}.each do |stream, original|
            next if original.nil?
            stream.reopen(original)
            original.close
          end
        end

        # All messages of the server: responses, requests and notifications (also the ones sent while a command is executed)
        # @param message [String, Hash] Message, serialized or not
        # @return [nil]
        def send_response(message)
          @output.puts(message.is_a?(String) ? message : JSON.generate(message))
          @output.flush
          nil
        end
      end
    end
  end
end
