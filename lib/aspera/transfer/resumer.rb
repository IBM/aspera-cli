# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require_relative '../assert'
require_relative 'error'

module Aspera
  module Transfer
    # Implements a simple resume policy
    class Resumer
      # @param iter_max      [Integer] Maximum number of retries after the first execution
      # @param sleep_initial [Integer] Initial wait to re-execute
      # @param sleep_factor  [Integer] Multiplier
      # @param sleep_max     [Integer] Maximum wait between retries
      def initialize(
        iter_max: 7,
        sleep_initial: 2,
        sleep_factor:  2,
        sleep_max:     60
      )
        Aspera.assert_type(iter_max, Integer) { 'iter_max' }
        @iter_max = iter_max
        Aspera.assert_type(sleep_initial, Integer) { 'sleep_initial' }
        @sleep_initial = sleep_initial
        Aspera.assert_type(sleep_factor, Integer) { 'sleep_factor' }
        @sleep_factor = sleep_factor
        Aspera.assert_type(sleep_max, Integer) { 'sleep_max' }
        @sleep_max = sleep_max
      end

      # Calls block a number of times (resumes) until success or limit reached
      # This is re-entrant, one resumer can handle multiple transfers in //
      #
      # @yieldreturn [void] Executes the transfer operation
      def execute_with_resume
        Aspera.assert(block_given?, 'block required for execute_with_resume')
        # maximum of retry
        remaining_resumes = @iter_max
        sleep_seconds = @sleep_initial
        Log.log.debug { "retries=#{remaining_resumes}" }
        # try to send the file until ascp is successful
        loop do
          Log.log.debug('Starting task execution')
          begin
            # Call provided block: execute transfer
            yield
            # Exit retry loop if success
            break
          rescue Error => e
            Log.log.debug { "Retryable ? #{e.retryable?}" }
            # do not retry non-retryable: the caller shows the error
            raise unless e.retryable?
            Log.log.warn { "An error occurred during task: #{e.message}" }
            # exit if we exceed the max number of retry
            Aspera.assert(remaining_resumes > 0, type: Error) { "Maximum number of retry reached: #{@iter_max}" }
          end

          # take this retry in account
          remaining_resumes -= 1
          Log.log.warn { "Resuming in #{sleep_seconds} seconds (retry left:#{remaining_resumes})" }

          # wait a bit before retrying, maybe network condition will be better
          sleep(sleep_seconds)

          # increase retry period
          sleep_seconds *= @sleep_factor
          # cap value
          sleep_seconds = @sleep_max if sleep_seconds > @sleep_max
        end
      end
    end
  end
end
