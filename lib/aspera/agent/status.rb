# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'time'
require_relative '../assert'

module Aspera
  module Agent
    # Status of a transfer given by a remote system or a local application, in the terms common to all agents.
    # Each agent converts the status of its API to this one: it is then used to wait for the end of the transfer
    # (`Agent::Base#track`), and to give the status of an asynchronous transfer (`to_async`).
    class Status
      # States after which a transfer does not change
      FINAL_STATES = %i[completed failed cancelled].freeze
      # `waiting`: no data transferred now (e.g. queued, paused). `unknown`: value that the agent does not know
      STATES = (%i[waiting running unknown] + FINAL_STATES).freeze

      class << self
        # Status given by an Aspera application of the desktop (Connect, Aspera for Desktop): both have the same fields
        # @param transfer [Hash] With `status`, `bytes_written`, `bytes_expected`, `error_desc`
        # @return [Status]
        def from_client_app(transfer)
          status, error = transfer.values_at('status', 'error_desc')
          state, message =
            case status
            # `willretry`: a session failed, the application starts it again. `paused`: by the user, who can resume it
            when 'initiating', 'queued', 'willretry', 'paused' then [:waiting, status]
            when 'running'   then [:running, nil]
            when 'completed' then [:completed, nil]
            when 'failed'    then [:failed, error]
            when 'cancelled' then [:cancelled, 'Transfer cancelled by user']
            else                  [:unknown, "unknown status: #{status}: #{error}"]
            end
          new(state, transferred: transfer['bytes_written'], expected: transfer['bytes_expected'], message: message)
        end
      end

      # @return [Symbol] One of `STATES`
      attr_reader :state
      # @return [Integer] Bytes transferred
      attr_reader :transferred
      # @return [Integer, nil] Size of the transfer, `nil` if not known (yet)
      attr_reader :expected
      # @return [String, nil] Status to display (`waiting`, `running`), or error (`failed`, `cancelled`, `unknown`)
      attr_reader :message
      # @return [String, nil] Error of the server only, without the text added in `message`
      attr_reader :error

      # @param state       [Symbol]       One of `STATES`
      # @param transferred [Integer, nil] Bytes transferred
      # @param expected    [Integer, nil] Size of the transfer: `nil` or 0 if not known
      # @param message     [String, nil]  See `message`
      # @param error       [String, nil]  See `error`, default: `message`
      def initialize(state, transferred: nil, expected: nil, message: nil, error: message)
        Aspera.assert_values(state, STATES) { 'state of transfer' }
        @state = state
        @transferred = transferred.to_i
        @expected = expected.to_i.positive? ? expected.to_i : nil
        @message = message
        @error = error
      end

      # @return [Boolean] `true` if the transfer is terminated
      def final? = FINAL_STATES.include?(@state)

      # @return [Hash{String => Object}] Status of an asynchronous transfer: `status`, `bytes_transferred`, and if terminated: `ended_at`, `error`
      def to_async
        result = {'bytes_transferred' => @transferred, 'status' => final? ? @state.to_s : 'running'}
        result['ended_at'] = Time.now.utc.iso8601 if final?
        result['error'] = @error.to_s if @state.eql?(:failed)
        result
      end
    end
  end
end
