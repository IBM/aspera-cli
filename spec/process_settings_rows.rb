# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/process_settings'
# Registers the settings of the bundle `node` (`ProcessSettings.add`), whatever the order of the examples
require_relative '../lib/aspera/plugins/node/commands'
require 'openssl'
require 'securerandom'
require 'tmpdir'

# What `Aspera::Cli::ProcessSettings` restores, as data for the specs `process_settings_spec.rb` and `mcp/tool_spec.rb`:
# the options with an `on_set` callback, and for each setting of the process the arguments that change it.
module ProcessSettingsRows
  # Options with an `on_set` callback that write a setting of the process, restored by `ProcessSettings`: see `ROWS`, one row at least for each
  RESTORED_OPTIONS = %i[
    logger log_level log_format log log_secrets http http_options ui invalid_characters out output temp clean_temp temp_folder parser node_api dynamic_key
  ].freeze

  # Options with an `on_set` callback that are not restored, and why
  NOT_RESTORED_OPTIONS = {
    # Written object created by each `Runner`: parser, context, formatter, HTTP session (`Cli::Http`), configuration, transfer service (the credentials declared stay, see `Secret::Hider`)
    run:    %i[
      ask_options interactive home preset ts tls warn_insecure insecure ignore_certificate cert_stores http_proxy fpac proxy_credentials
      fields select table_style flat_hash multi_single show_secrets image display format lock_port notify_to notify_template
    ],
    # The MCP server locks the security level: a command cannot change it
    locked: %i[security],
    # Process state of the domain library or of the plugin folders, set at level `low` only, where a client can already run any code (checked: option `security: :low`)
    low:    %i[plugin_folder sdk sdk_url locations_url sdk_folder]
  }.freeze

  # Row: a setting of the process (name in `ProcessSettings`), an option that sets it, and the arguments that change it.
  # `args` is a Proc (called with no argument) when the value to set depends on the current state of the process.
  Row = Struct.new(:setting, :option, :args, :command)

  # Command used by default, no network access
  ECHO = %w[config echo x].freeze
  # Command of the plugin `node`: options are set when the help is shown
  NODE_HELP = %w[node -h].freeze

  class << self
    # @param value [Object] Current value
    # @return [String] `yes` or `no`: not the current value
    def other_boolean(value) = value ? 'no' : 'yes'

    # @return [Array<Row>]
    def rows
      # Not the current level
      other_level = -> { (Aspera::Log::LEVELS - [Aspera::Log.instance.level]).last }
      rest = %w[user_agent=changed download_partial_suffix=.part retry_on_error=yes retry_on_timeout=no retry_on_unavailable=no retry_on_rate_limit=no retry_max=7 retry_sleep=9]
      [
        Row.new('Log.logger_type', :logger, %w[--logger=stdout], ECHO),
        Row.new('Log.logger_type', :log, %w[--log.type=stdout], ECHO),
        Row.new('Log.level', :log_level, -> { ["--log-level=#{other_level.call}"] }, ECHO),
        Row.new('Log.level', :log, -> { ["--log.level=#{other_level.call}"] }, ECHO),
        Row.new('Log.formatter', :log_format, %w[--log-format=caller], ECHO),
        Row.new('Log.formatter', :log, %w[--log.format=caller], ECHO),
        Row.new('Secret::Hider.log_secrets', :log_secrets, %w[--log-secrets=yes], ECHO),
        Row.new('Secret::Hider.log_secrets', :log, %w[--log.secrets=yes], ECHO),
        # A value not declared yet
        Row.new('Secret::Hider.declared_values', :http, -> { ["--http.proxy.password=#{SecureRandom.alphanumeric(12)}"] }, ECHO),
        *rest.map { |setting| Row.new("Rest::Parameters.#{setting.split('=').first}", :http, ["--http.#{setting}"], ECHO) },
        Row.new('Rest::Parameters.retry_max', :http_options, %w[--http-options.retry_max=7], ECHO),
        Row.new('OAuth::Factory.parameters', :http, %w[--http.token_refresh_threshold=7], ECHO),
        Row.new('SSL.extra_options', :http, -> { ["--http.ssl_options=@json:[\"#{(Aspera::SSL.extra_options.to_i & OpenSSL::SSL::OP_NO_COMPRESSION).zero? ? '' : '-'}NO_COMPRESSION\"]"] }, ECHO),
        Row.new('Environment.url_method', :ui, -> { ["--ui.mode=#{Aspera::Environment.instance.url_method.eql?(:text) ? 'browser' : 'terminal'}"] }, ECHO),
        Row.new('Environment.browser_command', :ui, ['--ui.command=@json:["spec_browser"]'], ECHO),
        Row.new('Environment.web_auth', :ui, -> { ["--ui.web_auth=#{Aspera::Environment.instance.web_auth.eql?(:paste) ? 'port' : 'paste'}"] }, ECHO),
        Row.new('Environment.hidden_silent', :ui, -> { ["--ui.hidden_silent=#{other_boolean(Aspera::Environment.instance.hidden_silent)}"] }, ECHO),
        Row.new('Environment.file_illegal_characters', :invalid_characters, %w[--invalid-characters=_x], ECHO),
        Row.new('Environment.unicode', :out, -> { ["--out.utf8=#{other_boolean(Aspera::Environment.unicode)}"] }, ECHO),
        Row.new('TempFileManager.cleanup_on_exit', :temp, %w[--temp.clean=no], ECHO),
        Row.new('TempFileManager.cleanup_on_exit', :clean_temp, %w[--clean-temp=no], ECHO),
        Row.new('TempFileManager.expiry_sec', :temp, %w[--temp.expiry=2h], ECHO),
        Row.new('TempFileManager.global_temp', :temp, -> { ["--temp.folder=#{Dir.tmpdir}/spec_process_settings"] }, ECHO),
        Row.new('TempFileManager.global_temp', :temp_folder, -> { ["--temp-folder=#{Dir.tmpdir}/spec_process_settings"] }, ECHO),
        Row.new('ExtendedValue.default_decoder', :parser, %w[--parser=json], ECHO),
        Row.new('Rainbow.enabled', :out, -> { ["--out.colors=#{other_boolean(Rainbow.enabled)}"] }, ECHO),
        Row.new('$stdout', :out, ["--out.file=#{File::NULL}"], ECHO),
        Row.new('$stdout', :output, ["--output=#{File::NULL}"], ECHO),
        Row.new('Node::Api.api_options', :node_api, %w[--node-api.cache=no], NODE_HELP),
        # A key generated here, not read from a file
        Row.new('Node::Api.dynamic_key', :dynamic_key, -> { ["--dynamic-key=#{OpenSSL::PKey::RSA.new(2048).to_pem}"] }, NODE_HELP)
      ]
    end

    # @param row [Row]
    # @return [Array<String>] Command and arguments of the row
    def argv(row)
      args = row.args.respond_to?(:call) ? row.args.call : row.args
      row.command + args
    end
  end
end
