# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../oauth/client/jwt'
require_relative '../assert'
require_relative '../environment'
require_relative '../id_generator'
require_relative 'plugins/factory'
require_relative '../rainbow'
require_relative '../hash_ext'
using Rainbow
using Aspera::HashExt

module Aspera
  module Cli
    # The wizard detects applications and generates a config
    class Wizard
      WIZARD_RESULT_KEYS = %i[preset_ids preset_value test_args].freeze
      DEFAULT_PRIV_KEY_FILENAME = 'my_private_key.pem' # pragma: allowlist secret
      private_constant :WIZARD_RESULT_KEYS, :DEFAULT_PRIV_KEY_FILENAME

      def initialize(parent, main_folder)
        @parent = parent
        @main_folder = main_folder
      end

      # @return [Boolean] false if in test mode to avoid interactive input
      def required
        !ENV['ASCLI_WIZ_TEST']
      end

      def options
        @parent.options
      end

      def formatter
        @parent.formatter
      end

      def check_email(email)
        Aspera.assert(email =~ /\A[\w+\-.]+@[a-z\d\-.]+\.[a-z]+\z/i, type: ParameterError) { "Username shall be an email: #{email}" }
      end

      # Find a plugin, and issue the "require"
      # @return [Hash] plugin info: { product:, name:, url:, version: }
      def identify_plugins_for_url(url:, plugin_name: nil)
        app_url = url
        check_only = plugin_name&.to_sym
        found_apps = []
        my_self_plugin_sym = @parent.class.plugin_name.to_sym
        Plugins::Factory.instance.plugin_list.each do |plugin_name_sym|
          # No detection for internal plugin
          next if plugin_name_sym.eql?(my_self_plugin_sym)
          next if check_only && !check_only.eql?(plugin_name_sym)
          # Load plugin class
          begin
            plugin_klass = Plugins::Factory.instance.plugin_class(plugin_name_sym)
          rescue Cli::Error => e
            # A plugin that cannot be loaded is not a candidate
            Log.log.warn(e.message)
            next
          end
          # Requires detection method
          next unless plugin_klass.respond_to?(:detect)
          detection_info = nil
          begin
            Log.log.debug { "detecting #{plugin_name_sym} at #{app_url}" }
            Rest::Parameters.instance.spinner_cb.call(plugin_name_sym.to_s)
            detection_info = plugin_klass.detect(app_url)
          rescue OpenSSL::SSL::SSLError => e
            Log.log.warn(e.message)
            Log.log.warn('Use option --tls.insecure=yes to allow unchecked certificate') if e.message.include?('cert')
          rescue StandardError => e
            Log.log.debug { "detect error: [#{e.class}] #{e}" }
            next
          end
          next if detection_info.nil?
          Aspera.assert_type(detection_info, Hash)
          Aspera.assert_type(detection_info[:url], String) if detection_info.key?(:url)
          app_name = plugin_klass.application_name
          # If there is a redirect, then the detector can override the url.
          found_apps.push({product: plugin_name_sym, name: app_name, url: app_url, version: 'unknown'}.merge(detection_info))
        end
        Rest::Parameters.instance.spinner_cb.call(action: :success)
        Aspera.assert(!found_apps.empty?, type: Cli::Error) { "No known application found at #{app_url}" }
        Aspera.assert(found_apps.all? { |a| a.keys.all?(Symbol) }, 'all app info keys must be symbols')
        return found_apps
      end

      # Display the path to a page of the web UI
      # @param steps [Array<String>] Menus and pages, from the top (e.g. `Environment.char('👤')` for the user menu)
      # @return [nil]
      def display_navigation(*steps)
        formatter.display_status("Navigate to: #{steps.join(" #{Environment.char('→')} ")}")
        nil
      end

      # To be called in public wizard method to get private key.
      # The key is the value of option `private_key` (e.g. `@file:<path>`): if empty or not provided, the default key is used, or generated.
      # @param user [String] User's email
      # @param url  [String] Instance URL
      # @param page [Array<String>] Navigation steps to the page to enter the public key (see `display_navigation`)
      # @return [String] Value of `private_key` for the preset: the key as provided, or a reference to the generated file
      def ask_private_key(user:, url:, page:)
        # Lets see if the private key is provided
        private_key_pem = options.get_option(:private_key)
        # Give a chance to provide
        if private_key_pem.nil?
          formatter.display_status('Private RSA key, e.g. @file:<path> (leave empty to generate):')
          private_key_pem = options.get_option(:private_key, mandatory: true).to_s
        end
        if private_key_pem.empty?
          private_key_path = File.join(@main_folder, DEFAULT_PRIV_KEY_FILENAME)
          if File.exist?(File.expand_path(private_key_path))
            formatter.display_status('Using existing key:')
          else
            formatter.display_status("Generating #{OAuth::Jwt::DEFAULT_PRIV_KEY_LENGTH} bit RSA key...")
            OAuth::Jwt.generate_rsa_private_key(path: private_key_path)
            formatter.display_status('Created key:')
          end
          formatter.display_status(private_key_path)
          private_key_pem = File.read(File.expand_path(private_key_path))
          options.set_option(:private_key, private_key_pem)
          private_key_preset_value = "@file:#{private_key_path}"
        else
          private_key_preset_value = private_key_pem
        end
        pub_key_pem = OpenSSL::PKey::RSA.new(private_key_pem).public_key.to_s
        formatter.display_status("Please Log in as user #{user.red} at: #{url.red}")
        display_navigation(*page)
        formatter.display_status("Check or update the value to (#{'including BEGIN/END lines'.red}):".blink)
        formatter.display_status(pub_key_pem, hide_secrets: false)
        formatter.display_status('Once updated or validated, press [Enter].')
        Environment.instance.open_uri(url)
        $stdin.gets if required
        private_key_preset_value
      end

      # Wizard function, creates configuration
      # Options of the plugin (e.g. `--username`, `--password`, `--private-key`) are read from the command line, once the plugin has declared them.
      # @param apps        [Array]   list of detected apps
      # @param preset_name [String]  name of the preset to create (default: generated)
      # @param override    [Boolean] override the existing default preset of the plugin, if it exists
      # @param default     [Boolean] set the preset as default configuration for the plugin
      def find(apps, preset_name: '', override: false, default: true)
        identification = if apps.length.eql?(1)
          Log.log.debug { "Detected: #{identification}" }
          apps.first
        else
          formatter.display_status('Multiple applications detected, please select from:')
          require_relative 'result'
          formatter.display_results(Result::ObjectList.new(apps, fields: %w[product url version]))
          answer = options.prompt_user_input_in_list('product', apps.map { |a| a[:product] })
          apps.find { |a| a[:product].eql?(answer) }
        end
        wiz_preset_name = preset_name
        Log.dump(:identification, identification)
        wiz_url = identification[:url]
        formatter.display_status("Using: #{identification[:name]} at #{wiz_url}".bold)
        # Set url for instantiation of plugin
        options.add_option_preset({url: wiz_url}, 'wizard')
        # Instantiate plugin: command line options will be known, e.g. private_key, and wizard can be called
        plugin_instance = Plugins::Factory.instance.create(identification[:product], context: @parent.context)
        Aspera.assert(plugin_instance.respond_to?(:wizard), type: Cli::BadArgument) { "Detected: #{identification[:product]}, but this application has no wizard" }
        # Call the wizard
        wizard_result = plugin_instance.wizard(self, wiz_url)
        Log.log.debug { "wizard result: #{wizard_result}" }
        Aspera.assert(WIZARD_RESULT_KEYS.eql?(wizard_result.keys.sort)) { "missing or extra keys in wizard result: #{wizard_result.keys}" }
        Aspera.assert_array_all(wizard_result[:preset_ids], String) { 'preset_ids' }
        # Get preset name from user or default
        if wiz_preset_name.empty?
          wiz_preset_name = IdGenerator.from_list(
            identification[:product],
            wiz_url,
            *wizard_result[:preset_ids]
          )
        end
        # Write configuration file
        formatter.display_status("Preparing preset: #{wiz_preset_name}")
        # Init defaults if necessary
        preset_value = {PresetManager::Key::COMMENT => "wizard: #{identification[:name]}"}.merge(wizard_result[:preset_value].stringify_keys)
        @parent.context.presets.defaults_set(identification[:product], wiz_preset_name, preset_value, default, override)
        test_args = wizard_result[:test_args]
        test_args = "-P#{wiz_preset_name} #{test_args}" unless default
        # TODO: actually test the command
        test_cmd = "#{Info::CMD_NAME} #{identification[:product]} #{test_args}"
        return Result::Status.new("You can test with:\n#{test_cmd.red}")
      end
    end
  end
end
