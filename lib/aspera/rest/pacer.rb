# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require 'singleton'

module Aspera
  module Rest
    # Pace of the requests to a host, shared by all the objects `Client` of the process (see `Client.new(pace:)`):
    # a server limits the rate of a client, not of an object, and a caller may create a `Client` for each call.
    #
    # @!method self.instance
    #   Returns the singleton instance of Pacer
    #   @return [Pacer] the singleton instance
    class Pacer
      include Singleton

      # Wait until a request to the host can start: at least `pace` seconds after the start of the previous one (one at a time, no burst).
      # Other hosts are not delayed: the wait is out of the lock.
      # @param host [String] Host of the request
      # @param pace [Numeric] Minimum seconds between the starts of two requests to the host
      # @return [void]
      def wait(host, pace)
        delay = @mutex.synchronize do
          now = clock
          start = [@next_start.fetch(host, now), now].max
          @next_start[host] = start + pace
          start - now
        end
        return unless delay.positive?
        Log.log.debug { "pace: wait #{delay.round(2)}s for #{host}" }
        sleep(delay)
      end

      private

      def initialize
        @mutex = Mutex.new
        # Earliest start of the next request, by host (monotonic clock)
        @next_start = {}
      end

      # @return [Float] Seconds of the monotonic clock
      def clock = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
    end
  end
end
