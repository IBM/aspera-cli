# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../cli/plugins/basic_auth'
require_relative '../xfer/sync_actions'
require_relative '../xfer/ascp_logs_actions'
require_relative '../../transfer/result'
require_relative '../../transfer/spec'
require_relative 'ascmd'
require_relative '../../ssh'
require_relative '../../nagios'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../environment'
require_relative '../xfer/transfer_agent'
require_relative '../../hash_ext'
require 'shellwords'
require 'socket'
require 'timeout'
require 'tmpdir'
using Aspera::HashExt
module Aspera
  module Plugins
    module Server
      # Operations on HSTS with SSH/FASP (ascmd/ascp)
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::BasicAuth
        describe_option :url, 'URL of the server, e.g. ssh://hsts.example.com:33001 (schemes: ssh, local, https)'
        describe_option :username, 'Transfer user of the server (default: xfer)'
        describe_option :password, 'SSH password of the transfer user'

        include Aspera::Plugins::Xfer::SyncActions
        include Aspera::Plugins::Xfer::AscpLogsActions

        SSH_SCHEME = 'ssh'
        LOCAL_SCHEME = 'local'
        HTTPS_SCHEME = 'https'
        URI_SCHEMES = [SSH_SCHEME, LOCAL_SCHEME, HTTPS_SCHEME].freeze
        # Schema of option `ssh` (and deprecated `ssh_options`), in the schemas of the bundle (manifest `schemas`)
        SSH_OPTIONS = 'server_opts:components.schemas.SshOptions'
        # Keys of `Net::SSH.start` refused in option `ssh`: the option that gives them (deprecated `ssh_options` accepts them)
        SSH_DEDICATED_KEYS = {
          password:    :password,
          passphrase:  :passphrase,
          keys:        :ssh_keys,
          key_data:    :ssh_keys,
          port:        :url,
          host_name:   :url,
          user:        :username,
          remote_user: :username
        }.freeze

        # Seconds allowed to connect to a server, and then to receive its SSH banner, when detecting it
        DETECT_TIMEOUT_SEC = 5

        private_constant :SSH_SCHEME, :URI_SCHEMES, :SSH_DEDICATED_KEYS

        # A command of `ascmd` refused by the server exits with the code of its category
        Cli::ExitCode.add_error(AsCmd::Error, label: 'ascmd', code: Cli::ExitCode::API)
        Cli::ExitCode.add_error(AsCmd::NotFound, label: 'ascmd', code: Cli::ExitCode::NOT_FOUND)
        Cli::ExitCode.add_error(AsCmd::AccessDenied, label: 'ascmd', code: Cli::ExitCode::AUTH)

        class LocalExecutor
          def execute(ascmd_path, input:)
            Environment.secure_execute(ascmd_path, mode: :capture, stdin_data: input, binmode: true, exception: false).first
          end
        end
        application_name 'HSTS Fasp/SSH'

        class << self
          # @return [Hash,NilClass]
          def detect(address_or_url)
            urls = if address_or_url.match?(%r{^[a-z]{1,6}://})
              [address_or_url]
            else
              [
                "#{SSH_SCHEME}://#{address_or_url}:33001",
                "#{SSH_SCHEME}://#{address_or_url}:22"
              ]
              # wss not practical as it requires a token
            end
            error = nil
            urls.each do |base_url|
              server_uri = URI.parse(base_url)
              Log.log.debug { "URI=#{server_uri}, host=#{server_uri.hostname}, port=#{server_uri.port}, scheme=#{server_uri.scheme}" }
              next unless server_uri.scheme.eql?(SSH_SCHEME)
              socket = nil
              begin
                socket = Socket.tcp(server_uri.hostname, server_uri.port, connect_timeout: DETECT_TIMEOUT_SEC)
                socket.puts('SSH-2.0-Ascli_0.0')
                raise Timeout::Error, "no SSH banner from #{base_url} in #{DETECT_TIMEOUT_SEC} seconds" unless socket.wait_readable(DETECT_TIMEOUT_SEC)
                version = socket.gets.to_s.chomp
              ensure
                socket&.close
              end
              return {version: version.gsub(/^SSH-2.0-/, ''), url: base_url} if version.match?(/^SSH-2.0-/)
            rescue StandardError => e
              error = e
              Log.log.debug { "detect error: #{e}" }
            end
            raise error if error
            return
          end
        end

        # @param wizard  [Wizard] The wizard object
        # @param app_url [String] Tested URL
        # @return [Hash] :preset_value, :test_args
        def wizard(wizard, app_url)
          username = options.get_option(:username, mandatory: true)
          return {
            preset_ids:   [username],
            preset_value: {
              url:      app_url,
              username: username,
              password: options.get_option(:password, mandatory: true)
            },
            test_args:    'browse /'
          }
        end

        def initialize(**_)
          super
          @connection_type = :ssh
          @ascmd_executor = nil
          @server_transfer_spec = nil
          ssh = options.get_option(:ssh).symbolize_keys
          SSH_DEDICATED_KEYS.each do |key, option|
            Aspera.assert(!ssh.key?(key), type: Cli::BadArgument) { "option ssh: key #{key}: use option #{option}" }
          end
          # Deprecated option `ssh_options` (any key), overridden by option `ssh`
          @ssh_opts = options.get_option(:ssh_options).symbolize_keys.merge(ssh)
          # After a failed authentication, Net::SSH asks for a password (or the passphrase of a key) in a terminal: only with option `interactive`
          @ssh_opts[:non_interactive] = !options.interactive? unless @ssh_opts.key?(:non_interactive)
        end

        # Read command line options
        # @return [Hash] transfer specification
        def options_to_base_transfer_spec
          url = options.get_option(:url, mandatory: true)
          server_transfer_spec = {}
          server_uri = URI.parse(url)
          Log.log.debug { "URI=#{server_uri}, host=#{server_uri.hostname}, port=#{server_uri.port}, scheme=#{server_uri.scheme}" }
          server_transfer_spec['remote_host'] = server_uri.hostname
          unless URI_SCHEMES.include?(server_uri.scheme)
            Log.log.warn { "Scheme [#{server_uri.scheme}] not supported in #{url}, use one of: #{URI_SCHEMES.join(', ')}. Defaulting to #{SSH_SCHEME}." }
            server_uri.scheme = SSH_SCHEME
          end
          if server_uri.scheme.eql?(LOCAL_SCHEME)
            # Using local execution (mostly for testing): runs the local `ascmd` on local files
            Cli::Security.instance.check_level(:low, "URL scheme #{LOCAL_SCHEME}")
            server_transfer_spec['remote_host'] = 'localhost'
            # simulate SSH environment, else ascmd will fail
            ENV['SSH_CLIENT'] = 'local 0 0'
            @connection_type = :local
            return server_transfer_spec
          elsif transfer.user_transfer_spec['token'].is_a?(String) && server_uri.scheme.eql?(HTTPS_SCHEME)
            server_transfer_spec['remote_user'] = options.get_option(:username) || Aspera::Transfer::Spec::ACCESS_KEY_TRANSFER_USER
            server_transfer_spec['wss_enabled'] = true
            server_transfer_spec['wss_port'] = server_uri.port
            @connection_type = :wss
            # Using WSS
            return server_transfer_spec
          end
          if !server_uri.scheme.eql?(SSH_SCHEME)
            Log.log.warn('URL scheme is https but no token was provided in transfer spec.')
            Log.log.warn("If you want to access the server, not using WSS for session, then use a URL with scheme \"#{SSH_SCHEME}\" and proper SSH port")
            assumed_url = "#{SSH_SCHEME}://#{server_transfer_spec['remote_host']}:#{Aspera::Transfer::Spec::SSH_PORT}"
            Log.log.warn { "Assuming proper URL is: #{assumed_url}" }
            server_uri = URI.parse(assumed_url)
          end
          # Scheme is SSH
          if options.get_option(:username).nil?
            options.set_option(:username, Aspera::Transfer::Spec::ACCESS_KEY_TRANSFER_USER)
            Log.log.info { "No username provided: Assuming default transfer user: #{Aspera::Transfer::Spec::ACCESS_KEY_TRANSFER_USER}" }
          end
          server_transfer_spec['remote_user'] = options.get_option(:username, mandatory: true)
          url_option = options.option_def(:url)
          if !server_uri.port.nil?
            @ssh_opts[:port] = server_uri.port
            server_transfer_spec['ssh_port'] = server_uri.port
          end
          cred_set = false
          password = options.get_option(:password)
          if !password.nil?
            @ssh_opts[:password] = password
            server_transfer_spec['remote_password'] = password
            cred_set = true
          end
          ssh_key_list = options.get_option(:ssh_keys)
          if !ssh_key_list.nil?
            ssh_key_list = ssh_key_list.map { |path| ssh_key_path(path, options.option_def(:ssh_keys).source, url_option) }
            Log.dump(:ssh_keys, ssh_key_list)
            if !ssh_key_list.empty?
              @ssh_opts[:keys] = ssh_key_list
              # PEM as per RFC 7468
              server_transfer_spec['ssh_private_key'] = File.read(ssh_key_list.first).strip
              Log.log.warn { 'Using only first SSH key for transfers' } unless ssh_key_list.length.eql?(1)
              cred_set = true
            end
          end
          ssh_passphrase = options.get_option(:passphrase)
          if !ssh_passphrase.nil?
            @ssh_opts[:passphrase] = ssh_passphrase
            server_transfer_spec['ssh_private_key_passphrase'] = ssh_passphrase
          end
          # if user provided transfer spec has a token, we will use bypass keys
          cred_set = true if transfer.user_transfer_spec['token'].is_a?(String)
          Aspera.assert(cred_set, 'Either password, key, or transfer spec token must be provided', type: Cli::BadArgument)
          if Cli::Security.instance.client_url?(url_option.value, url_option.source)
            # At levels medium and high, with a server chosen by a client, no implicit credential of the operator:
            # neither `~/.ssh/config` (identities, proxy command), nor the agent, nor the default keys `~/.ssh/id_*` (when no key is given),
            # nor keys of a preset given in deprecated option `ssh_options`: only the keys of option `ssh_keys`, checked above
            @ssh_opts[:config] = false
            @ssh_opts[:use_agent] = false
            @ssh_opts[:keys] = ssh_key_list || []
            %i[key_data keycerts keycert_data].each { |key| @ssh_opts.delete(key) }
          end
          return server_transfer_spec
        end

        # A key path given by the client is read only as allowed by the security level (as `@file:`).
        # A key path of the operator (configuration, environment) is used as is, but, at levels medium and high, only with a URL of the configuration (as a secret).
        # @param path       [String]            Path of a private key, from option `ssh_keys`
        # @param source     [Symbol]            Source of option `ssh_keys` (`Option::Source`)
        # @param url_option [Cli::Option::Value] Option `url`
        # @return [String] Path to read
        # @raise [Cli::BadArgument] If reading the key is refused at current level
        def ssh_key_path(path, source, url_option)
          security = Cli::Security.instance
          return security.readable_path(path) unless security.operator_value?(path, source)
          security.check_credential_host(what: 'option ssh_keys', secret: path, secret_source: source, url: url_option.value, url_source: url_option.source)
          path = File.expand_path(path)
          # The key, not only its path, is known where it leaves, see `Security#check_egress`
          security.add_configured(File.read(path).strip, key: 'private_key') if File.file?(path)
          path
        end

        Sync::Operations::DIRECTIONS.each do |dir|
          define_action_method([:sync, dir]) { |path:, sync_info: {}, **| run_sync_transfer(dir, path: path, sync_info: sync_info) { server_transfer_spec } }
        end

        # --- DSL ---

        option :ssh_keys,    description: 'SSH key path list', allowed: Cli::Option::Type::STRING_ARRAY
        option :passphrase,  description: 'SSH private key passphrase'
        option :ssh,         schema: SSH_OPTIONS, sent_to: :url
        option :ssh_options, schema: SSH_OPTIONS, sent_to: :url, deprecation: {last: '4.30.0', message: 'use --ssh'}

        command :health, description: 'Check transfer health'
        command(:upload, description: 'Upload files to server', transfer_paths: :send, action: lambda do |**|
          Xfer::TransferAgent.result_transfer(transfer.start(server_transfer_spec, direction: Aspera::Transfer::Spec.transfer_type_to_direction(:upload)))
        end)
        command(
          :download,
          description: 'Download files from server',
          transfer_paths: :receive,
          action: lambda do |**|
            Xfer::TransferAgent.result_transfer(transfer.start(server_transfer_spec, direction: Aspera::Transfer::Spec.transfer_type_to_direction(:download)))
          end
        )
        command :sync, description: 'Synchronize files with server'
        commands_under :sync do
          Sync::Operations::DIRECTIONS.each do |dir|
            command dir, description: "#{dir.capitalize}-sync with server", transfer_paths: :send, arguments: Aspera::Plugins::Xfer::SyncActions::PATH_AND_INFO_ARGS
          end
          sync_admin_commands :admin
          sync_logs_command :logs
        end

        commands_under :health do
          command :transfer, description: 'Check FASP transfer health'
        end

        # Analysis of ascp logs of the server: same commands as `config ascp logs`, on files read over SSH
        ascp_logs_commands(:logs, arguments: [{name: :paths, description: 'Log files on the server (gzip supported)', multiple: true}])

        # AsCmd operations (available only when SSH/local - not WSS)
        # Arguments: paths, one command of `ascmd` per path (`mv`, `cp`: per source and destination pair)
        PAIRS_ARGS = [{name: :paths, description: 'Source and destination pairs, or sources with --to-folder', multiple: true}].freeze
        private_constant :PAIRS_ARGS

        command(
          :ls, description: 'List files', condition: :ascmd_available?, aliases: [:browse], arguments: [{name: :paths, description: 'Paths of the files or folders to list', multiple: true}],
          action: lambda do |paths:, **|
            execute_ascmd(:ls, paths) do |result|
              Cli::Result::ObjectList.new(result.map(&:stringify_keys), fields: %w[zmode zuid zgid size mtime name])
            end
          end
        )
        command :rm,     description: 'Delete files', condition: :ascmd_available?, aliases: [:delete], arguments: [{name: :paths, description: 'Paths of the files or folders to delete', multiple: true}]
        command :mv,     description: 'Rename/move files: source destination pairs, or sources with --to-folder', condition: :ascmd_available?, aliases: [:rename], arguments: PAIRS_ARGS
        command :cp,     description: 'Copy files: source destination pairs, or sources with --to-folder',        condition: :ascmd_available?,                     arguments: PAIRS_ARGS
        command :mkdir,  description: 'Create directory', condition: :ascmd_available?, arguments: [{name: :paths, description: 'Paths of the folders to create', multiple: true}]
        command(
          :df, read_only: true, description: 'Show disk usage', condition: :ascmd_available?,
          action: lambda do |**|
            execute_ascmd(:df, []) do |result|
              Cli::Result::ObjectList.new(result.map(&:stringify_keys))
            end
          end
        )
        command :du,     read_only: true, description: 'Show file sizes',       condition: :ascmd_available?,                     arguments: [{name: :paths, description: 'Paths whose size is computed', multiple: true}]
        command :md5sum, read_only: true, description: 'Compute MD5 checksums', condition: :ascmd_available?,                     arguments: [{name: :paths, description: 'Paths of the files whose checksum is computed', multiple: true}]
        command :info,   description: 'Show server system information', condition: :ascmd_available?,
          action: ->(**) { execute_ascmd(:info, []) { |r| Cli::Result::SingleObject.new(r.stringify_keys) } }

        # Generate ascmd handlers - convention: action_<op>
        %i[rm mkdir].each do |op|
          define_action_method([op]) do |paths:, **|
            execute_ascmd(op, paths) { Cli::Result::Success.new }
          end
        end

        %i[mv cp].each do |op|
          define_action_method([op]) do |paths:, **|
            execute_ascmd(op, source_destination_pairs(paths)) { Cli::Result::Success.new }
          end
        end

        # One row per path
        %i[du md5sum].each do |op|
          define_action_method([op]) do |paths:, **|
            execute_ascmd(op, paths) { |r| Cli::Result::ObjectList.new(r.map(&:stringify_keys)) }
          end
        end

        # --- conditions ---

        def ascmd_available?
          !ascmd_executor.nil?
        end

        # --- server access ---

        # @return [Hash] base transfer spec, built from CLI options on first use
        def server_transfer_spec
          build_server_access if @server_transfer_spec.nil?
          @server_transfer_spec
        end

        # @return [LocalExecutor, Ssh, nil] ascmd executor, nil with WSS (ascmd not available)
        def ascmd_executor
          build_server_access if @server_transfer_spec.nil?
          @ascmd_executor
        end

        # Build the transfer spec and ascmd executor from CLI options.
        def build_server_access
          @server_transfer_spec = options_to_base_transfer_spec
          @ascmd_executor = case @connection_type
          when :local then LocalExecutor.new
          when :wss   then nil
          when :ssh   then Ssh.new(@server_transfer_spec['remote_host'], @server_transfer_spec['remote_user'], @ssh_opts)
          else Aspera.error_unexpected_value(@connection_type) { 'connection type' }
          end
        end

        # --- health ---

        def action_health_transfer(**)
          nagios = Nagios.new
          probe_ts = server_transfer_spec.merge({
            'cookie'        => 'aspera.sync', # hide in console
            'resume_policy' => 'none'
          })
          statuses = transfer.start(probe_ts, direction: Aspera::Transfer::Spec::DIRECTION_SEND, paths: [{'source' => 'faux:///pingfile?1k', 'destination' => '.fasping'}])
          if statuses.is_a?(Aspera::Transfer::Result::Success)
            nagios.add_ok('transfer', 'ok')
          else
            nagios.add_critical('transfer', statuses.is_a?(Aspera::Transfer::Result::Error) ? statuses.exception.message : statuses.to_s)
          end
          Cli::Result::ObjectList.new(nagios.status_list)
        end

        # --- ascmd handlers ---

        private

        # Log files of the server, to analyze with the commands of `logs`.
        # Read over SSH, in a temporary folder removed after the block.
        # @param paths [Array<String>] files on the server
        # @yieldparam files [Array<String>] local copies
        def ascp_logs_files(paths)
          executor = ascmd_executor
          Aspera.assert(executor.is_a?(Ssh), type: Cli::BadArgument) { 'Reading the logs of the server requires an SSH connection (URL scheme ssh)' }
          # On the server, `head -- -` reads the standard input of the SSH channel, which is never closed: the command would hang
          Aspera.assert(!paths.include?('-'), type: Cli::BadArgument) { 'The logs of the server are files on the server: the standard input (-) is not supported' }
          remaining = ascp_logs_params['remote_max_size']
          Dir.mktmpdir('ascli_logs') do |folder|
            files = paths.each_with_index.map do |remote, index|
              local = File.join(folder, format('%02d_%s', index, File.basename(remote)))
              remaining -= read_remote_log(executor, remote, local, remaining)
              local
            end
            yield(files)
          end
        end

        # Copy a file of the server over SSH. Shell characters of the path are escaped.
        # The modification date is kept: the year of syslog lines is deduced from it.
        # @param executor [Ssh]     SSH connection
        # @param remote   [String]  file on the server
        # @param local    [String]  destination
        # @param limit    [Integer] maximum size in bytes
        # @return [Integer] size in bytes
        def read_remote_log(executor, remote, local, limit)
          quoted = Shellwords.escape(remote)
          # Force an integer: the value comes from a user option and is interpolated in a shell command
          max_bytes = Integer(limit) + 1
          # First line: modification time (0 if unknown), then the content, read up to one byte over the limit
          output = executor.execute("(stat -c %Y -- #{quoted} 2>/dev/null || echo 0); head -c #{max_bytes} -- #{quoted}").b
          mtime, _, content = output.partition("\n")
          Aspera.assert(content.bytesize <= limit, type: Cli::BadArgument) do
            "Log files from the server exceed the limit of #{ascp_logs_params['remote_max_size']} bytes (option ascp_logs.remote_max_size), at: #{remote}"
          end
          Log.log.debug { "Read #{remote}: #{content.bytesize} bytes" }
          File.binwrite(local, content)
          File.utime(Time.now, Time.at(mtime.to_i), local) if mtime.to_i.positive?
          content.bytesize
        rescue Ssh::Error => e
          raise Cli::BadArgument, "Cannot read #{remote}: #{e.message}"
        end

        # AsCmd `cp` and `mv` take source and destination pairs.
        # With option `to_folder`, paths are only sources, copied or moved into that folder.
        # @param paths [Array<String>] command line arguments
        # @return [Array<String>] flat list of source and destination pairs
        def source_destination_pairs(paths)
          to_folder = options.get_option(:to_folder)
          return paths.flat_map { |source| [source, "#{to_folder.chomp('/')}/#{File.basename(source)}"] } unless to_folder.nil?
          Aspera.assert(paths.length.even?, type: Cli::BadArgument) { 'expecting pairs: <source> <destination> ..., or sources with option to_folder' }
          paths
        end

        def execute_ascmd(op, arguments)
          ascmd = AsCmd.new(ascmd_executor)
          begin
            result = ascmd.execute_single(op, arguments)
            yield(result)
          rescue AsCmd::Error => e
            # Same class, for the exit code of its category, with the arguments of each failed command
            raise e.exception(e.extended_message)
          rescue ParameterError => e
            raise Cli::BadArgument, e.message
          end
        end
      end
    end
  end
end
