# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require_relative 'call_error'

module Aspera
  module Rest
    # Reads the status of an operation executed by a server (e.g. a transfer), again and again until it ends.
    # The operation goes on when its status cannot be read for a short time, e.g. while the network is down: this is not its failure.
    class PollReader
      # Time during which the status may be unavailable, in seconds
      MAX_UNAVAILABLE_SEC = 600
      # Same, when the server refuses the request (HTTP 4xx, but not 408 and 429, e.g. token expired, or operation unknown): it is not expected to accept it later
      MAX_REFUSED_SEC = 30

      # @param label           [String]  Operation, for logs
      # @param started         [Boolean] `true`: the operation is known to run. `false`: an error of the first read is raised (e.g. wrong identifier or URL)
      # @param max_refused_sec [Integer] See `MAX_REFUSED_SEC`, `0`: a refusal is raised
      def initialize(label, started: true, max_refused_sec: MAX_REFUSED_SEC)
        @label = label
        @started = started
        @max_refused_sec = max_refused_sec
        @unavailable_since = nil
      end

      # @yieldreturn [Object] Status read from the server, not `nil`
      # @return [Object, nil] Status, or `nil` if it is not available for now: read it again later
      # @raise [StandardError] Error of the block: the status is not available for too long
      def read
        result = yield
        @started = true
        @unavailable_since = nil
        result
      rescue StandardError => e
        raise unless @started
        now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
        @unavailable_since ||= now
        raise if now - @unavailable_since >= (refused?(e) ? @max_refused_sec : MAX_UNAVAILABLE_SEC)
        Log.log.warn { "Status of #{@label} not available: #{e.message}" }
        nil
      end

      private

      # @return [Boolean] `true` if the server answered that it does not accept the request
      def refused?(error)
        error.is_a?(CallError) && error.response&.code.to_s.match?(/\A4(?!08|29)/)
      end
    end
  end
end
