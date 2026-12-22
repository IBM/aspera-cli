# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../environment'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../temp_file_manager'
require_relative '../../ascp/installation'
require_relative '../../products/transferd'
require 'json'
require 'fileutils'
require 'securerandom'
require 'timeout'
require 'socket'
require 'ipaddr'

module Aspera
  module Plugins
    module Transferd
      # A Transfer Daemon (`transferd`) started by this process on a local address, with the SDK of `Products::Transferd.sdk_directory`.
      # Its files (configuration, logs):
      # - daemon stopped on exit: in the global temporary folder, deleted when it is stopped (unless `TempFileManager#cleanup_on_exit` is `false`),
      #   its logs are kept if it does not start
      # - daemon left running (`stop` is `false`): in a folder of the configuration folder, with its PID, deleted by `stop_left_running` (command `transferd stop`)
      class Product
        # Size in bytes of the random API key of a daemon started here (same as `transferd service`)
        API_KEY_BYTES = 32
        # Address of an endpoint given without address (e.g. `:55002`)
        LOCAL_ADDRESS = '127.0.0.1'
        # Folder of the folders of the daemons left running, in the configuration folder
        LEFT_RUNNING_FOLDER = 'transferd'
        # Name of the files of a daemon left running, in its folder: `.conf`, `.out`, `.err` and `.pid`
        LEFT_RUNNING_BASE = 'transferd'
        # Seconds to wait for the end of a daemon left running, once killed
        STOP_TIMEOUT_SEC = 5

        private_constant :API_KEY_BYTES, :LOCAL_ADDRESS, :LEFT_RUNNING_FOLDER, :LEFT_RUNNING_BASE, :STOP_TIMEOUT_SEC

        class << self
          # @param url [String] Endpoint of a daemon, e.g. `127.0.0.1:55002`, or only its port, e.g. `:55002`
          # @return [String] The endpoint, with address `127.0.0.1` if it has none
          def endpoint(url)
            url.match?(/\A:[0-9]+\z/) ? "#{LOCAL_ADDRESS}#{url}" : url
          end

          # @param url [String] Endpoint of a daemon, e.g. `127.0.0.1:55002`, `[::1]:55002`, `:55002` (see `endpoint`)
          # @return [String] Its host, without the brackets of an IPv6 address, e.g. `127.0.0.1`, `::1`
          def endpoint_host(url)
            host = endpoint(url.to_s).sub(%r{\A\w+://}, '')
            host = host[0...host.rindex(':')] if host.include?(':')
            host.delete_prefix('[').delete_suffix(']')
          end

          # Addresses of the host of an endpoint, as the connection gets them.
          # By address, not by name: `localhost.`, `127.0.0.2`, `0`, `[::1]`, `::ffff:127.0.0.1`, the name or an address of this host are local too.
          # @param url [String] Endpoint of a daemon (see `endpoint_host`)
          # @return [Array<Addrinfo>] Its addresses, empty if its host does not resolve (then taken as local, see `local_addresses?`)
          def endpoint_addresses(url)
            host = endpoint_host(url)
            return [] if host.empty?
            Addrinfo.getaddrinfo(host, nil, nil, :STREAM).uniq(&:ip_address)
          rescue SocketError => e
            Log.log.debug { "transferd daemon host #{host} does not resolve: #{e}" }
            []
          end

          # A daemon on one of these addresses runs on the local host.
          # A host that does not resolve (no address) is taken as local: it is not known to be remote.
          # @param addresses [Array<Addrinfo>] Addresses of a daemon (see `endpoint_addresses`)
          # @return [Boolean] `true` if none, or one is loopback, unspecified (`0.0.0.0/8`, `::`), or an address of a local interface
          def local_addresses?(addresses)
            return true if addresses.empty?
            local_ips = Socket.ip_address_list.map { |addr| ip_of(addr) }
            addresses.any? do |addr|
              # IPv4-mapped (`::ffff:127.0.0.1`) and IPv4-compatible (`::127.0.0.1`) IPv6 addresses are those IPv4 addresses
              addr = addr.ipv6_to_ipv4 || addr if addr.ipv6?
              addr.ipv4_loopback? || addr.ipv6_loopback? || addr.ipv6_unspecified? ||
                (addr.ipv4? && addr.ip_address.start_with?('0.')) || local_ips.include?(ip_of(addr))
            end
          end

          # @param url [String] Endpoint of a daemon (see `endpoint`)
          # @return [Boolean] `true` if the daemon runs on the local host (see `local_addresses?`)
          def local_endpoint?(url)
            local_addresses?(endpoint_addresses(url))
          end

          # Endpoint to connect to a remote daemon at the address that was checked, not at its name: resolved again, the name could give another address (DNS rebinding).
          # @param url       [String]         Endpoint of a remote daemon (see `endpoint`)
          # @param addresses [Array<Addrinfo>] Its addresses, see `endpoint_addresses`
          # @return [String, nil] `<IP>:<port>`, `[<IPv6>]:<port>`, `nil` if the host is already an IP address, or none
          def pinned_endpoint(url, addresses)
            url = endpoint(url)
            host = endpoint_host(url)
            return if addresses.empty? || addresses.any? { |addr| addr.ip_address.eql?(host) }
            address = addresses.first
            "#{address.ipv6? ? "[#{address.ip_address}]" : address.ip_address}#{url[url.rindex(':')..]}"
          end

          # Folder of the files of a daemon left running (`stop` is `false`): configuration, logs and PID, kept until `stop_left_running`.
          # One folder for each endpoint: one daemon listens on an address and port.
          # @param config_dir [String] Configuration folder of the application
          # @param url        [String] Endpoint of the daemon (see `endpoint`)
          # @return [String] Path of the folder
          def left_running_folder(config_dir, url)
            # `:` is not allowed in a file name on Windows
            # The URL comes from the client: a name, not a path (the folder is deleted by `stop_left_running`)
            File.join(config_dir, LEFT_RUNNING_FOLDER, Environment.plain_filename(endpoint(url).tr(':', '-'), type: ParameterError))
          end

          # Stop a daemon left running, and delete its folder.
          # The process of its PID is killed only if it is this daemon: started with its configuration file (not another process with the same PID).
          # @param folder [String] Folder of the daemon, see `left_running_folder`
          # @return [Integer, nil] PID of the daemon stopped, `nil`: it was not running (its folder is deleted too)
          def stop_left_running(folder)
            pid_file = File.join(folder, "#{LEFT_RUNNING_BASE}.pid")
            pid = Integer(File.read(pid_file).strip, exception: false) if File.file?(pid_file)
            pid = nil unless pid && daemon_process?(pid, File.join(folder, "#{LEFT_RUNNING_BASE}.conf"))
            kill(pid) unless pid.nil?
            FileUtils.rm_rf(folder)
            pid
          end

          # API key of a daemon started here
          # @param api_key [String, nil] API key given by the user
          # @param stop    [Boolean]     `true` if the daemon is stopped on exit
          # @return [String, nil] The key given, else a random one if the daemon is stopped on exit,
          #   else `nil` (no authentication): the next executions that attach to the daemon left running cannot know a random key
          def daemon_api_key(api_key, stop:)
            return api_key unless api_key.nil?
            return SecureRandom.hex(API_KEY_BYTES) if stop
            Log.log.warn('Daemon left running (stop: false) without authentication: other users of the host can use it. Set parameter api_key.')
            nil
          end

          # Write the configuration file of a daemon started here: created only by this call, readable only by the user (it may contain the API key)
          # @param path   [String] Path of the file, in the global temporary folder
          # @param config [Hash]   Configuration of the daemon
          def write_config(path, config)
            File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(config.to_json) }
          end

          private

          # @param addr [Addrinfo] An IP address
          # @return [IPAddr] The address, without the zone of an IPv6 link-local address (`%en0`)
          def ip_of(addr)
            IPAddr.new(addr.ip_address.sub(/%.*\z/, ''))
          end

          # @param pid       [Integer] PID of a process
          # @param conf_file [String]  Configuration file of a daemon
          # @return [Boolean] `true` if the process runs, and is the daemon started with this configuration file
          def daemon_process?(pid, conf_file)
            ::Process.kill(0, pid)
            command_line(pid).include?(conf_file)
          rescue Errno::ESRCH, Errno::EPERM
            # Not running, or a process of another user
            false
          end

          # @param pid [Integer] PID of a process
          # @return [String] Its command line, empty if it does not run
          def command_line(pid)
            command =
              if Environment.instance.os.eql?(Environment::OS_WINDOWS)
                ['powershell', '-NoProfile', '-NonInteractive', '-Command', "(Get-CimInstance Win32_Process -Filter 'ProcessId=#{pid}').CommandLine"]
              else
                ['ps', '-o', 'args=', '-p', pid.to_s]
              end
            Environment.secure_execute(*command, mode: :capture, exception: false).first
          end

          # Kill a process that is not a child of this process, and wait for its end: its files can then be deleted (Windows)
          # @param pid [Integer] PID of the process
          def kill(pid)
            ::Process.kill(:KILL, pid)
            deadline = Time.now + STOP_TIMEOUT_SEC
            while Time.now < deadline
              ::Process.kill(0, pid)
              sleep(0.1)
            end
          rescue Errno::ESRCH
            nil
          end
        end

        # Start the daemon, and wait for its initialization
        # @param address [String]      Local address the daemon listens on
        # @param port    [Integer]     Port the daemon listens on, `0`: a random available port (see `listen_port`)
        # @param api_key [String, nil] API key given by the user (see `daemon_api_key`)
        # @param stop    [Boolean]     `false`: the daemon is left running on exit
        # @param folder  [String, nil] Folder of the files of a daemon left running (see `left_running_folder`), `nil`: the global temporary folder
        # @raise [RuntimeError] The daemon exited during its initialization
        def initialize(address:, port:, api_key:, stop:, folder: nil)
          # `true`: logs not deleted when stopped (e.g. the daemon did not start: its logs are given in the error)
          @keep_logs = false
          # The daemon listens on a local port: clients must give its API key, so that other users of the host cannot use it
          @api_key = self.class.daemon_api_key(api_key, stop: stop)
          # create a config file for daemon
          config = {
            address:      address,
            port:         port,
            fasp_runtime: {
              use_embedded: false,
              user_defined: {
                bin: Products::Transferd.sdk_directory,
                etc: Products::Transferd.sdk_directory
              }
            }
          }
          config[:authentication] = {enabled: true, api_key: @api_key} unless @api_key.nil?
          # config file and logs are created in same folder
          transferd_base_tmp = files_base(folder)
          Log.log.debug { "transferd base tmp #{transferd_base_tmp}" }
          @conf_file = "#{transferd_base_tmp}.conf"
          @log_stdout = "#{transferd_base_tmp}.out"
          @log_stderr = "#{transferd_base_tmp}.err"
          # Folder of the port file of a daemon started with port zero (see `listen_port`): of this daemon only (the default is shared),
          # created here, readable only by the user
          @runtime_dir = nil
          if port.zero?
            @runtime_dir = "#{transferd_base_tmp}.run"
            Dir.mkdir(@runtime_dir, 0o700)
            config[:runtime_dir] = @runtime_dir
          end
          self.class.write_config(@conf_file, config)
          @pid = Environment.secure_execute(
            Ascp::Installation.instance.path(:transferd), '--config', @conf_file,
            mode: :background,
            out: @log_stdout,
            err: @log_stderr
          )
          begin
            # wait for process to initialize, max 2 seconds
            Timeout.timeout(2.0) do
              # this returns if process dies (within 2 seconds)
              _, status = ::Process.wait2(@pid)
              remove_runtime_dir
              # Its logs are given in the error
              delete_files(logs: false)
              raise "Transfer daemon exited with status #{status.exitstatus}. Check files: #{log_files.join(' and ')}"
            end
          rescue Timeout::Error
            nil
          end
          Log.log.debug { "Daemon started with pid #{@pid}" }
          # PID of a daemon left running, for `stop_left_running`
          File.write(File.join(folder, "#{LEFT_RUNNING_BASE}.pid"), @pid.to_s) unless folder.nil?
          ::Process.detach(@pid) unless stop
        end

        # @return [Integer, nil] PID of the daemon, `nil` once stopped
        attr_reader :pid
        # @return [String, nil] API key of the daemon, `nil`: no authentication
        attr_reader :api_key
        # @return [Boolean] `true`: logs not deleted when stopped (e.g. the daemon did not start: its logs are given in the error)
        attr_accessor :keep_logs

        # @return [Array(String, String)] Files of the standard output and error of the daemon
        def log_files
          [@log_stdout, @log_stderr]
        end

        # @return [Integer, nil] Port the daemon started with port `0` listens on: from its port file (transferd 1.1.7 and later), else from its log;
        #   `nil`: it does not listen yet
        # @raise [AssertError] Not started with port zero, or port file not valid: retrying does not help
        def listen_port
          Aspera.assert(!@runtime_dir.nil?) { 'Daemon not started with port zero' }
          # Written before the log
          Products::Transferd.daemon_port_from_file(@runtime_dir) || Products::Transferd.daemon_port_from_log(@log_stdout)
        end

        # Stop the daemon, if not stopped yet, and delete its files (see `keep_logs`)
        def stop
          return if @pid.nil?
          Log.log.debug("Stopping daemon #{@pid}")
          begin
            ::Process.kill(:KILL, @pid)
            _, status = ::Process.wait2(@pid)
            Log.log.debug("daemon stopped #{status}")
          rescue Errno::ESRCH, Errno::ECHILD
            # The daemon ended by itself: its files are still deleted
            Log.log.debug("daemon #{@pid} already ended")
          end
          @pid = nil
          remove_runtime_dir
          delete_files(logs: !@keep_logs)
        end

        private

        # @param folder [String, nil] Folder of the files of a daemon left running, `nil`: the global temporary folder
        # @return [String] Path of the files of the daemon, without extension
        def files_base(folder)
          return TempFileManager.instance.new_file_path_global('transferd') if folder.nil?
          # Files of a previous daemon (e.g. killed, or host restarted) are replaced
          FileUtils.rm_rf(folder)
          FileUtils.mkdir_p(folder, mode: 0o700)
          File.join(folder, LEFT_RUNNING_BASE)
        end

        # Delete the configuration file (it may contain the API key), unless `TempFileManager#cleanup_on_exit` is `false`
        # @param logs [Boolean] `true`: also delete the logs
        def delete_files(logs:)
          [@conf_file, *(logs ? log_files : [])].each { |file| TempFileManager.instance.delete_file(file) }
        end

        # Delete the folder of the port file: the daemon deletes its port file only when interrupted (`SIGINT`), not when killed
        def remove_runtime_dir
          FileUtils.rm_rf(@runtime_dir) unless @runtime_dir.nil?
        end
      end
    end
  end
end
