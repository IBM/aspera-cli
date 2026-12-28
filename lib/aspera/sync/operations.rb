# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../ascp/installation'
require_relative '../ascp/managed_process'
require_relative '../ascp/progress_events'
require_relative '../ascp/command_file'
require_relative '../transfer/spec'
require_relative '../transfer/resumer'
require_relative '../units/decimal'
require_relative '../exec_spec'
require_relative '../transfer/command_line_converter'
require_relative '../transfer/command_line_builder'
require_relative '../log'
require_relative '../assert'
require_relative '../units/duration'
require_relative '../environment'
require_relative '../schema/registry'
require_relative '../hash_ext'
require 'json'
require 'base64'
require 'open3'
require 'English'
using Aspera::HashExt

module Aspera
  module Sync
    # builds command line arg for async and execute it
    module Operations
      # Sync direction
      DIRECTIONS = %i[push pull bidi].freeze
      # Default direction for sync
      DEFAULT_DIRECTION = DIRECTIONS.first

      SCP_REMOTE_REGEX = /\A(?:(?:(?<user>[^@:\s]+)@)?(?<host>[^:\s]+):)?(?<path>.+)\z/
      # `async` options with an optional value (only in the form `--opt=value`), and the value `async` takes when it is omitted
      OPTIONAL_VALUE_DEFAULTS = {
        '--support-resume'            => '1048576',
        '--local-move-cache-timeout'  => '10',
        '--remote-move-cache-timeout' => '10'
      }.freeze
      # Parameters of the agent `direct` without effect on `async`: accepted, as they are given with the others
      IGNORED_AGENT_OPTIONS = %i[
        ascp_args
        wss
        file_list
        client_ssh_key
        spawn_delay_sec
        multi_incr_udp
        check_ignore_cb
        trusted_certs
        preset_lookup
        url_provider
      ].freeze
      private_constant :IGNORED_AGENT_OPTIONS

      class << self
        # Set `remote_dir` in sync parameters based on transfer spec
        # @param sync_info      [Hash]   Sync parameters, in `conf` or `args` format.
        # @param remote_dir_key [String] Key to update in above hash
        # @param transfer_spec  [Hash]   Transfer spec
        # @param remote_dir     [String, nil] Actual remote folder, if known
        def update_remote_dir(sync_info, remote_dir_key, transfer_spec, remote_dir = nil)
          if remote_dir
            sync_info[remote_dir_key] = remote_dir
          elsif transfer_spec.dig(*%w[tags aspera node file_id])
            # in AoC, use gen4
            sync_info[remote_dir_key] = '/'
          elsif transfer_spec['cookie']&.start_with?('aspera.shares2')
            # TODO : something more generic, independent of Shares
            # in Shares, the actual folder on remote end is not always the same as the name of the share
            remote_key = transfer_spec['direction'].eql?('send') ? 'destination' : 'source'
            actual_remote = transfer_spec['paths']&.first&.[](remote_key)
            sync_info[remote_dir_key] = actual_remote if actual_remote
          end
          nil
        end

        # Get certificates to use for remote connection
        # @param remote     [Hash]    remote connection parameters
        # @param client_key [Boolean] `true`: the private key of the client is given, instead of the key shared by Aspera clients
        # @return [Array<String>] list of certificate file paths
        def remote_certificates(remote, client_key: false)
          certificates_to_use = []
          # use web socket secure for session ?
          if remote['connect_mode']&.eql?('ws')
            remote.delete('port')
            remote.delete('fingerprint')
            # ignore cert for wss ?
            # if @options[:check_ignore_cb]&.call(remote['host'], remote['ws_port'])
            #   wss_cert_file = TempFileManager.instance.new_file_path_global('wss_cert')
            #   wss_url = "https://#{remote['host']}:#{remote['ws_port']}"
            #   File.write(wss_cert_file, Rest.remote_certificate_chain(wss_url))
            #   certificates_to_use.push(wss_cert_file)
            # end
            # set location for CA bundle to be the one of Ruby, see env var SSL_CERT_FILE / SSL_CERT_DIR
            # certificates_to_use.concat(@options[:trusted_certs]) if @options[:trusted_certs]
          else
            # remove unused parameter (avoid warning)
            remote.delete('ws_port')
            # add SSH bypass keys when authentication is token and no auth is provided
            certificates_to_use.concat(Ascp::Installation.instance.aspera_token_ssh_key_paths(:rsa)) if remote.key?('token') && !remote.key?('pass') && !client_key
          end
          return certificates_to_use
        end

        # Get symbol of sync direction, defaulting to :push
        # @param sync_info [Hash] Sync parameters, `conf` or `args` format
        # @return [Symbol] direction symbol, one of :push, :pull, :bidi
        def direction_sym(sync_info)
          (sync_info['direction'] || DEFAULT_DIRECTION).to_sym
        end

        # Start the sync process
        # @param sync_info     [Hash] Sync parameters, old or new format
        # @param opt_ts        [Hash] Optional transfer spec
        # @param agent_options [Hash] Options for the execution of `async` (`conf` format), those of the agent `direct`: parameters of option
        #   `transfer` (e.g. `quiet`, `spawn_timeout_sec`) and base options (e.g. `progress`), see `run_async`. Empty for the defaults.
        # @yieldparam direction [Symbol] Sync direction (one of DIRECTIONS: :push, :pull, :bidi)
        # @yieldparam local_dir [String] Local directory path
        # @yieldparam remote_dir [String] Remote directory path
        # @yieldreturn [Hash, Array(Hash, String)] Transfer spec to use for authentication, and optionally the actual remote folder
        def start(sync_info, opt_ts = nil, agent_options: {})
          Log.dump(:sync_params_initial, sync_info)
          Aspera.assert_type(sync_info, Hash)
          Aspera.assert(PARAM_KEYS.any? { |k| sync_info.key?(k) }, 'At least one of `local` or `sessions` must be present in async parameters', type: ParameterError)
          exec_spec = ExecSpec.new(exec: :async)
          if sync_info.key?('local')
            # `conf` format
            Aspera.assert_type(sync_info['local'], Hash, type: ParameterError) { 'local' }
            remote = sync_info['remote']
            Aspera.assert_type(remote, Hash, type: ParameterError) { 'remote' }
            Aspera.assert_type(remote['path'], String, type: ParameterError) { 'remote path' }
            normalize_target_rate(sync_info['transport'])
            # get transfer spec if possible, and feed back to new structure
            if block_given?
              transfer_spec, remote_dir = yield(direction_sym(sync_info), sync_info['local']['path'], remote['path'])
              Log.dump(:auth_ts, transfer_spec)
              transfer_spec.deep_merge!(opt_ts) unless opt_ts.nil?
              Transfer::Spec.resolve_target_rate(transfer_spec)
              tspec_to_sync_info(transfer_spec, sync_info, CONF_SCHEMA)
              update_remote_dir(remote, 'path', transfer_spec, remote_dir)
            end
            remote['connect_mode'] ||= transfer_spec&.[]('wss_enabled') ? 'ws' : 'ssh'
            # Private key of the client, for the SSH connection of a transfer authorized by a token
            client_key = transfer_spec['ssh_private_key'] if transfer_spec&.key?('token') && remote['connect_mode'].eql?('ssh') && !remote.key?('pass')
            exec_spec.env[PRIVATE_KEY_ENV] = client_key unless client_key.nil?
            add_certificates = remote_certificates(remote, client_key: !client_key.nil?)
            if !add_certificates.empty?
              remote['private_key_paths'] ||= []
              remote['private_key_paths'].concat(add_certificates)
            end
            # Secrets go in environment variables, not in `--conf64`: the command line is visible to other users (`ps`), and logged
            CONF_REMOTE_SECRETS_ENV.each do |key, env_var|
              value = remote.delete(key)
              exec_spec.env[env_var] = value unless value.nil?
            end
            # '--exclusive-mgmt-port=12345', '--arg-err-path=-',
            conf64 = Base64.strict_encode64(JSON.generate(sync_info))
            # A secret that `async` reads only from the configuration (e.g. the proxy password) is in the encoded value: hide it in logs.
            # The configuration is logged decoded below, with its secrets hidden.
            Secret::Hider.instance.add_secret_values(conf64)
            exec_spec.args = ["--conf64=#{conf64}"]
            Log.dump(:sync_conf, sync_info)
            run_async(exec_spec, **agent_options)
          else
            # `args` format
            raise StandardError, "Only 'sessions', and optionally 'instance' keys are allowed" unless
              sync_info.keys.push('instance').uniq.sort.eql?(CMDLINE_PARAMS_KEYS)
            Aspera.assert_type(sync_info['sessions'], Array, type: ParameterError) { 'sessions' }
            Aspera.assert_type(sync_info['sessions'].first, Hash, type: ParameterError) { 'session' }
            sync_info['sessions'].each { |session| normalize_target_rate(session) }
            if block_given?
              sync_info['sessions'].each do |session|
                Aspera.assert_type(session['local_dir'], String, type: ParameterError) { 'local_dir' }
                Aspera.assert_type(session['remote_dir'], String, type: ParameterError) { 'remote_dir' }
                transfer_spec, remote_dir = yield(direction_sym(session), session['local_dir'], session['remote_dir'])
                Log.dump(:auth_ts, transfer_spec)
                transfer_spec.deep_merge!(opt_ts) unless opt_ts.nil?
                Transfer::Spec.resolve_target_rate(transfer_spec)
                tspec_to_sync_info(transfer_spec, session, ARGS_SESSION_SCHEMA)
                if transfer_spec.key?('token')
                  # Only one session: see `async_info_from_args`
                  if transfer_spec.key?('ssh_private_key')
                    exec_spec.env[PRIVATE_KEY_ENV] = transfer_spec['ssh_private_key']
                  else
                    session['private_key_paths'] = Ascp::Installation.instance.aspera_token_ssh_key_paths(:rsa)
                  end
                end
                update_remote_dir(session, 'remote_dir', transfer_spec, remote_dir)
              end
            end
            if sync_info.key?('instance')
              Aspera.assert_type(sync_info['instance'], Hash, type: ParameterError) { 'instance' }
              instance_builder = Transfer::CommandLineBuilder.new(sync_info['instance'], ARGS_INSTANCE_SCHEMA, Transfer::CommandLineConverter)
              instance_builder.process_params
              instance_builder.add_to_exec_spec(exec_spec)
            end
            sync_info['sessions'].each do |session_params|
              Aspera.assert_type(session_params, Hash, type: ParameterError) { 'session' }
              Aspera.assert(session_params.key?('name'), 'session must contain at least: name', type: ParameterError)
              session_builder = Transfer::CommandLineBuilder.new(session_params, ARGS_SESSION_SCHEMA, Transfer::CommandLineConverter)
              session_builder.process_params
              session_builder.add_to_exec_spec(exec_spec)
            end
            Environment.secure_execute(Ascp::Installation.instance.path(:async), *exec_spec.args, env: exec_spec.env)
          end
          return
        end

        # Parse output of asyncadmin
        def parse_status(stdout)
          Log.log.trace1 { "stdout=#{stdout}" }
          result = {}
          ids = nil
          stdout.split("\n").each do |line|
            info = line.split(':', 2).map(&:lstrip)
            if info[1].eql?('')
              info[1] = ids = []
            elsif info[1].nil?
              ids.push(info[0])
              next
            end
            result[info[0]] = info[1]
          end
          return result
        end

        # Run `asyncadmin` to get status of sync session
        # @param sync_info [Hash] sync parameters in conf or args format
        # @return [Hash] parsed output of asyncadmin
        def admin_status(sync_info)
          Aspera.assert(PARAM_KEYS.any? { |k| sync_info.key?(k) }, 'At least one of `local` or `sessions` must be present in async parameters', type: ParameterError)
          arguments = [ASYNC_ADMIN_EXECUTABLE, '--quiet']
          if sync_info.key?('local')
            # `conf` format
            arguments.push("--name=#{sync_info['name']}")
            if sync_info.key?('local_db_dir')
              arguments.push("--local-db-dir=#{sync_info['local_db_dir']}")
            elsif sync_info.dig('local', 'path')
              arguments.push("--local-dir=#{sync_info.dig('local', 'path')}")
            else
              raise ParameterError, 'Missing either local_db_dir or local.path'
            end
          else
            # `args` format
            session = sync_info['sessions'].first
            arguments.push("--name=#{session['name']}")
            if session.key?('local_db_dir')
              arguments.push("--local-db-dir=#{session['local_db_dir']}")
            elsif session.key?('local_dir')
              arguments.push("--local-dir=#{session['local_dir']}")
            else
              raise ParameterError, 'Missing either local_db_dir or local_dir'
            end
          end
          stdout = Environment.secure_execute(*arguments, mode: :capture).first
          return parse_status(stdout)
        end

        # Find the local database folder based on sync_info
        # @param sync_info [Hash] sync parameters in conf or args format
        # @return [String, nil] Path to "local DB dir", i.e. folder that contains folders that contain `snap.db`
        def local_db_folder(sync_info)
          Aspera.assert(PARAM_KEYS.any? { |k| sync_info.key?(k) }, 'At least one of `local` or `sessions` must be present in async parameters', type: ParameterError)
          if sync_info.key?('local')
            # `conf` format
            if sync_info.key?('local_db_dir')
              return sync_info['local_db_dir']
            elsif (local_path = sync_info.dig('local', 'path'))
              return local_path
            else
              raise ParameterError, 'Missing either local_db_dir or local.path'
            end
          else
            # `args` format
            session = sync_info['sessions'].first
            if session.key?('local_db_dir')
              return session['local_db_dir']
            elsif session.key?('local_dir')
              return session['local_dir']
            else
              raise ParameterError, 'Missing either local_db_dir or local_dir'
            end
          end
        end

        # Parameters given to `async` that act on the local host, for a caller that restricts them (e.g. the security level of the command line).
        # In the `conf` format, a key that is not in the schema is given as is to `async`: it is listed too.
        # @param sync_info [Hash] Sync parameters, `conf` or `args` format
        # @return [Array<Array(String, Symbol, Object)>] Name of the parameter (path with dots), kind, and value. Kinds: `:unknown` (not in the schema),
        #   the level of `x-security` in the schema (`:low`: executes, or cannot be checked), and `x-local-path` in the schema: `:read` and `:write`
        #   (local file or folder that `async` reads or writes), `:sync` (the local folder that is synchronized)
        def local_parameters(sync_info)
          Aspera.assert(PARAM_KEYS.any? { |k| sync_info.key?(k) }, 'At least one of `local` or `sessions` must be present in async parameters', type: ParameterError)
          return schema_local_parameters(sync_info, CONF_SCHEMA.current, []) if sync_info.key?('local')
          Aspera.assert_type(sync_info['sessions'], Array, type: ParameterError) { 'sessions' }
          schema_local_parameters(sync_info['instance'], ARGS_INSTANCE_SCHEMA.current, ['instance']) +
            sync_info['sessions'].each_with_index.flat_map { |session, index| schema_local_parameters(session, ARGS_SESSION_SCHEMA.current, ['sessions', index]) }
        end

        # @param value  [Object] Parameters of `async`, or a part of them: an object, or a list of objects (e.g. `filters`)
        # @param schema [Hash]   Schema of `value`
        # @param path   [Array]  Keys, and indexes in lists, from the parameters to `value`
        # @return [Array<Array(String, Symbol, Object)>] See `local_parameters`
        def schema_local_parameters(value, schema, path)
          if value.is_a?(Array)
            items = schema['items']
            return [] unless items.is_a?(Hash) && items.key?('properties')
            return value.each_with_index.flat_map { |item, index| schema_local_parameters(item, items, path + [index]) }
          end
          return [] unless value.is_a?(Hash)
          value.flat_map do |key, item|
            name = (path + [key]).join('.')
            property = schema['properties']&.fetch(key.to_s, nil)
            next [[name, :unknown, item]] if property.nil?
            kind = property['x-security'] || local_path_kind(property, value)
            next [[name, kind.to_sym, item]] unless kind.nil?
            property.key?('properties') || property.key?('items') ? schema_local_parameters(item, property, path + [key]) : []
          end
        end

        # A value is a local path or not after another key of the same object, e.g. the `value` of a filter is a file or a pattern, after its `rule`.
        # It is a path unless that key has a value listed in `x-local-path-unless`: also when the key is missing, or has a value that is not known.
        # @param property [Hash] Schema of the parameter
        # @param object   [Hash] Object that has the parameter
        # @return [String, nil] `x-local-path` of the parameter if its value is a local path
        def local_path_kind(property, object)
          kind = property['x-local-path']
          return kind if kind.nil? || !property.key?('x-local-path-unless')
          not_a_path = property['x-local-path-unless'].any? do |key, values|
            values.include?(object.find { |name, _| name.to_s.eql?(key) }&.last)
          end
          not_a_path ? nil : kind
        end

        def session_name(sync_info)
          Aspera.assert(PARAM_KEYS.any? { |k| sync_info.key?(k) }, 'At least one of `local` or `sessions` must be present in async parameters', type: ParameterError)
          if sync_info.key?('local')
            # `conf` format
            return sync_info['name']
          else
            # `args` format
            return sync_info['sessions'].first['name']
          end
        end

        # @param sync_info [Hash] sync parameters in conf or args format, with the name of the session
        # @return [String] Path of the database file of the session, that may not exist
        def session_db_path(sync_info) = File.join(local_db_folder(sync_info), PRIVATE_FOLDER, session_name(sync_info), ASYNC_DB)

        # @param sync_info [Hash] sync parameters in conf or args format, with the name of the session
        # @return [String] Path of the database file of the session
        # @raise [ParameterError] If the file does not exist
        def session_db_file(sync_info)
          db_file = session_db_path(sync_info)
          Aspera.assert(File.exist?(db_file), type: ParameterError) { "Database file #{db_file} does not exist" }
          db_file
        end

        def list_db_files(local_db_dir)
          private = File.join(local_db_dir, PRIVATE_FOLDER)
          Dir.children(private).filter_map do |name|
            db_file = File.join(private, name, ASYNC_DB)
            [name, db_file] if File.exist?(db_file)
          end.to_h
        end

        # private

        # Convert `target_rate` given as a string with optional suffix (e.g. `100m`) into integer bps
        # @param params [Hash, nil] `transport` (`conf` format) or session (`args` format), modified in place
        def normalize_target_rate(params)
          params['target_rate'] = Units::Decimal.rate_string_to_bps(params['target_rate']) if params.is_a?(Hash) && params['target_rate'].is_a?(String)
        end

        # Transfer specification to synchronization information
        # tag `x-ts-name` in schema is used to map transfer spec parameters to async `sync_info`
        # @param transfer_spec [Hash] transfer specification
        # @param sync_info     [Hash] synchronization information
        # @param schema        [Hash] schema definition
        def tspec_to_sync_info(transfer_spec, sync_info, schema)
          Log.dump(:tspec_to_sync_info, transfer_spec)
          schema['properties'].each do |name, property|
            if property.key?('x-ts-name')
              tspec_param = property['x-ts-name']
              if transfer_spec.key?(tspec_param) && !sync_info.key?(name)
                sync_info[name] = property['x-ts-convert'] ? Transfer::CommandLineConverter.send(property['x-ts-convert'], transfer_spec[tspec_param]) : transfer_spec[tspec_param]
              end
            end
            if property['type'].eql?('object') && property.key?('properties')
              sync_info[name] ||= {}
              tspec_to_sync_info(transfer_spec, sync_info[name], property)
            end
          end
        end

        # Search given option in JSON Schema tree
        # @param schema [Hash]   JSON Schema tree (root or sub-tree)
        # @param path   [Array]  Path to subtree
        # @param option [String] Option to search
        # @return [Array,nil] with path/schema for that option
        def find_option(schema, path, option)
          if %w[x-cli-option x-cli-short].any? { |i| schema[i].eql?(option) }
            Log.log.debug('Special') if schema['x-cli-special']
            return [path, schema]
          end
          if schema['type'].eql?('object')
            schema['properties']&.each do |name, props|
              res = find_option(props, path + [name], option)
              return res unless res.nil?
            end
          end
          return
        end

        # `conf` value of `async` option `--exclude-dirs-older-than=MTIME`.
        # `async` reads MTIME as: digits only: time since epoch, `YYYY-MM-DDTHH:MM:SS`: UTC time, else: duration before now.
        # @param value [String] MTIME
        # @return [Hash] value of `exclude_dirs_older_than`
        def exclude_dirs_older_than_conf(value)
          value = value.gsub(/\s/, '')
          return {'absolute' => Time.at(Integer(value, 10)).utc.strftime('%Y-%m-%dT%H:%M:%SZ')} if value.match?(/\A\d+\z/)
          return {'absolute' => "#{value}Z"} if value.match?(/\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\z/)
          Log.log.warn do
            'exclude_dirs_older_than.relative_seconds: async passes it on as a time since epoch, not as a duration (async issue)'
          end
          {'relative_seconds' => Units::Duration.new(value).to_unit('s')}
        end

        # Translate `async` native command line arguments to `conf` JSON
        def args_to_conf(args)
          result = {}
          while args.any?
            option = args.shift
            if option =~ /^(--[^=]+)=(.*)$/
              option = ::Regexp.last_match(1) # "--toto"
              args.unshift(::Regexp.last_match(2))
            elsif OPTIONAL_VALUE_DEFAULTS.key?(option)
              # like `getopt`, an optional value is only taken from `--opt=value`
              args.unshift(OPTIONAL_VALUE_DEFAULTS[option])
            end
            # `async` sends the resume parameters only when resume is enabled
            (result['resume'] ||= {})['enabled'] = true if option.eql?('--support-resume')
            if option.eql?('--preserve-time') || option.eql?('-t')
              args.unshift('--preserve-creation-time') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
              option = '--preserve-modification-time'
            end
            if option.eql?('--remote') || option.eql?('-r')
              value = args.first
              if (m = SCP_REMOTE_REGEX.match(value))
                if m[:host]
                  args.shift
                  args.unshift("--host=#{m[:host]}")
                  args.unshift("--user=#{m[:user]}") if m[:user]
                  args.unshift(m[:path])
                end
              end
            end
            if option.eql?('--exclude-dirs-older-than')
              result['exclude_dirs_older_than'] = exclude_dirs_older_than_conf(args.shift.to_s)
              next
            end
            path, props = find_option(CONF_SCHEMA, [], option)
            Aspera.assert(!path.nil?) { "Option not found: #{option}" }
            last_key = path.pop
            # navigate in the current result to insert the value
            current = result
            path.each do |key|
              current[key] ||= {}
              current = current[key]
            end
            current[last_key] =
              if props['x-cli-switch']
                # a special switch sets the non-default enum value, e.g. `--continuous` sets `mode` to `continuous`
                props.key?('enum') ? (props['enum'] - [props['default']]).first : true
              elsif props.key?('x-unit')
                Units::Duration.new(args.shift.to_s).to_unit(props['x-unit'])
              elsif props['type'].eql?('integer')
                value = args.shift
                Aspera.assert(value.to_s.match?(/\A[+-]?\d+\z/), type: ParameterError) { "Option #{option}: expected an integer, got: #{value.inspect}" }
                Integer(value, 10)
              else
                args.shift
              end
          end
          return result
        end

        private

        # Run `async` with its management port, and wait for its end.
        # Parameters: same names and defaults as the agent `direct`, one that it does not have is refused.
        # @param exec_spec         [ExecSpec]      Executable, environment variables and arguments
        # @param quiet             [Boolean]       `false`: no progress if `progress` is a default choice
        # @param monitor           [Boolean]       Set to `false` to eliminate management port
        # @param spawn_timeout_sec [Integer]       Timeout for `async` spawn
        # @param management_cb     [Proc, nil]     Callback for management events
        # @param progress          [#event, nil]   Receives progress events: `event(type, session_id:, info:)`
        # @param progress_default  [Boolean]       `true` if `progress` is a default choice, not requested by the user
        # @param config_dir        [String, nil]   Folder of the command file, see `Ascp::CommandFile`
        # @param resume            [Hash]          Resume policy: validated only, `async` is not started again
        # @param others            [Hash]          Parameters without effect, see `IGNORED_AGENT_OPTIONS`
        # @raise [ArgumentError] Unknown parameter
        # @raise [Transfer::Error] `async` failed
        def run_async(
          exec_spec,
          quiet:             true,
          monitor:           true,
          spawn_timeout_sec: Ascp::ManagedProcess::SPAWN_TIMEOUT_SEC,
          management_cb:     nil,
          progress:          nil,
          progress_default:  false,
          config_dir:        nil,
          resume:            {},
          **others
        )
          unknown = others.keys - IGNORED_AGENT_OPTIONS
          raise ArgumentError, "unknown keyword#{'s' if unknown.length > 1}: #{unknown.map(&:inspect).join(', ')}" unless unknown.empty?
          Aspera.assert_type(resume, Hash) { 'resume' }
          Transfer::Resumer.new(**resume.symbolize_keys)
          progress = nil if progress_default && !quiet
          progress_events = Ascp::ProgressEvents.new { |type, **info| progress&.event(type, **info) }
          command_file = config_dir.nil? ? nil : Ascp::CommandFile.new(config_dir)
          session = {}
          progress_events.starting
          process = Ascp::ManagedProcess.new(exec_spec, monitor: monitor, spawn_timeout_sec: spawn_timeout_sec)
          process.run(state_cb: ->(state) { progress_events.started(exec_spec.exec) if state.eql?(:started) }) do |event|
            management_cb&.call(event)
            progress_events.process(session, event)
            # Commands are only for transfers of `ascp`
            command_file&.process { Log.log.warn('No transfer session') }
          end
        end
      end
      # Private stuff:
      # Schemas of the arguments of `async`, of the configuration of sync, and of the tables of the `async` database (see `Database`)
      Schema::Registry.register(Schema::Registry::SYNC_ARGS, File.join(__dir__, 'args.schema.yaml'))
      Schema::Registry.register(Schema::Registry::SYNC_CONF, File.join(__dir__, 'conf.schema.yaml'))
      Schema::Registry.register(Schema::Registry::ASYNC_TABLES, File.join(__dir__, 'async_tables.yaml'))
      # Read JSON schema and mapping to command line options
      ARGS_INSTANCE_SCHEMA = Transfer::CommandLineBuilder.read_schema(Schema::Registry::SYNC_ARGS)
      ARGS_SESSION_SCHEMA = ARGS_INSTANCE_SCHEMA.dig(*%w[properties sessions items])
      ARGS_INSTANCE_SCHEMA.dig('properties').current.delete('sessions')
      CONF_SCHEMA = Transfer::CommandLineBuilder.read_schema(Schema::Registry::SYNC_CONF)
      CMDLINE_PARAMS_KEYS = %w[instance sessions].freeze
      ASYNC_ADMIN_EXECUTABLE = 'asyncadmin'
      PRIVATE_FOLDER = "#{Environment.instance.os.eql?(Environment::OS_WINDOWS) ? '~' : '.'}private-asp".freeze
      ASYNC_DB = 'snap.db'
      PARAM_KEYS = %w[local sessions].freeze
      # `conf` format: keys of `remote` that `async` also reads from an environment variable, when absent from the configuration
      CONF_REMOTE_SECRETS_ENV = [%w[pass ASPERA_SCP_PASS], %w[token ASPERA_SCP_TOKEN]].freeze
      # Environment variable in which `async` reads the content of a private key
      PRIVATE_KEY_ENV = 'ASPERA_SCP_KEY'

      private_constant :ARGS_INSTANCE_SCHEMA, :ARGS_SESSION_SCHEMA, :CMDLINE_PARAMS_KEYS, :ASYNC_ADMIN_EXECUTABLE, :PRIVATE_FOLDER, :ASYNC_DB, :PARAM_KEYS, :CONF_REMOTE_SECRETS_ENV, :PRIVATE_KEY_ENV
    end
  end
end
