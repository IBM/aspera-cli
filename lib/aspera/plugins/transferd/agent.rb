# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../agent/base'
require_relative '../../bundle_registry'
require_relative '../../log'
require_relative '../../rest/parameters'
require_relative '../../transfer/error'
require_relative '../../transfer/spec'
begin
  require_relative 'api'
rescue LoadError => e
  # The optional gem grpc is not a gem of the bundle: the commands `install`, `list` and `service` work without it
  raise unless e.path.eql?('grpc')
  raise Aspera::BundleRegistry::Unavailable, 'agent transferd requires gem grpc: gem install grpc'
end
require_relative 'client'
require_relative 'product'
require 'json'
require 'uri'

module Aspera
  module Plugins
    module Transferd
      # Transfers with a Transfer Daemon (`transferd`): an external one, or one started here (`Product`).
      # Calls to a running daemon: `Api`.
      class Agent < Aspera::Agent::Base
        # https://github.com/grpc/grpc/blob/master/doc/naming.md
        # https://grpc.io/docs/guides/custom-name-resolution/
        PORT_SEP = ':'
        # port zero means select a random available high port
        AUTO_LOCAL_TCP_PORT = "#{PORT_SEP}0".freeze
        # Seconds to wait for a daemon started here to answer
        START_TIMEOUT_SEC = 10
        # Seconds between two connection attempts to a daemon started here
        START_RETRY_SEC = 0.2

        # Key of `Thread.current`: addresses of the daemon checked by `required_security_level`, used by the agent created next in the same thread
        CHECKED_ADDRESSES = :aspera_transferd_checked_addresses

        private_constant :PORT_SEP, :AUTO_LOCAL_TCP_PORT, :START_TIMEOUT_SEC, :START_RETRY_SEC, :CHECKED_ADDRESSES

        class << self
          # A daemon started here, or attached to on the local host, runs on the local host: refused at level `high` (see `Cli::Security`).
          # A daemon on a remote host is provided and controlled by the user: allowed at any level.
          # Local or remote by the addresses of the host, not by its name (see `Product.local_addresses?`):
          # another form of a local address (`localhost.`, `127.0.0.2`, `0`, own IP) taken as remote would start a local daemon at level `high`.
          # The addresses checked are kept for the agent created next in this thread: it connects to them (see `checked_addresses`).
          # @param options [Hash] agent parameters (`url` is the daemon endpoint, default: a local daemon)
          # @return [Symbol, nil] `:medium` for a local daemon, `nil` (any level) for a remote one
          def required_security_level(options)
            url = options[:url]
            return :medium if url.nil?
            addresses = Product.endpoint_addresses(url)
            Thread.current[CHECKED_ADDRESSES] = {url => addresses}
            Product.local_addresses?(addresses) ? :medium : nil
          end

          # A daemon is started here on a random port (port zero): it is not a server given by the parameters.
          # At any other address, the agent attaches to a daemon that already listens there, even with `start`.
          # @param options [Hash] agent parameters
          # @return [String, nil] Daemon endpoint, `nil` for a daemon started here (default)
          def transfer_spec_url(options)
            options[:url] unless options[:url].eql?(AUTO_LOCAL_TCP_PORT)
          end

          # Addresses of the daemon of `url`: the ones checked by `required_security_level` in this thread (taken once), else resolved now.
          # So the address connected to is the one checked: resolved again, a name could give another address (DNS rebinding).
          # @param url [String] daemon endpoint
          # @return [Array<Addrinfo>] see `Product.endpoint_addresses`
          def checked_addresses(url)
            checked = Thread.current[CHECKED_ADDRESSES]
            Thread.current[CHECKED_ADDRESSES] = nil
            return checked[url] if checked&.key?(url)
            Product.endpoint_addresses(url)
          end

          # Native `ascp` options, as transfer spec parameter `extra_opts` of `transferd`: one option, with its name and value, per element.
          # `transferd` keeps one value per option, adds `key=value` (or only `key` if the value is empty), in any order.
          # @param ascp_args [Array<String>] Options of `ascp`, one per element, e.g. `-l100m`, `--policy=fair`, `-DD`
          # @return [Array<Hash>] `key` and `value` of each option
          # @raise [ParameterError] If an element is not one option, a long option has an empty value, or an option is given twice
          def extra_opts(ascp_args)
            Aspera.assert_array_all(ascp_args, String, type: ParameterError) { 'ascp_args' }
            options = ascp_args.map do |arg|
              Aspera.assert(arg.start_with?('-'), type: ParameterError) { "ascp_args: transferd takes one option per element (e.g. -l100m, --policy=fair), not: #{arg}" }
              key, value = arg.start_with?('--') ? arg.split('=', 2) : [arg, nil]
              Aspera.assert(value.nil? || !value.empty?, type: ParameterError) { "ascp_args: transferd cannot give an empty value: #{arg}" }
              {'key' => key, 'value' => value.to_s}
            end
            duplicates = options.map { |option| option['key'] }.tally.select { |_, count| count > 1 }.keys
            Aspera.assert(duplicates.empty?, type: ParameterError) { "ascp_args: transferd takes an option once: #{duplicates.join(', ')}" }
            options
          end

          # @param stub [Transferd::Api::TransferService::Stub] gRPC client of a daemon
          # @return [Client] Calls to this daemon with plain Ruby arguments
          def wrap_client(stub)
            Client.new(stub)
          end

          # @param name [Symbol] see `Client.empty_message`
          # @return [Google::Protobuf::AbstractMessage] empty gRPC message
          def empty_message(name)
            Client.empty_message(name)
          end

          # Re-query a previously started transfer: see `Api.transfer_status`
          # @param transfer_id  [String] Identifier of transfer, given by the daemon (`transfer_id`)
          # @param agent_params [Hash]   `url`: endpoint of the daemon; optional `timeout`: seconds, `api_key`, `ca_file`
          # @return [Hash] Normalized status
          def transfer_status(transfer_id, agent_params)
            Api.transfer_status(transfer_id, agent_params)
          end

          # Stop a transfer: see `Api.transfer_cancel`
          # @param transfer_id  [String] Identifier of transfer, given by the daemon
          # @param agent_params [Hash]   `url`: endpoint of the daemon; optional `timeout`: seconds, `api_key`, `ca_file`
          # @return [Boolean] `true`: stopped
          # @raise [Aspera::Transfer::Error] The daemon did not stop it: unknown or terminated transfer
          def transfer_cancel(transfer_id, agent_params)
            Api.transfer_cancel(transfer_id, agent_params)
          end
        end

        # Connect to the daemon of `url`, and start it if it does not answer (unless `start` is `false`)
        # @param url   [String]  URL of the transfer manager daemon, e.g. `127.0.0.1:55002`, or only its port (address `127.0.0.1`)
        # @param start [Boolean] If `false`, expect that an external daemon is already running
        # @param stop  [Boolean] If `false`, do not shutdown daemon on exit
        # @param api_key [String, nil] API key of the daemon: of an external daemon with `authentication` enabled, or of the daemon started here (else a random one)
        # @param ca_file [String, nil] Certificate authority (PEM file) of an external daemon with `tls` enabled
        # @param ascp_args            [Array<String>] Native `ascp` options, one per element: transfer spec parameter `extra_opts`
        # @param report_skipped_files [Boolean, nil]  Transfer spec parameter `report_skipped_files`, if not `nil`
        # @param timeout [Numeric, nil] Seconds to wait for the answer of an existing daemon, to the connection, then to the start of a transfer, `nil`: no limit
        # @param base  [Hash]    Base class options
        # @raise [Aspera::Transfer::Error] The daemon started here does not answer within `START_TIMEOUT_SEC`
        # @raise [GRPC::DeadlineExceeded] An existing daemon does not answer within `timeout`
        def initialize(
          url:                  AUTO_LOCAL_TCP_PORT,
          start:                true,
          stop:                 true,
          api_key:              nil,
          ca_file:              nil,
          ascp_args:            [],
          report_skipped_files: nil,
          timeout:              nil,
          **base
        )
          super(**base)
          @transfer_id = nil
          @timeout = timeout
          @url = url
          @stop = stop
          # Parameters of the transfer spec set by options of the agent, checked before the daemon is started
          @spec_parameters = {}
          @spec_parameters['extra_opts'] = self.class.extra_opts(ascp_args) unless ascp_args.empty?
          @spec_parameters['report_skipped_files'] = report_skipped_files unless report_skipped_files.nil?
          is_local_auto_port = url.eql?(AUTO_LOCAL_TCP_PORT)
          Aspera.assert(!(is_local_auto_port && (!@stop || !start)), type: ParameterError) { 'Cannot set options `stop` or `start` to false with port zero' }
          # daemon started here, kept for optional shutdown
          @daemon = nil
          # no address: local address
          @daemon_endpoint = Api.endpoint(url)
          Log.dump(:daemon_endpoint, @daemon_endpoint)
          addresses = self.class.checked_addresses(url)
          # Same decision as `required_security_level`, on the same addresses: a daemon is started only on the local host (level `medium`)
          local = Product.local_addresses?(addresses)
          @local = local
          # A remote daemon is connected to at the address checked, not at its name
          @connect_endpoint = Product.pinned_endpoint(@daemon_endpoint, addresses) unless local
          begin
            connect(api_key, ca_file, deadline: call_deadline)
            Log.log.warn('Attached to existing daemon') if start && @stop
            # `shutdown` is registered with `at_exit` only when the daemon is started here:
            # a long-running process (e.g. Orchestrator) that attaches to an external daemon for each transfer would accumulate them
          rescue GRPC::Unavailable => e
            # if transferd is external: do not start it, or other error
            raise if !start || !e.message.include?('failed to connect')
            # A remote URL is allowed at level `high`: starting a daemon for it would be a local process and listener at `high`
            raise Aspera::Transfer::Error, "No transfer daemon answers on #{@daemon_endpoint}: a daemon is started only on an address of the local host" unless local
            start_daemon(api_key, ca_file, auto_port: is_local_auto_port)
          end
        end

        # A remote daemon reads and writes the files of its own host
        # @return [Boolean] `true` for a daemon on the local host (see `Agent::Base#local_files?`)
        def local_files?
          @local
        end

        # Actual endpoint the daemon is listening on (resolved after connect, e.g. when port 0 was used)
        attr_reader :daemon_endpoint
        # gRPC client of the daemon
        attr_reader :transfer_client

        # @return [Client] Calls to the daemon with plain Ruby arguments
        def client
          @client ||= Client.new(@transfer_client)
        end

        # @return [Hash] `url`: actual endpoint of the daemon, for `transfer_status` and `transfer_cancel` (`transfer_id` is given by the daemon)
        def async_params
          {'url' => @daemon_endpoint}
        end

        # :reek:UnusedParameters token_regenerator
        # @raise [GRPC::DeadlineExceeded] The daemon does not answer within `timeout` (see `initialize`): it may have started the transfer
        def start_transfer(transfer_spec, token_regenerator: nil)
          transfer_spec.merge!(@spec_parameters)
          Aspera::Transfer::Spec.for_agent(transfer_spec, :transferd)
          # Not for the daemon started here: its address is not in the parameters
          Rest::Parameters.instance.egress_cb&.call(url: @url, body: transfer_spec) if @daemon.nil?
          # create a transfer request
          transfer_request = ::Transferd::Api::TransferRequest.new(
            transferType: ::Transferd::Api::TransferType::FILE_REGULAR, # transfer type (file/stream)
            config: ::Transferd::Api::TransferConfig.new, # transfer configuration
            transferSpec: transfer_spec.to_json
          ) # transfer definition
          # send start transfer request to the transfer manager daemon
          start_response = @transfer_client.start_transfer(transfer_request, deadline: call_deadline)
          # The daemon repeats the transfer spec before the reason (`'<JSON>': <reason>`): not in the message, it has the token or the password
          Aspera.assert(!start_response.status.eql?(:FAILED), type: Aspera::Transfer::Error) { start_response.error.description.sub(/\A'\{.*\}': /m, '') }
          Log.log.debug { "start transfer response #{start_response}" }
          @transfer_id = start_response.transferId
          Log.log.debug { "transfer started with id #{@transfer_id}" }
        end

        def wait_for_transfers_completion
          @transfer_client.monitor_transfers(::Transferd::Api::RegistrationRequest.new(transferId: [@transfer_id])) do |response|
            Log.dump(:response, response.to_h)
            return [:success] if track(progress_status(response))
          end
          raise Aspera::Transfer::Error, 'The transfer daemon stopped sending the status of the transfer before its end'
        end

        def shutdown
          @daemon&.stop if @stop
        end

        private

        # @return [Time, nil] Time limit of a call made now, `nil`: none
        def call_deadline
          Time.now + @timeout unless @timeout.nil?
        end

        # @param response [Transferd::Api::TransferResponse] Message of the daemon
        # @return [Aspera::Agent::Status]
        def progress_status(response)
          state, message =
            case response.status
            when :RUNNING           then [:running, nil]
            when :COMPLETED         then [:completed, nil]
            when :FAILED, :CANCELED then [response.status.eql?(:FAILED) ? :failed : :cancelled, end_reason(response)]
            else                         [:waiting, response.status.to_s.downcase]
            end
          Aspera::Agent::Status.new(state, transferred: response.transferInfo&.bytesTransferred, expected: response.sessionInfo&.preTransferBytes, message: message)
        end

        # The message is the one of the last event: without description if this event is not an error, e.g. the end of the last session when another one failed
        # @param response [Transferd::Api::TransferResponse] Last message of a transfer that failed or was cancelled
        # @return [String] Reason, else the status
        def end_reason(response)
          [JSON.parse(response.message)['Description'], response.transferInfo&.errorDescription, "transfer #{response.status.to_s.downcase}"].map { |text| text.to_s.strip }.find { |text| !text.empty? }
        end

        # Create the client of the daemon of `@daemon_endpoint`, and get its information: the actual connection
        # @param api_key  [String, nil] API key of the daemon
        # @param ca_file  [String, nil] Certificate authority (PEM file) of the daemon
        # @param deadline [Time, nil]   Time limit of the call, `nil`: none
        # @raise [GRPC::BadStatus] The daemon does not answer
        def connect(api_key, ca_file, deadline: nil)
          # Create stub: API key of the daemon (given, or the one of the daemon started here)
          @transfer_client = Api.create_client(@daemon_endpoint, api_key: api_key, ca_file: ca_file, address: @connect_endpoint)
          get_info_response = @transfer_client.get_info(::Transferd::Api::InstanceInfoRequest.new, deadline: deadline)
          Log.log.debug { "Daemon info: #{get_info_response}" }
        end

        # Start a daemon on `@daemon_endpoint`, then connect to it: it may need some time before it listens (e.g. first start of its executable)
        # @param api_key   [String, nil] API key given by the user (see `Product.daemon_api_key`)
        # @param ca_file   [String, nil] Certificate authority (PEM file) of the daemon
        # @param auto_port [Boolean]     `true` if started with port zero: the port is read from its port file or its log (see `Product#listen_port`)
        # @raise [Aspera::Transfer::Error] The daemon does not answer within `START_TIMEOUT_SEC`
        def start_daemon(api_key, ca_file, auto_port:)
          # Expected: no daemon runs for the first transfer (default `:0`), or the one of the given URL is to be started (`start`)
          Log.log.info('no daemon present, starting daemon...')
          # transferd only supports local ip and port
          daemon_uri = URI.parse("ipv4://#{@daemon_endpoint}")
          Aspera.assert(!daemon_uri.host.to_s.empty? && !daemon_uri.port.nil?, type: ParameterError) { "Invalid address of daemon: #{@daemon_endpoint}, expecting <ADDRESS>:<PORT> or :<PORT>" }
          # Files of a daemon left running: in the configuration folder, so that `transferd stop` finds them
          folder = Product.left_running_folder(config_dir, @daemon_endpoint) unless @stop || config_dir.nil?
          @daemon = Product.new(address: daemon_uri.host, port: daemon_uri.port, api_key: api_key, stop: @stop, folder: folder)
          at_exit { shutdown }
          deadline = Time.now + START_TIMEOUT_SEC
          # Only a daemon that does not listen yet is waited for: other errors (e.g. several port files) fail at once
          loop do
            # Port written once it listens, in its port file or its log (if auto high port was requested)
            port = @daemon.listen_port if auto_port
            if auto_port && port.nil?
              reason = 'port not found in its port file or log'
            else
              @daemon_endpoint = Api.endpoint("#{PORT_SEP}#{port}") if auto_port
              begin
                # API key of the daemon started here
                connect(@daemon.api_key, ca_file, deadline: deadline)
                return
              rescue GRPC::Unavailable, GRPC::DeadlineExceeded => e
                reason = "#{e.class.name.split('::').last}: #{e.details}"
              end
            end
            if Time.now >= deadline
              # Its logs are given in the error: not deleted when it is stopped
              @daemon.keep_logs = true
              raise Aspera::Transfer::Error,
                "Transfer daemon started with PID #{@daemon.pid} does not answer on #{@daemon_endpoint} after #{START_TIMEOUT_SEC} seconds (#{reason}). " \
                  "Check files: #{@daemon.log_files.join(' and ')}"
            end
            Log.log.debug { "Daemon does not answer yet: #{reason}" }
            sleep(START_RETRY_SEC)
          end
        end
      end
    end
  end
end
