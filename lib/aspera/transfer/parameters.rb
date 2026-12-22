# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require_relative '../assert'
require_relative '../exec_spec'
require_relative 'command_line_builder'
require_relative '../temp_file_manager'
require_relative 'error'
require_relative 'spec'
require_relative 'command_line_converter'
require_relative '../ascp/installation'
require_relative '../rest'
require_relative '../rainbow'
require 'securerandom'
require 'base64'
require 'json'
require 'fileutils'
require 'openssl'
using Rainbow

module Aspera
  module Transfer
    # Translate transfer specification to `ascp` parameter list
    class Parameters
      HTTP_FALLBACK_ACTIVATION_VALUES = [Spec::HTTP_FALLBACK_TRUE, Spec::HTTP_FALLBACK_FORCE].freeze

      class << self
        # temp file list files are created here
        def file_list_folder=(value)
          @file_list_folder = value
          return if @file_list_folder.nil?
          FileUtils.mkdir_p(@file_list_folder)
          TempFileManager.instance.cleanup_expired(@file_list_folder)
        end

        # Temp folder for file lists, must contain only file lists
        # because of garbage collection takes any file there
        # this could be refined, as, for example, on macos, temp folder is already user specific
        def file_list_folder
          @file_list_folder ||= TempFileManager.instance.new_dir_path_global('asession_filelists')
        end

        # Check whether a file list option is already present in the `ascp` argument list
        # @param ascp_args [Array, nil] `ascp` arguments
        # @return [Boolean] true if a file list option is present
        def ascp_args_file_list?(ascp_args)
          ascp_args&.any? { |i| FILE_LIST_OPTIONS.include?(i) }
        end
      end

      # @param job_spec        [Hash]          Transfer specification
      # @param ascp_args       [Array]         Other `ascp` args
      # @param wss             [Boolean]       `true`: if both SSH and wss in ts: prefer wss
      # @param quiet           [Boolean]       Remove `ascp` progress bar if `true`
      # @param file_list       [Boolean]       `true`: provide source list via a temp file, `false`: place directly on command line
      # @param client_ssh_key  [:rsa,:dsa]     Type of Aspera Client SSH key to use.
      # @param trusted_certs   [Array<String>] List of path to trusted certificates stores when using WSS
      # @param check_ignore_cb [Proc]          Callback to check if WSS connection shall ignore certificate validity
      def initialize(
        job_spec,
        ascp_args:       nil,
        wss:             true,
        quiet:           true,
        file_list:       true,
        trusted_certs:   nil,
        client_ssh_key:  nil,
        check_ignore_cb: nil
      )
        @job_spec = job_spec
        Aspera.assert_type(@job_spec, Hash)
        @ascp_args = ascp_args.nil? ? [] : ascp_args
        Aspera.assert_array_all(@ascp_args, String, type: ParameterError) { 'ascp_args' }
        @wss = wss
        @quiet = quiet
        @file_list = file_list
        @trusted_certs = trusted_certs.nil? ? [] : trusted_certs
        Aspera.assert_type(@trusted_certs, Array, type: ParameterError) { 'trusted_certs' }
        @client_ssh_key = client_ssh_key.nil? ? :rsa : client_ssh_key.to_sym
        Aspera.assert_values(@client_ssh_key, Ascp::Installation::CLIENT_SSH_KEY_OPTIONS, type: ParameterError) { 'client_ssh_key' }
        @check_ignore_cb = check_ignore_cb
        @builder = CommandLineBuilder.new(@job_spec, Spec::SCHEMA, CommandLineConverter)
        # temporary files used by `ascp`: given to the agent in the ExecSpec
        @temp_files = []
      end

      # Place source files on command line or in a temp file list, controlled by @file_list and file_list_folder
      # @return [Array<String>] Sources to place on the command line as operands (empty if in a file list)
      def process_file_list
        # is the file list provided through ascp parameters?
        ascp_file_list_provided = self.class.ascp_args_file_list?(@ascp_args)
        # set if paths is mandatory in ts
        @builder.required('paths', !@job_spec.key?('keepalive') && !ascp_file_list_provided)
        # get paths in transfer spec (after setting if it is mandatory)
        ts_paths_array = @builder.read_param('paths')
        file_list_option = nil
        sources = []
        # transfer spec contains paths ?
        if !ts_paths_array.nil?
          Aspera.assert(!ascp_file_list_provided, 'file list provided both in transfer spec and ascp file list. Remove one of them.', type: ParameterError)
          Aspera.assert(ts_paths_array.all? { |i| i.key?('source') }, "All elements of paths must have a 'source' key", type: ParameterError)
          is_pair_list = ts_paths_array.any? { |i| i.key?('destination') }
          Aspera.assert(!(is_pair_list && !ts_paths_array.all? { |i| i.key?('destination') }), type: ParameterError) { "All elements of paths must be consistent with 'destination' key" }
          if !@file_list || self.class.file_list_folder.nil?
            Aspera.assert(!is_pair_list, 'file pair list is not supported when file list folder is not set', type: ParameterError)
            # not safe for special characters ? (maybe not, depends on OS)
            Log.log.debug('placing source file list on command line (no file list file)')
            sources = ts_paths_array.map { |i| i['source'].to_s }
          else
            # safer option: generate a file list file if there is storage defined for it
            if is_pair_list
              file_list_option = '--file-pair-list'
              lines = ts_paths_array.each_with_object([]) { |e, m| m.push(e['source'], e['destination']) }
            else
              file_list_option = '--file-list'
              lines = ts_paths_array.map { |i| i['source'] }
            end
            # One path per line: a line break would add a path, or shift the pairs of a pair list
            Aspera.assert(lines.none? { |i| i.to_s.match?(/[\r\n]/) }, type: ParameterError) { 'paths: a source or destination cannot contain a line break' }
            file_list_file = TempFileManager.instance.new_file_path_in_folder(self.class.file_list_folder)
            @temp_files.push(file_list_file)
            Log.dump(:file_list, lines)
            File.write(file_list_file, lines.join("\n"), encoding: 'UTF-8')
            Log.log.debug { "#{file_list_option}=\n#{File.read(file_list_file)}".red }
          end
        end
        @builder.add_command_line_options("#{file_list_option}=#{file_list_file}") unless file_list_option.nil?
        return sources
      end

      # @return [Array<String>] the list of certificates (option `-i`) to use when token/ssh or wss are used
      def remote_certificates
        certificates_to_use = []
        # Certificate authority given for Web Socket, read in any case (not used without Web Socket)
        wss_cert_auth_path = @builder.read_param('wss_cert_auth_path')
        # use web socket secure for session ?
        if @builder.read_param('wss_enabled') && (@wss || !@job_spec.key?('fasp_port'))
          # by default use web socket session if available, unless removed by user
          @builder.add_command_line_options('--ws-connect')
          # TODO: option to give order ssh,ws (legacy http is implied by ssh)
          # This will need to be cleaned up in aspera core
          @job_spec['ssh_port'] = @builder.read_param('wss_port')
          @job_spec.delete('fasp_port')
          @job_spec.delete('sshfp')
          # Certificate authority of the transfer spec, else the CA bundle of Ruby, see env var SSL_CERT_FILE / SSL_CERT_DIR
          certificates_to_use.push(wss_cert_auth_path) unless wss_cert_auth_path.nil?
          certificates_to_use.concat(@trusted_certs)
          # ignore cert for wss ?
          if @check_ignore_cb&.call(@job_spec['remote_host'], @job_spec['wss_port'])
            wss_cert_file = TempFileManager.instance.new_file_path_global('wss_cert')
            @temp_files.push(wss_cert_file)
            wss_url = "https://#{@job_spec['remote_host']}:#{@job_spec['wss_port']}"
            File.write(wss_cert_file, Rest.remote_certificate_chain(wss_url))
            # place in front, as more priority
            certificates_to_use.unshift(wss_cert_file)
          end
          # when wss is used, only first `-i` is used... Hum...
          certificates_to_use = [certificates_to_use.first] unless certificates_to_use.empty?
        else
          # remove unused parameter (avoid warning)
          @job_spec.delete('wss_port')
          # add SSH bypass keys when authentication is token and no auth is provided
          if @job_spec.key?('token') && !@job_spec.key?('remote_password') && !@job_spec.key?('ssh_private_key')
            # @job_spec['remote_password'] = Ascp::Installation.instance.ssh_cert_uuid # not used: no passphrase
            certificates_to_use.concat(Ascp::Installation.instance.aspera_token_ssh_key_paths(@client_ssh_key))
          end
        end
        return certificates_to_use
      end

      # Translate transfer spec to env vars and command line arguments for `ascp`
      def ascp_args
        exec_spec = Aspera::ExecSpec.new(exec: :ascp)

        # Special cases
        @job_spec.delete('source_root') if @job_spec.key?('source_root') && @job_spec['source_root'].empty?

        # Notify multi-session was already used, anyway it was deleted by agent direct
        Aspera.assert(!@builder.read_param('multi_session'), 'multi_session already consumed, must not be set here')

        # Add ssh or wss certificates
        # (reverse, to keep order, as we unshift)
        remote_certificates&.reverse_each do |cert|
          exec_spec.args.unshift('-i', cert)
        end

        case (delete_source = @builder.read_param('delete_source'))
        when true
          DELETE_EQUIV.each { |i| @job_spec[i] = true }
        when false
          DELETE_EQUIV.each { |i| @job_spec.delete(i) }
        when nil
        else Aspera.error_unexpected_value(delete_source) { 'delete_source' }
        end

        # process parameters as specified in table
        @builder.process_params

        # Arguments of the external `ssh`: one option each, value attached, as an argument usually starts with `-`
        if (ssh_args = @builder.read_param('ssh_args'))
          Aspera.assert_array_all(ssh_args, String, type: ParameterError) { 'ssh_args' }
          ssh_args.each { |arg| @builder.add_command_line_options("--ssh-arg=#{arg}") }
        end

        # Include and exclude rules, in the order of the list: `ascp` applies the first that matches
        if (filters = @builder.read_param('filters'))
          Spec.filter_rules(filters).each { |kind, pattern| @builder.add_command_line_options(FILTER_OPTIONS.fetch(kind), pattern) }
        end

        # Proxy of the HTTP fallback: option and environment variables of its fields in the schema
        if (fallback_proxy = @builder.read_param('http_fallback_proxy'))
          Aspera.assert_type(fallback_proxy['url'], String, type: ParameterError) { 'http_fallback_proxy.url' }
          Spec::SCHEMA.current['properties']['http_fallback_proxy']['properties'].each do |key, node|
            next unless fallback_proxy.key?(key)
            if node.key?('x-cli-envvar')
              exec_spec.env[node['x-cli-envvar']] = fallback_proxy[key]
            else
              @builder.add_command_line_options(node['x-cli-option'], fallback_proxy[key])
            end
          end
        end

        # One HTTP fallback port (`-t`): HTTPS port if the transfer is encrypted, as the Node API does
        http_port = @builder.read_param('http_fallback_port')
        https_port = @builder.read_param('https_fallback_port')
        fallback_port = https_port.nil? || @job_spec['cipher'].eql?(Spec::CIPHER_NONE) ? http_port : https_port
        @builder.add_command_line_options('-t', fallback_port) unless fallback_port.nil?

        base64_destination = false
        use_ascp4 = @builder.read_param('use_ascp4')
        # Options of `ascp4` only: ignored by `ascp`, as the Node API does
        ASCP4_ONLY.each do |name|
          value = @builder.read_param(name)
          next if value.nil?
          if use_ascp4
            @builder.add_command_line_options("#{Spec::SCHEMA.current['properties'][name]['x-cli-option']}=#{value}")
          else
            Log.log.warn { "Transfer spec parameter #{name} is ignored: only with use_ascp4" }
          end
        end
        # symbol must be index of Ascp::Installation.paths
        if use_ascp4
          exec_spec.exec = :ascp4
        else
          exec_spec.exec = :ascp
          base64_destination = true
        end
        # destination will be base64 encoded, put this before source path arguments
        @builder.add_command_line_options('--dest64') if base64_destination
        # optional arguments, at the end to override previous ones (to allow override)
        @builder.add_command_line_options(@ascp_args)
        # get list of source files to transfer: in a file list option, or as operands
        sources = process_file_list
        # process destination folder
        destination_folder = @builder.read_param('destination_root') || '/'
        # ascp4 does not support base64 encoding of destination
        destination_folder = Base64.strict_encode64(destination_folder) if base64_destination
        # destination MUST be last command line argument to ascp
        operands = sources + [destination_folder]
        if use_ascp4
          # Not verified that `ascp4` supports `--`: an operand that starts with `-` would be an option
          operands.each do |operand|
            Aspera.assert(!operand.start_with?('-'), type: ParameterError) { "ascp4: a source or destination_root cannot start with '-': #{operand}" }
          end
        else
          # End of options: a source or destination that starts with `-` is a path, not an option (e.g. --ssh-arg)
          @builder.add_command_line_options('--')
        end
        @builder.add_command_line_options(operands)
        @builder.add_to_exec_spec(exec_spec)
        exec_spec.args.unshift('-q') if @quiet
        # add fallback cert and key as arguments if needed
        if HTTP_FALLBACK_ACTIVATION_VALUES.include?(@job_spec['http_fallback'])
          exec_spec.args.unshift('-Y', Ascp::Installation.instance.path(:fallback_private_key))
          exec_spec.args.unshift('-I', Ascp::Installation.instance.path(:fallback_certificate))
        end
        # disable redis in client, only for ascp, this makes ascp4 fail
        exec_spec.env['ASPERA_TEST_REDIS_DISABLE'] = 'true' if exec_spec.exec.eql?(:ascp)
        exec_spec.temp_files.concat(@temp_files)
        Log.log.debug { "ascp args: #{exec_spec}" }
        return exec_spec
      end
      DELETE_EQUIV = %w[remove_after_transfer remove_empty_directories remove_empty_source_directory].freeze
      # `ascp` options to provide a file list
      FILE_LIST_OPTIONS = ['--file-list', '--file-pair-list'].freeze
      # Parameters given to `ascp4` only
      ASCP4_ONLY = %w[compression read_threads write_threads].freeze
      # `ascp` option of each kind of rule of `filters`
      FILTER_OPTIONS = {'include' => '-N', 'exclude' => '-E'}.freeze
      private_constant :DELETE_EQUIV, :FILE_LIST_OPTIONS, :ASCP4_ONLY, :FILTER_OPTIONS
    end
  end
end
