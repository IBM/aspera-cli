# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'plugins/factory'
require_relative 'extended_value'
require_relative 'special_values'
require_relative 'info'
require_relative 'transfer_progress'
require_relative 'preset_manager'
require_relative 'vault_manager'
require_relative 'http'
require_relative '../proxy_auto_config'
require_relative '../environment'
require_relative '../persistency_folder'
require_relative '../rest'
require_relative '../log'
require_relative '../assert'
require_relative '../oauth/client/web'
require_relative '../ssl'
require_relative '../schema/registry'

module Aspera
  module Cli
    # Performs one-time bootstrap of all shared services into Context.
    # Called by Runner before instantiating Plugins::Config, so that Config
    # acts only as a CLI plugin (option declaration + command handlers).
    #
    # Responsibilities:
    #   - resolve context.main_folder (option :home)
    #   - populate context.persistency, context.presets, context.vault, context.http_config, context.progress_bar
    #   - register the plugin lookup folder of the gem (other folders: option `plugin_folder`, see `Plugins::Config#add_plugin_lookup_folders`)
    #   - register @preset / @vault extended-value handlers
    #   - configure global singletons: Rest::Parameters, OAuth::Factory, SSL, Rest::ErrorAnalyzer
    #     (those of transfers are configured by the service `transfer`)
    #   - set up the PAC proxy executor (option :fpac)
    class Bootstrapper
      # Folder name inside $HOME for all Aspera tool data (~/.aspera)
      ASPERA_HOME_FOLDER_NAME  = '.aspera'
      # Default name for the YAML config file
      DEFAULT_CONFIG_FILENAME  = 'config.yaml'
      # Sub-folder for persistency data
      PERSISTENCY_FOLDER       = 'persist_store'
      # Log file for REST call exceptions
      REST_EXCEPTIONS_LOG_FILENAME = 'rest_exceptions.log'
      # Extended-value prefix that resolves a named preset
      EXTEND_PRESET = :preset
      # Extended-value prefix that resolves a vault secret
      EXTEND_VAULT  = :vault
      # Default preset name for the global config section
      CONF_GLOBAL_SYM = :config

      private_constant :ASPERA_HOME_FOLDER_NAME,
        :DEFAULT_CONFIG_FILENAME,
        :PERSISTENCY_FOLDER,
        :REST_EXCEPTIONS_LOG_FILENAME,
        :EXTEND_PRESET,
        :EXTEND_VAULT,
        :CONF_GLOBAL_SYM

      # @param context [Context] the shared context to populate
      # @param main_folder [String, nil] main folder set by the program, as by code: not restricted by the security level; `nil`: option `home`
      # @param config_file [String, nil] configuration file set by the program, as by code: not restricted by the security level; `nil`: no configuration file; `DEF`: option `config_file`
      # @param vault [Hash, nil] option `vault` set by the program, as by code: not restricted by the security level; `nil`: option `vault`
      # @param vault_password [String, nil] option `vault_password` set by the program, as by code; `nil`: option `vault_password`
      def initialize(context, main_folder: nil, config_file: SpecialValues::DEF, vault: nil, vault_password: nil)
        Aspera.assert_type(context, Context) { 'context' }
        Aspera.assert_type(main_folder, String, NilClass) { 'main_folder' }
        Aspera.assert_type(config_file, String, NilClass) { 'config_file' }
        Aspera.assert_type(vault, Hash, NilClass) { 'vault' }
        Aspera.assert_type(vault_password, String, NilClass) { 'vault_password' }
        @context = context
        @main_folder = main_folder
        @config_file = config_file
        @vault = vault
        @vault_password = vault_password
        @pac_exec = nil
      end

      # Run the full bootstrap sequence.
      # Must be called after context.options and context.formatter are set.
      # On return, context.persistency, context.presets, context.vault, context.http_config and
      # context.progress_bar are populated and all global singletons are configured.
      #
      # @param gem_plugins_folder [String]  folder of built-in plugins (from Plugins::Config)
      def run(gem_plugins_folder:)
        setup_main_folder
        setup_persistency_and_plugin_folders(gem_plugins_folder)
        setup_config_file
        setup_extended_value_handlers
        setup_progress_bar
        setup_pac_executor
        setup_rest_runtime
      end

      private

      # Declare + parse :home option: sets context.main_folder
      def setup_main_folder
        @context.options.declare(
          :home, description: 'Home folder for tool',
          on_set: @context.method(:main_folder=), complete: :folder, security: :low,
          default: default_app_main_folder(app_name: Info::CMD_NAME)
        )
        # Set by code before parsing: a value on the command line has the same priority, and is refused if the security level does not allow option `home`
        @context.options.set_option(:home, @main_folder, source: :code, final: true) unless @main_folder.nil?
        @context.options.parse_options!
        Log.log.debug { "#{Info::CMD_NAME} folder: #{@context.main_folder}" }
      end

      # context.persistency + plugin lookup folders
      def setup_persistency_and_plugin_folders(gem_plugins_folder)
        @context.persistency = PersistencyFolder.new(File.join(@context.main_folder, PERSISTENCY_FOLDER))
        Plugins::Factory.instance.add_lookup_folder(gem_plugins_folder)
      end

      # Declare + parse :config_file option: sets context.presets + context.http_config
      # Declare :no_default: parsed before the global default preset is loaded, see #setup_extended_value_handlers
      def setup_config_file
        @context.options.declare(
          :config_file, description: "Path to YAML file with preset configuration (#{SpecialValues::DEF}: #{DEFAULT_CONFIG_FILENAME} in folder of option home, @none: no configuration file)",
          complete: :file, security: :low, default: SpecialValues::DEF
        )
        # Set by code before parsing: a value on the command line has the same priority, and is refused if the security level does not allow option `config_file`
        @context.options.set_option(:config_file, @config_file, source: :code, final: true) unless @config_file.eql?(SpecialValues::DEF)
        @context.options.parse_options!
        config_file = @context.options.get_option(:config_file)
        config_file = File.join(@context.main_folder, DEFAULT_CONFIG_FILENAME) if config_file.eql?(SpecialValues::DEF)
        @context.presets = PresetManager.new(config_file: config_file)
        @context.http_config = Http.new
        @context.options.declare(
          :no_default, description: 'Do not load the default presets (section default): global and of plugin', allowed: Option::Type::NONE, short: 'N',
          on_set: -> { @context.presets.use_plugin_defaults = false }
        )
      end

      # context.vault + register @preset and @vault extended-value handlers + global config default preset
      def setup_extended_value_handlers
        @context.options.declare(:secret, description: 'Secret for access keys')
        @context.options.declare(:vault, schema: Schema::Registry::VAULT_OPTIONS, convert: VaultManager.method(:convert_option), security: :low)
        @context.options.declare(:vault_password, description: 'Vault password', security: :low, sent_to: false)
        # Set by code before parsing: a value on the command line has the same priority, and is refused if the security level does not allow these options
        @context.options.set_option(:vault, @vault, source: :code, final: true) unless @vault.nil?
        @context.options.set_option(:vault_password, @vault_password, source: :code, final: true) unless @vault_password.nil?
        @context.vault = VaultManager.new(@context.options, @context.main_folder)
        # Register @preset and @vault handlers BEFORE parse_options! so that
        # values like --secret=@preset:name are correctly evaluated at parse time.
        ExtendedValue.instance.on(EXTEND_PRESET, description: 'Option preset, or its parameter: <name>[.<parameter>]') { |v| @context.presets.by_name(v) }
        ExtendedValue.instance.on(EXTEND_VAULT, description: 'Secret from vault: <label>.<field> of the default store, or //<store>/<path>[#<field>]') { |v| @context.vault.value(v) }
        @context.options.parse_options!
        # Load global config default preset (equivalent of add_plugin_default_preset(:config))
        default_config_name = @context.presets.plugin_default_name(CONF_GLOBAL_SYM)
        unless default_config_name.nil?
          Log.log.debug { "add_plugin_default_preset:#{CONF_GLOBAL_SYM}:#{default_config_name}" }
          @context.options.add_option_preset(@context.presets.by_name(default_config_name), 'default_plugin', override: false, configured: true)
        end
      end

      # Declare + parse :progress_bar: sets context.progress_bar
      def setup_progress_bar
        @context.options.declare(:progress_bar, description: 'Display progress bar', allowed: Option::Type::BOOLEAN, default: $stderr.tty?)
        @context.options.parse_options!
        @context.progress_bar = TransferProgress.new if @context.options.get_option(:progress_bar)
        # Log lines do not overwrite the progress bar
        Log.instance.status_line = @context.progress_bar
      end

      # Declare + parse :fpac / :proxy_credentials: sets up PAC executor
      def setup_pac_executor
        @context.options.declare(:fpac, description: 'Proxy auto configuration script', security: :low)
        @context.options.declare(:proxy_credentials, description: 'HTTP proxy credentials for fpac: user, password', allowed: [Array, NilClass])
        @context.options.parse_options!
        pac_script = @context.options.get_option(:fpac)
        return unless pac_script

        @context.pac_executor = ProxyAutoConfig.new(pac_script).register_uri_generic
        proxy_user_pass = @context.options.get_option(:proxy_credentials)
        if proxy_user_pass
          Aspera.assert(proxy_user_pass.length.eql?(2), type: Cli::BadArgument) { "proxy_credentials shall have two elements (#{proxy_user_pass.length})" }
          @context.pac_executor.proxy_user = proxy_user_pass[0]
          @context.pac_executor.proxy_pass = proxy_user_pass[1]
        end
      end

      # Configure global singletons: Rest::Parameters, SSL, Rest::ErrorAnalyzer.
      # OAuth persist_mgr is NOT set here: it depends on :cache_tokens which is parsed later
      # by Config#initialize. Runner sets it after Config.new.
      def setup_rest_runtime
        Rest::Parameters.instance.user_agent    = Info::CMD_NAME
        Rest::Parameters.instance.progress_bar  = @context.progress_bar
        Rest::Parameters.instance.session_cb    = ->(http_session) { @context.http_config.update_session(http_session) }
        Rest::Parameters.instance.spinner_cb    = ->(title = nil, action: :spin) { @context.formatter.long_operation(title, action: action) }
        OAuth::Web.additional_info = "#{Info::CMD_NAME} v#{Cli::VERSION}"
        Rest::ErrorAnalyzer.instance.log_file = File.join(@context.main_folder, REST_EXCEPTIONS_LOG_FILENAME)
      end

      # @return [String] ~/.aspera
      def module_family_folder
        user_home_folder = Dir.home
        Aspera.assert(Dir.exist?(user_home_folder), type: Cli::Error) { "Home folder does not exist: #{user_home_folder}. Check your user environment." }
        File.join(user_home_folder, ASPERA_HOME_FOLDER_NAME)
      end

      # @return [String] ~/.aspera/<app_name>
      def default_app_main_folder(app_name:)
        Aspera.assert_type(app_name, String)
        Aspera.assert(!app_name.empty?, 'app_name must not be empty')
        File.join(module_family_folder, app_name)
      end
    end
  end
end
