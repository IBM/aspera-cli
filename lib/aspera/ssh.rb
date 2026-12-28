# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'
require_relative 'log'
require_relative 'environment'
require_relative 'rest/parameters'
require 'delegate'

module Aspera
  # A simple wrapper around Net::SSH
  # executes one command and get its result from stdout
  class Ssh
    # Raised when the remote command fails or cannot be started
    # @api public
    class Error < Aspera::Error
    end

    # Logger given to `Net::SSH`: an unreadable default public key file (e.g. empty certificate) is a warning, not an error
    # (authentication continues with other methods, and `Net::SSH` logs it as an error)
    class NetSshLogger < SimpleDelegator
      # Message of `Net::SSH` for a public key file that cannot be loaded
      PUBLIC_KEY_ERROR = /^could not load public key file /

      # Same as `Logger#add`, with severity `WARN` for `PUBLIC_KEY_ERROR` (other messages unchanged)
      def add(severity, message = nil, progname = nil, &block)
        if message.nil? && block
          message = yield
          block = nil
        end
        if message.is_a?(String)
          message = Environment.to_utf8(message)
          severity = ::Logger::WARN if severity.eql?(::Logger::ERROR) && message.match?(PUBLIC_KEY_ERROR)
        end
        super(severity, message, progname, &block)
      end
    end
    private_constant :NetSshLogger
    # Regexp matching ecdsa/ecdh-sha2 algorithm names (JRuby workaround)
    EXCLUDE_ECDSHA2 = /^ecd(sa|h)-sha2/

    class << self
      # Load `Net::SSH`, and deactivate the keys and algorithms not to be used.
      # Only when a command is executed: the library is slow to load, and most commands of `ascli` do not use it.
      # @return [nil]
      def load_library
        return if @library_loaded
        require 'net/ssh'
        # Deactivate ed25519 private keys from SSH identities if requested (ed25519 is natively supported by net-ssh 8 using OpenSSL)
        disable_ed25519_keys if ENV.fetch('ASCLI_ENABLE_ED25519', 'true').eql?('false')
        # Deactivate ecdsa algorithms with JRuby, as it usually causes problems
        disable_ecd_sha2_algorithms if defined?(JRUBY_VERSION) && ENV.fetch('ASCLI_ENABLE_ECDSHA2', 'false').eql?('false')
        @library_loaded = true
        nil
      end

      # Removes ed25519 keys from the default identity list used by Net::SSH.
      # Called when explicitly disabled via `ASCLI_ENABLE_ED25519=false`.
      # @return [void]
      def disable_ed25519_keys
        Log.log.debug('Disabling SSH ed25519 user keys')
        require 'net/ssh'
        old_verbose = $VERBOSE
        $VERBOSE = nil
        Net::SSH::Authentication::Session.class_eval do
          define_method(:default_keys) do
            %w[.ssh .ssh2].product(%w[rsa dsa ecdsa]).map { "~/#{_1}/id_#{_2}" }.freeze
          end
          private(:default_keys)
        end
        $VERBOSE = old_verbose
      end

      # Returns Net::SSH option overrides that exclude all ecdsa/ecdh-sha2 algorithms.
      # Merge the result into `ssh_options` passed to {Ssh#initialize} to avoid
      # mutating Net::SSH internal constants.
      # @return [Hash{Symbol => Array<String>}] `:host_key` and `:kex` filtered lists
      def no_ecd_sha2_options
        Log.log.debug('Building SSH options without ecdsa/ecdh-sha2')
        require 'net/ssh'
        {
          host_key: Net::SSH::Transport::Algorithms::ALGORITHMS[:host_key].reject { |a| a.match?(EXCLUDE_ECDSHA2) },
          kex:      Net::SSH::Transport::Algorithms::ALGORITHMS[:kex].reject {      |a| a.match?(EXCLUDE_ECDSHA2) }
        }
      end

      # Mutates Net::SSH internal algorithm lists to remove ecdsa/ecdh-sha2 entries globally.
      # Kept for backwards compatibility and JRuby usage; prefer {no_ecd_sha2_options} for new code.
      # @return [void]
      def disable_ecd_sha2_algorithms
        Log.log.debug('Disabling SSH ecdsa (global)')
        require 'net/ssh'
        Net::SSH::Transport::Algorithms::ALGORITHMS.each_value { |a| a.reject! { |a| a.match?(EXCLUDE_ECDSHA2) } }
        Net::SSH::KnownHosts::SUPPORTED_TYPE.reject! { |t| t.match?(EXCLUDE_ECDSHA2) }
      end
    end
    # @param host        [String]            remote server address
    # @param username    [String]            SSH user name
    # @param ssh_options [Hash{Symbol => Object}] options forwarded to `Net::SSH.start`
    #   (see {https://net-ssh.github.io/net-ssh/classes/Net/SSH.html#method-c-start Net::SSH.start}).
    #   Defaults are injected for `:logger`, `:verbose`, and `:use_agent` if absent.
    # @api public
    def initialize(host, username, ssh_options)
      Aspera.assert_type(host, String)
      Aspera.assert_type(username, String)
      Aspera.assert_type(ssh_options, Hash)
      Aspera.assert_hash_all(ssh_options, Symbol, nil)
      @host = host
      @username = username
      @ssh_options = ssh_options.dup
      @ssh_options[:logger] = NetSshLogger.new(Log.log) unless @ssh_options.key?(:logger)
      @ssh_options[:verbose] = :warn unless @ssh_options.key?(:verbose)
      # @ssh_options[:verbose] = :debug
      @ssh_options[:use_agent] = false unless @ssh_options.key?(:use_agent)
      Log.log.debug { "ssh:#{@username}@#{@host}" }
      Log.dump(:ssh_options, @ssh_options)
    end

    # Executes a single command on the remote host over a new SSH session.
    # @param cmd   [String]      shell command to execute remotely
    # @param input [String, nil] data written to the command's stdin, or `nil`
    # @return [String] concatenated stdout of the remote command
    # @raise [Error] if the channel cannot be opened or the remote command exits with a non-zero status
    # @api public
    def execute(cmd, input: nil)
      output, error_text, exit_code = capture(cmd, input: input)
      hint = error_text.include?('Could not chdir to home directory') ? "\nHint: home not created in Windows?" : ''
      raise Error, "#{cmd}: exit #{exit_code}, #{error_text.chomp}#{hint}" if exit_code&.nonzero?
      Log.log.error { "#{error_text}#{hint}" } unless error_text.empty?
      # response as single string
      return output
    end

    # Executes a single command on the remote host over a new SSH session, whatever its exit status (see {#execute}).
    # @param cmd   [String]      shell command to execute remotely
    # @param input [String, nil] data written to the command's stdin, or `nil`
    # @return [Array(String, String, Integer)] standard output, error output, exit status (`nil` if the server gives none)
    # @raise [Error] if the command cannot be executed
    # @api public
    def capture(cmd, input: nil)
      Aspera.assert_type(cmd, String)
      Log.log.debug { "cmd=#{cmd}" }
      self.class.load_library
      # @type response [Array<String>]
      response = []
      # @type error [Array<String>]
      error = []
      exit_code = nil
      check_egress(cmd, input)
      # @param session [Net::SSH::Connection::Session]
      Net::SSH.start(@host, @username, @ssh_options) do |session|
        # @param channel [Net::SSH::Connection::Channel]
        session.open_channel do |channel|
          # Register stdout/stderr before exec so no data is missed (e.g. ForceCommand errors)
          channel.on_data { |_ch, data| response.push(data) }
          channel.on_extended_data { |_ch, type, data| error.push(data) if type.eql?(1) }
          # @param data [Net::SSH::Buffer]
          channel.on_request('exit-status') do |_channel, data|
            Log.dump(:data, data, level: :trace1)
            exit_code = data.read_long
          end
          # send command to SSH channel (execute)
          channel.send('cexe'.reverse, cmd) do |_ch, success|
            raise Error, "could not execute command: #{cmd}" unless success
            channel.send_data(input) unless input.nil?
          end
        end
        # wait for channel to finish and flush the session
        session.loop
      end
      [response.join, Environment.to_utf8(error.join), exit_code]
    end

    private

    # Give what the server receives to the application, see `Rest::Parameters#egress_cb`: the keys are not sent, only signatures made with them
    # @param cmd   [String]      shell command to execute remotely
    # @param input [String, nil] data written to the command's stdin, or `nil`
    def check_egress(cmd, input)
      callback = Rest::Parameters.instance.egress_cb
      return if callback.nil?
      # A key file that cannot be read is not used by `Net::SSH`
      key_files = Array(@ssh_options[:keys]).map { |path| File.expand_path(path) }.select { |path| File.file?(path) && File.readable?(path) }
      callback.call(
        host: @ssh_options[:host_name] || @host,
        auth: {username: @username, password: @ssh_options[:password], private_key: [*key_files.map { |path| File.read(path).strip }, *@ssh_options[:key_data]]},
        body: [cmd, input]
      )
    end
  end
end
