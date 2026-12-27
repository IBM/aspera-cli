# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../assert'
require_relative '../transfer/error'
require_relative 'status'
require_relative '../transfer/result'
module Aspera
  module Agent
    # Base class for transfer agents
    # Transfer agents provide methods:
    # - `start_transfer`                 : take a transfer spec and start a transfer asynchronously
    # - `wait_for_transfers_completion`  : waits for all transfer sessions to finish, returns the status of each: `:success`, or the exception (may also raise it)
    # - `notify_progress`                : called back by transfer agent to notify transfer progress
    # - `api_url`                        : (optional) URL that receives the transfer spec, when it is not as is in the parameters, e.g. a local application found by the agent
    # - `self.transfer_status`           : (optional) re-query a previously started transfer by id
    # - `self.transfer_cancel`           : (optional) stop a previously started transfer by id
    # Every agent receives the same base options (see `initialize`): plain values and callable objects (Proc), never objects of the CLI.
    # Each agent uses those it needs.
    class Base
      # Interval between two requests of status, in seconds
      POLL_INTERVAL_SEC = 1

      class << self
        # Re-query the status of a transfer that was started asynchronously.
        # Override in agents that support live status queries (desktop, node, connect, transferd).
        # @param transfer_id  [String] opaque id returned by start_transfer
        # @param agent_params [Hash]   connection parameters stored at submission time
        # @return [Hash, nil] status hash with at least 'status' key, or nil if not supported
        def transfer_status(_transfer_id, _agent_params)
          nil
        end

        # Stop a transfer that was started asynchronously.
        # Override in agents that support it (transferd).
        # @param transfer_id  [String] opaque id returned by start_transfer
        # @param agent_params [Hash]   connection parameters stored at submission time
        # @return [Boolean, nil] `true` if stopped, `nil` if not supported
        # @raise [Transfer::Error] The agent refused to stop the transfer
        def transfer_cancel(_transfer_id, _agent_params)
          nil
        end

        # Most restrictive security level (see `Cli::Security`) at which this agent may be used, given its parameters.
        # An agent that runs on the local host (executes a local program, reads or writes local files, starts a local daemon)
        # returns `:medium`, so that it is refused at level `high`: at `high`, transfers use a remote agent that the user controls.
        # An agent that only talks to a remote system (e.g. `node`, or `transferd` attached to a remote daemon) returns `nil` (any level).
        # @param options [Hash] parameters passed to the agent constructor (keys as symbols)
        # @return [Symbol, nil] `nil`, `:low`, `:medium` or `:high`
        def required_security_level(options)
          nil
        end

        # URL of the server that receives the transfer spec, with its secrets, given by the parameters of the agent (e.g. the Node API of agent `node`),
        # see `Plugins::Xfer::Commands::TransferCredentials.check_agent_url`.
        # @param options [Hash] parameters passed to the agent constructor (keys as symbols)
        # @return [String, nil] Parameter `url`, `nil` if not given (e.g. a local program, or a server given by the application)
        def transfer_spec_url(options)
          options[:url]
        end
      end

      # Where the files of the transfer are: sources read (direction `send`) and destination written (direction `receive`).
      # Override in agents whose files are on a remote system (node, remote daemon of transferd): the paths are then not local paths.
      # @return [Boolean] `true` if the files are on the local system: restrictions on local reads and writes apply (see `Cli::Security`)
      def local_files?
        true
      end

      # Wait for all sessions to terminate and return a typed Transfer::Result.
      # A failure is always given as a result, whether the agent returns the exception or raises it:
      # a command that executes several transfers goes on with the next one, with any agent.
      # Notifies the end of transfer to the progress bar (agents do not).
      # @return [Transfer::Result::Success, Transfer::Result::Error]
      def wait_for_completion
        success = false
        statuses =
          begin
            wait_for_transfers_completion
          rescue StandardError => e
            [e]
          end
        Aspera.assert_type(statuses, Array)
        Aspera.assert(statuses.none? { |i| !i.eql?(:success) && !i.is_a?(StandardError) }) { "bad statuses content: #{statuses}" }
        errors = statuses.reject { |i| i.eql?(:success) }
        success = errors.empty?
        return success ? Transfer::Result.success : Transfer::Result.error(errors.first)
      ensure
        # Also when interrupted (Ctrl-C)
        notify_progress(:end, info: success)
      end

      # Return the job_id of the last transfer submitted by this agent.
      # In-process agents (direct, httpgw) override this to expose their internal job id.
      # Remote-daemon agents do not need to override it: TransferAgent generates a UUID itself.
      # @return [String, nil]
      def last_job_id
        nil
      end

      # Identifier of the last transfer started, for class methods `transfer_status` and `transfer_cancel`.
      # In-process agents (direct, httpgw): the job id (`last_job_id`).
      # @return [String, nil] `nil` if no transfer was started
      attr_reader :transfer_id

      # Connection details resolved when the agent runs (e.g. the port of a daemon started by the agent),
      # added to the agent parameters given to `transfer_status` and `transfer_cancel`.
      # @return [Hash] JSON-compatible values, String keys
      def async_params
        {}
      end

      # @return [Boolean] `true` if transfers run in this process (threads): their status is known only while it runs
      def in_process?
        false
      end

      private

      Aspera.require_method!(:start_transfer)
      Aspera.require_method!(:wait_for_transfers_completion)
      # method `shutdown` is optional
      def shutdown
        nil
      end

      attr_reader :config_dir, :check_ignore_cb, :trusted_certs, :url_provider

      # Base transfer agent object.
      # Base options: given to every agent by the application, each agent uses those it needs.
      # @param progress         [#event, nil]          Receives progress events: `event(type, session_id:, info:)`
      # @param progress_default [Boolean]              `true` if `progress` is a default choice, not requested by the user: an agent that displays its own progress does not use it
      # @param config_dir       [String, nil]          Configuration folder of the application
      # @param check_ignore_cb  [Proc, nil]            Called with host and port: `true` if the certificate of that server is not checked
      # @param trusted_certs    [Array<String>, nil]   Files of trusted certificates
      # @param preset_lookup    [Proc, nil]            Called with a plugin name (Symbol): values of the default preset of that plugin (Hash)
      # @param url_provider     [Proc, nil]            Returns the URL of the server of the agent given by the application (e.g. HTTP Gateway of AoC)
      def initialize(
        progress:         nil,
        progress_default: false,
        config_dir:       nil,
        check_ignore_cb:  nil,
        trusted_certs:    nil,
        preset_lookup:    nil,
        url_provider:     nil
      )
        @progress = progress
        @progress_default = progress_default
        @config_dir = config_dir
        @check_ignore_cb = check_ignore_cb
        @trusted_certs = trusted_certs
        @preset_lookup = preset_lookup
        @url_provider = url_provider
      end

      def notify_progress(*pos_args, **kw_args)
        @progress&.event(*pos_args, **kw_args)
      end

      # Request the status of the transfer until it is terminated, and notify the progress
      # @yieldreturn [Status] Current status
      # @return [Array(Symbol), Array(StandardError)] As `wait_for_transfers_completion`
      def poll_until_done
        sleep(POLL_INTERVAL_SEC) until track(yield)
        [:success]
      rescue StandardError => e
        [e]
      end

      # Convert the successive statuses of the transfer (`transfer_id`) to progress events
      # @param status [Status] Current status
      # @return [Boolean] `true` if the transfer is completed
      # @raise [Transfer::Error] The transfer failed, was cancelled, or its status is unknown
      def track(status)
        @tracked = {id: @transfer_id} if @tracked.nil? || !@tracked[:id].eql?(@transfer_id)
        case status.state
        when :waiting
          notify_progress(:sessions_init, info: status.message)
        when :running
          notify_progress(:session_start, session_id: @transfer_id) unless @tracked[:started]
          @tracked[:started] = true
          notify_progress(:sessions_init, info: status.message) if status.message
          if @tracked[:expected].nil? && status.expected
            @tracked[:expected] = status.expected
            notify_progress(:session_size, session_id: @transfer_id, info: status.expected)
          end
          notify_progress(:transfer, session_id: @transfer_id, info: status.transferred)
        when :completed
          # The last status received while it was running may be before the end
          notify_progress(:transfer, session_id: @transfer_id, info: @tracked[:expected]) if @tracked[:expected]
          notify_progress(:session_end, session_id: @transfer_id)
        when :failed, :cancelled, :unknown
          notify_progress(:session_end, session_id: @transfer_id)
          raise Transfer::Error, status.message.to_s
        else Aspera.error_unexpected_value(status.state)
        end
        status.state.eql?(:completed)
      end

      # The agent displays its own progress: no notification to `progress` if it is a default choice
      def own_progress_display
        @progress = nil if @progress_default
      end

      # @param plugin [Symbol] Plugin name
      # @return [Hash, nil] Values of the default preset of the plugin (String keys), `nil` if no preset lookup was given
      def preset_values(plugin)
        @preset_lookup&.call(plugin)
      end
    end
  end
end
