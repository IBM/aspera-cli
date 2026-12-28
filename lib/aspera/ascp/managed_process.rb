# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'installation'
require_relative 'management'
require_relative '../environment'
require_relative '../transfer/error'
require_relative '../log'
require_relative '../assert'
require 'socket'
require 'English'

module Aspera
  module Ascp
    # Runs a program of the Aspera SDK (`ascp`, `async`) with its management port: events are given to a block, commands can be sent.
    # One object for one execution.
    class ManagedProcess
      # Default maximum time for the program to connect to the management port
      SPAWN_TIMEOUT_SEC = 2
      # The program is started locally, so listen local
      LISTEN_LOCAL_ADDRESS = '127.0.0.1'
      # 0 means: use any available port
      SELECT_AVAILABLE_PORT = 0
      private_constant :LISTEN_LOCAL_ADDRESS, :SELECT_AVAILABLE_PORT

      # @param exec_spec         [ExecSpec] Executable, environment variables and arguments
      # @param monitor           [Boolean]  Set to `false` to eliminate management port: no event, no command
      # @param spawn_timeout_sec [Numeric]  Maximum time for the program to connect to the management port
      def initialize(exec_spec, monitor: true, spawn_timeout_sec: SPAWN_TIMEOUT_SEC)
        @exec_spec = exec_spec
        @monitor = monitor
        @spawn_timeout_sec = spawn_timeout_sec
        # Management port, while it is connected
        @io = nil
        @processor = Management.new
      end

      # @return [Hash, nil] Last event received on the management port
      def last_event = @processor.last_event

      # Start the program and wait for its end.
      # @param state_cb [Proc, nil] Called with a change of state:
      #   - `:started`      : the program is started, not yet connected
      #   - `:connected`    : commands can be sent
      #   - `:failed`       : the last event is an error (see `last_event`), called before the error is raised
      #   - `:disconnected` : after `:connected`: commands can no longer be sent, the program may still run
      # @yieldparam event [Hash] Event of the management port
      # @return [nil] when process has exited
      # @raise [Transfer::Error] on error
      def run(state_cb: nil)
        exec = @exec_spec.exec
        command_pid = nil
        mgt_server_socket = nil
        # `true` when `async` ended reporting on the management port, but may keep running (continuous mode)
        async_keeps_running = false
        # Get location of command executable (ascp, async)
        command_arguments = [Installation.instance.path(exec)]
        begin
          if @monitor
            # we use Socket directly, instead of TCPServer, as it gives access to lower level options
            socket_class = defined?(JRUBY_VERSION) ? ServerSocket : Socket
            mgt_server_socket = socket_class.new(Socket::AF_INET, Socket::SOCK_STREAM, 0)
            # open any available (0) local TCP port for use as management port
            mgt_server_socket.bind(Addrinfo.tcp(LISTEN_LOCAL_ADDRESS, SELECT_AVAILABLE_PORT))
            # make port ready to accept connections, before starting the program
            mgt_server_socket.listen(1)
            command_arguments.concat(port_arguments(mgt_server_socket.local_address.ip_port))
          end
          command_arguments.concat(@exec_spec.args)
          command_pid = Environment.secure_execute(*command_arguments, mode: :background, env: @exec_spec.env)
          state_cb&.call(:started)
          # "ensure" block will wait for process
          return unless @monitor
          @io = accept_connection(mgt_server_socket)
          state_cb&.call(:connected)
          # read management port, until socket is closed (gets returns nil)
          while (line = @io.gets)
            event = @processor.process_line(line.chomp)
            next unless event
            # event is ready
            Log.dump(:management_port, event, level: :trace1)
            yield(event) if block_given?
          end
          Log.log.debug('management io closed')
          # check that last status was received before process exit
          Aspera.assert(!last_event.nil?, type: Transfer::Error) { "#{exec} ended before the start of the session" }
          case last_event['Type']
          when 'DONE'
            Log.log.trace1 { 'Graceful shutdown, DONE message received' }
            # In continuous mode, `async` reports activity as "virtual sessions" (based on idleness): after the first one,
            # it sends DONE and closes this exclusive management port, but keeps running: wait for its end, do not stop it.
            async_keeps_running = exec.eql?(:async)
          when 'ERROR'
            state_cb&.call(:failed)
            raise Transfer::Error.new(last_event['Description'], code: last_event['Code'].to_i)
          else
            # e.g. process was killed: like a lost connection (code 16), so that transfer is resumed
            raise Transfer::Error.new("#{exec} ended without final status (last event: #{last_event['Type']})", code: 16)
          end
        rescue SystemCallError => e
          # Process.spawn failed, or socket error
          raise Transfer::Error, e.message
        rescue Interrupt
          raise Transfer::Error, 'transfer interrupted by user'
        ensure
          mgt_server_socket&.close
          unless @io.nil?
            @io = nil
            state_cb&.call(:disconnected)
          end
          # if command was successfully started, check its status
          unless command_pid.nil?
            ::Process.kill(:INT, command_pid) if @monitor && !async_keeps_running && !Environment.instance.os.eql?(Environment::OS_WINDOWS)
            # collect process exit status or wait for termination
            _, status = ::Process.wait2(command_pid)
            # status is nil if an exception occurred before starting command
            if !status&.success?
              message = "#{exec} failed (#{status})"
              # raise error only if there was not already an exception (`$ERROR_INFO`)
              raise Transfer::Error, message unless $ERROR_INFO
              # No event of the program that gives the cause (e.g. license or `aspera.conf` not valid): its exit code is the only information
              raise Transfer::Error, "#{$ERROR_INFO.message}: #{message}" if last_event.nil? && status&.exited? && $ERROR_INFO.is_a?(Transfer::Error) && !$ERROR_INFO.cause.is_a?(Interrupt)
              # else the main exception gives the cause: pid and exit code only for debug
              Log.log.debug(message)
            end
          end
        end
        nil
      end

      # Send a command on the management port.
      # @param data [Hash] Command (snake case), see `Management.command_to_stream`
      # @return [nil]
      # @raise [Transfer::Error] if the management port is not connected
      def send_command(data)
        message = Management.command_to_stream(data)
        # May be disconnected by the thread of `run`
        io = @io
        Aspera.assert(!io.nil?, type: Transfer::Error) { "#{@exec_spec.exec}: management port is not connected" }
        io.puts(message)
        nil
      end

      private

      # @param port [Integer] Local TCP port of the management port
      # @return [Array<String>] Arguments that give the management port to the program
      def port_arguments(port)
        case @exec_spec.exec
        when :ascp then ['-M', port.to_s]
        when :async then ["--exclusive-mgmt-port=#{port}"]
        else Aspera.error_unexpected_value(@exec_spec.exec) { 'program with management port' }
        end
      end

      # Wait for the connection of the program.
      # @param server_socket [Socket] Listening socket
      # @return [IO] Management port
      def accept_connection(server_socket)
        # TODO: timeout does not work when Process.spawn is used... until process exits, then it works
        # So we use select to detect that anything happens on the socket (connection)
        Log.log.debug { "before select, timeout: #{@spawn_timeout_sec}" }
        readable, _, _ = IO.select([server_socket], nil, nil, @spawn_timeout_sec)
        Log.log.debug('after select, before accept')
        Aspera.assert(readable, 'timeout waiting mgt port connect (select not readable)', type: Transfer::Error)
        # There is a connection to accept
        client_socket, _client_addrinfo = server_socket.accept
        Log.log.debug('after accept')
        management_port_io = client_socket.to_io
        # by default socket is US-ASCII
        # management messages include file names which may be UTF-8
        # TODO: use same value as Encoding.default_external ?
        management_port_io.set_encoding(Encoding::UTF_8)
        management_port_io
      end
    end
  end
end
