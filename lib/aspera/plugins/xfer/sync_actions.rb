# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../sync/operations'
require_relative '../../assert'
require_relative '../../environment'
require_relative '../../standard_input'
require 'pathname'

module Aspera
  module Plugins
    module Xfer
      # Helpers shared by plugins that expose Aspera Sync (async) operations.
      # Provides DSL registration, argument-to-sync-info conversion, and action methods.
      module SyncActions
        # Translate state id (int) to string
        STATE_STR = (['Nil'] +
          (1..18).map { |i| "P(#{i})" } +
          %w[Syncd Error Confl Pconf] +
          (23..24).map { |i| "P(#{i})" }).freeze
        # Positional arguments of sync transfer commands (push/pull/bidi): the positional `path` is the local folder (push, bidi)
        # or the remote path (pull), so it is not declared as a local path here (the local side is checked when the transfer starts).
        PATH_AND_INFO_ARGS = [{name: :path, description: 'Local folder (push, bidi) or remote folder (pull)', complete: :folder, access: :none}, {name: :sync_info, description: 'Sync settings, in conf or args format', type: Hash, mandatory: false, default: {}}].freeze
        # Positional arguments of sync admin commands: the positional `path` is always the local database folder, read to show its state.
        ADMIN_PATH_AND_INFO_ARGS = [{name: :path, description: 'Local folder of the sync database', complete: :folder, access: :read}, {name: :sync_info, description: 'Settings of the session, e.g. its name', type: Hash, mandatory: false, default: {}}].freeze
        # Argument of `sync logs`: the async log files to analyze, read locally (default: the local async log)
        SYNC_LOG_ARGS = [{
          name:        :paths,
          description: 'async log files (gzip supported), folders, or `-` for standard input (default: the local async log)',
          multiple:    true,
          mandatory:   false,
          complete:    :file,
          access:      :read,
          stdin:       true
        }].freeze
        # When a plugin class includes SyncActions, register the :sql option
        # in that class's DSL registry so Base#initialize auto-declares it,
        # and add the class-level DSL methods of ClassMethods.
        class << self
          def included(base)
            # Raw SQL appended to the queries of the admin commands: executes code (e.g. `VACUUM INTO` writes a file), allowed at level `low` only
            base.option(:sql, description: 'SQL suffix appended to sqlite3 queries for admin subcommands (e.g. WHERE clause)', security: :low)
            base.extend(ClassMethods)
          end
        end

        # Class-level DSL methods added to the plugin class that includes SyncActions.
        module ClassMethods
          # DSL class method: declare the `sync admin` node and its 7 leaf commands.
          # @param parent [Symbol, Array<Symbol>] path relative to current scope, e.g. :admin
          def sync_admin_commands(parent)
            commands_under(parent, description: 'Manage sync database (admin operations)') do
              command(
                :find, description: 'Find sync database files', arguments: [{name: :path, description: 'Folder to search for sync databases', complete: :folder, access: :read}],
                action: lambda do |path:, **|
                  dbs = readable_db_files(path)
                  Cli::Result::ObjectList.new(dbs.keys.map { |n| {name: n, path: dbs[n]} })
                end
              )
              command(
                :status, description: 'Show sync session status', arguments: ADMIN_PATH_AND_INFO_ARGS,
                action: ->(path:, sync_info: {}, **) { Cli::Result::SingleObject.new(Sync::Operations.admin_status(admin_sync_info(path: path, sync_info: sync_info))) }
              )
              command(
                :meta, description: 'Show sync session metadata', arguments: ADMIN_PATH_AND_INFO_ARGS,
                action: lambda do |path:, sync_info: {}, **|
                  require_relative '../../sync/database'
                  Cli::Result::SingleObject.new(db_from_args(path: path, sync_info: sync_info).meta(options.get_option(:sql)))
                end
              )
              command(
                :counters, description: 'Show sync counters', arguments: ADMIN_PATH_AND_INFO_ARGS,
                action: lambda do |path:, sync_info: {}, **|
                  require_relative '../../sync/database'
                  Cli::Result::SingleObject.new(db_from_args(path: path, sync_info: sync_info).counters(options.get_option(:sql)))
                end
              )
              command(:file_info, description: 'Show per-file sync state', arguments: ADMIN_PATH_AND_INFO_ARGS, action: :action_sync_admin_file_info)
              command(
                :overview, description: 'Show sync database overview', arguments: ADMIN_PATH_AND_INFO_ARGS,
                action: lambda do |path:, sync_info: {}, **|
                  require_relative '../../sync/database'
                  Cli::Result::ObjectList.new(db_from_args(path: path, sync_info: sync_info).overview, fields: %w[table name type])
                end
              )
              command(
                :query, description: 'Execute a raw SQL query', arguments: ADMIN_PATH_AND_INFO_ARGS,
                action: lambda do |path:, sync_info: {}, **|
                  require_relative '../../sync/database'
                  Cli::Result.auto(db_from_args(path: path, sync_info: sync_info).execute(options.get_option(:sql, mandatory: true)))
                end
              )
            end
          end

          # DSL class method: declare the `sync logs` command (analysis of async log files).
          # @param name [Symbol, Array<Symbol>] command path relative to current scope, e.g. :logs
          def sync_logs_command(name)
            command(name, description: 'Analyze async log files: conflicts, errors, and session lifecycle', arguments: SYNC_LOG_ARGS, action: :action_sync_logs)
          end
        end

        # Convert path + sync_info to internal `sync_info` format.
        # The resulting sync_info has `args` format only if it contains one of the `sessions` or `instance` keys.
        # It has the `conf` format (default) otherwise.
        # If the `conf` format is detected, then both `local` and `remote` keys are set.
        # @param path      [String]          local/remote path
        # @param sync_info [Hash]            extra sync info (may be empty)
        # @param direction [Symbol,NilClass] one of DIRECTIONS, or nil for admin commands
        # @return [Hash] sync info
        def async_info_from_args(path:, sync_info: {}, direction: nil)
          # Completed here: not in the default value of the argument, shared by all the commands of the process
          sync_info = sync_info.dup
          # is the positional path a remote path ?
          path_is_remote = direction.eql?(:pull)
          if sync_info.key?('sessions') || sync_info.key?('instance')
            # `args`
            sync_info['sessions'] ||= [{}]
            Aspera.assert(sync_info['sessions'].length == 1, 'Only one session is supported', type: Cli::BadArgument)
            session = sync_info['sessions'].first
            dir_key = path_is_remote ? 'remote_dir' : 'local_dir'
            Aspera.assert(!session.key?(dir_key), type: Cli::BadArgument) { "Parameter #{dir_key} shall not be in sync_info" }
            session[dir_key] = path
            if direction
              dir_key = path_is_remote ? 'local_dir' : 'remote_dir'
              Aspera.assert(!session.key?(dir_key), type: Cli::BadArgument) { "Parameter #{dir_key} shall not be in sync_info" }
              session[dir_key] = transfer.destination_folder(path_is_remote ? Aspera::Transfer::Spec::DIRECTION_RECEIVE : Aspera::Transfer::Spec::DIRECTION_SEND)
              local_remote = %w[local remote].map { |i| session["#{i}_dir"] }
            end
          else
            # `conf`
            session = sync_info
            dir_key = path_is_remote ? 'remote' : 'local'
            session[dir_key] ||= {}
            Aspera.assert(!session[dir_key].key?('path'), type: Cli::BadArgument) { "Parameter #{dir_key}.path shall not be in sync_info" }
            session[dir_key]['path'] = path
            if direction
              dir_key = path_is_remote ? 'local' : 'remote'
              session[dir_key] ||= {}
              Aspera.assert(!session[dir_key].key?('path'), type: Cli::BadArgument) { "Parameter #{dir_key}.path shall not be in sync_info" }
              session[dir_key]['path'] = transfer.destination_folder(path_is_remote ? Aspera::Transfer::Spec::DIRECTION_RECEIVE : Aspera::Transfer::Spec::DIRECTION_SEND)
              local_remote = %w[local remote].map { |i| session[i]['path'] }
            end
            # `conf` is quiet by default
            session['quiet'] = false if !session.key?('quiet') && Environment.terminal?
          end
          if direction
            Aspera.assert(!session.key?('direction'), type: Cli::BadArgument) { 'direction shall not be in sync_info' }
            session['direction'] = direction.to_s
            # generate name if not provided by user
            if !session.key?('name')
              safe_char = Environment.instance.safe_filename_character
              # from async man page:
              # -N : can contain only ASCII alphanumeric, hyphen, and underscore characters
              session['name'] = Environment.instance.sanitized_filename(
                ([direction.to_s] + local_remote).map do |value|
                  Pathname(value).each_filename.to_a.last(2).join(safe_char)
                end.join(safe_char).gsub(/[^A-Za-z0-9_-]/, safe_char)
              )
            end
          end
          sync_info
        end

        # Sync info of an admin command, which reads the database of the session (directly, or by `asyncadmin`).
        # The database is in the folder given by the argument `path`, or by `sync_info` (`local_db_dir`): that folder is checked against the security level,
        # as the argument (`access: :read`), and so is the database file of the session when it is named (a name can contain `..`, a folder can be a symbolic link).
        # @param path      [String] local path, checked against the security level
        # @param sync_info [Hash]   extra sync info (may be empty)
        # @return [Hash] sync info
        def admin_sync_info(path:, sync_info:)
          sync_info = async_info_from_args(path: path, sync_info: sync_info)
          security = Cli::Security.instance
          security.readable_path(Sync::Operations.local_db_folder(sync_info))
          security.readable_path(Sync::Operations.session_db_path(sync_info)) unless Sync::Operations.session_name(sync_info).nil?
          sync_info
        end

        # Database files of the sync sessions in a folder, that can be read at the security level
        # (the folder of the databases, of a session, or a database file can be a symbolic link).
        # @param local_db_dir [String] folder of the databases, checked against the security level
        # @return [Hash{String => String}] name of session => database file
        def readable_db_files(local_db_dir)
          security = Cli::Security.instance
          Sync::Operations.list_db_files(security.readable_path(local_db_dir)).select { |_, file| security.readable_path?(file) }
        end

        # Provide database object from path + sync_info for admin ops
        # @param path      [String] local path
        # @param sync_info [Hash]   extra sync info (may be empty)
        def db_from_args(path:, sync_info: {})
          sync_info = admin_sync_info(path: path, sync_info: sync_info)
          session = sync_info.key?('sessions') ? sync_info['sessions'].first : sync_info
          # if name not provided, check in db folder if there is only one name
          if !session.key?('name')
            local_db_dir = Sync::Operations.local_db_folder(sync_info)
            dbs = readable_db_files(local_db_dir)
            Aspera.assert(dbs.length == 1, type: Cli::BadArgument) { "#{dbs.length} session found in #{local_db_dir}, please provide a name" }
            session['name'] = dbs.keys.first
          end
          Sync::Database.new(Sync::Operations.session_db_file(sync_info))
        end

        def action_sync_admin_file_info(path:, sync_info: {}, **)
          require_relative '../../sync/database'
          result = db_from_args(path: path, sync_info: sync_info).file_info(options.get_option(:sql))
          result.each do |r|
            r['sstate'] = SyncActions::STATE_STR[r['state']] if r['state']
          end
          Cli::Result::ObjectList.new(result, fields: %w[sstate record_id f_meta_path message])
        end

        # Analyze async log files: the notable events (conflicts, errors, session lifecycle).
        # @param paths [Array<String, StandardInput>, nil] log files, folders, or the standard input (`-`); already checked against the security level (`access: :read`).
        #   When not given, the local async log is read (also checked against the security level).
        def action_sync_logs(paths: nil, **)
          require_relative '../../sync/log_parser'
          files =
            if paths.nil? || paths.empty?
              default = Sync::LogParser.default_log_paths.map { |path| Cli::Security.instance.readable_path(path) }
              Aspera.assert(!default.empty?, type: Cli::BadArgument) { "No async log found at the default location (#{Sync::LogParser.default_location_hint}); give a path" }
              default
            else
              paths
            end
          files.each do |file|
            Aspera.assert(file.is_a?(StandardInput) || File.exist?(file), type: Cli::BadArgument) { "No such file or folder: #{file}" }
          end
          Cli::Result::ObjectList.new(Sync::LogParser.notable_events(files, readable: Cli::Security.instance.method(:readable_path?)), fields: Sync::LogParser::FIELDS)
        end

        # A sync runs the local `async` on local folders, with the parameters of the client: at level `medium`, those that act on the local host are
        # restricted as for a transfer (see `Cli::Security`, and `Sync::Operations.local_parameters` for the kinds of parameters):
        # - the local folder is read in `allowed_paths` (pushed), written in `writable_paths` (pulled, or its files removed once pushed)
        # - the database of the session is written in `writable_paths`: `local_db_dir`, by default the local folder
        # - another local path is read in `allowed_paths` or written in `writable_paths`
        # - a parameter that executes (e.g. raw arguments of `ascp`) or cannot be checked, and a key that is not a known parameter (given as is to `async`), are refused
        # - symbolic links are neither followed outside when pushed, nor created when pulled
        # @param sync_info [Hash] Parameters of `async`, with the local folder and the direction; `symbolic_links` is set to `skip` if needed
        # @return [nil]
        # @raise [Cli::BadArgument] If a parameter is refused at the current level
        def check_sync_local_access(sync_info)
          security = Cli::Security.instance
          return if security.level.eql?(:low)
          session = sync_info.key?('sessions') ? sync_info['sessions'].first : sync_info
          direction = Sync::Operations.direction_sym(session)
          # Local files are changed: received, or removed once sent
          written = !direction.eql?(:push) || session['remove_after_transfer']
          Sync::Operations.local_parameters(sync_info).each do |name, kind, value|
            what = "sync_info: #{name}"
            sync_local_paths(what, value) do |path|
              case kind
              when :unknown then security.check_level(:low, "#{what}: not a known parameter of async")
              when :low then security.check_level(:low, what)
              when :read then security.readable_path(path)
              when :write then security.writable_path(path)
              when :sync
                security.readable_path(path) unless direction.eql?(:pull)
                security.writable_path(path) if written
              else Aspera.error_unexpected_value(kind) { what }
              end
            end
          end
          sync_local_paths('sync_info: local_db_dir (database of the session, by default in the local folder)', Sync::Operations.local_db_folder(sync_info)) { |path| security.writable_path(path) }
          check_sync_links(session, direction) if sync_info.key?('local')
          nil
        end

        # @param what  [String] Name of the parameter, for the error message
        # @param value [Object] Value of the parameter: a path, or a list of paths, else given once as is
        # @yieldparam path [Object] Each path, or the value
        # @raise [Cli::BadArgument] The error of the block, with the name of the parameter
        def sync_local_paths(what, value, &block)
          (value.is_a?(Array) && value.all?(String) ? value : [value]).each(&block)
        rescue Cli::BadArgument => e
          raise if e.message.start_with?(what)
          raise Cli::BadArgument, "#{what}: #{e.message}"
        end

        # Symbolic links of a sync in `conf` format, at level `medium`: `follow` sends the file that a link of the local folder leads to, maybe outside of
        # `allowed_paths`, and `copy` (the default of `async`, except on Windows) creates in the local folder the links of the remote folder, which lead anywhere.
        # @param session   [Hash]   Parameters of `async`: `symbolic_links` is set to `skip` when links would be created by default
        # @param direction [Symbol] Direction of the sync
        # @raise [Cli::BadArgument] If the handling of links is refused for this direction
        def check_sync_links(session, direction)
          refused = {push: %w[follow], pull: %w[copy], bidi: %w[follow copy]}.fetch(direction)
          policy = session['symbolic_links']
          Cli::Security.instance.check_level(:low, "sync_info: symbolic_links: #{policy} (#{direction}: use skip)") if refused.include?(policy)
          session['symbolic_links'] = 'skip' if policy.nil? && refused.include?('copy')
        end

        # Execute a sync transfer for a given direction.
        # @param direction [Symbol]    one of Sync::Operations::DIRECTIONS (:push, :pull, :bidi)
        # @param path      [String]    local or remote path (depends on direction)
        # @param sync_info [Hash]      extra sync configuration (may be empty)
        # @yieldparam args [Array]     direction, local folder, remote folder
        # @yieldreturn     [Hash]      transfer spec
        def run_sync_transfer(direction, path:, sync_info: {})
          # Not a transfer of `TransferAgent`: the sync session runs the local `async` program on a local folder, so it is refused at level `high`,
          # as an agent that runs on the local host (see `Cli::Security` and `TransferAgent`).
          Cli::Security.instance.check_level(:medium, 'sync (local async)')
          transfer.assert_no_dry_run
          sync_info = async_info_from_args(path: path, sync_info: sync_info, direction: direction)
          check_sync_local_access(sync_info)
          Sync::Operations.start(sync_info, transfer.user_transfer_spec, agent_options: transfer.sync_agent_options) do |*args|
            yield(*args).tap { |transfer_spec, _remote_dir| transfer.check_sync_credentials(transfer_spec, sync_info) }
          end
          Cli::Result::Success.new
        end
      end
    end
  end
end
