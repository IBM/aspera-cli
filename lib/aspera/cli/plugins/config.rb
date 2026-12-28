# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../catalog_actions'
require_relative '../completion_actions'
require_relative '../deprecation'
require_relative '../error'
require_relative '../http'
require_relative '../info'
require_relative '../option/type'
require_relative '../parser'
require_relative '../plugin_actions'
require_relative '../plugin_environment'
require_relative '../preset_actions'
require_relative '../preset_manager'
require_relative '../result'
require_relative '../security'
require_relative '../special_values'
require_relative '../vault_actions'
require_relative '../version'
require_relative '../wizard'
require_relative 'base'
require_relative 'factory'
require_relative '../../assert'
require_relative '../../bundle_registry'
require_relative '../../environment'
require_relative '../../gem_folder'
require_relative '../../log'
require_relative '../../uri_reader'
require_relative '../../oauth/client/factory'
require_relative '../../oauth/client/jwt'
require_relative '../../prompt'
require_relative '../../rest'
require_relative '../../schema/registry'
require_relative '../../sealed_hash'
require_relative '../../web_auth/relay'
require 'fileutils'
require 'openssl'
require 'tmpdir'

module Aspera
  module Cli
    module Plugins
      # Manage the CLI config file
      class Config < Base
        include VaultActions
        include PluginActions
        include PresetActions
        include CatalogActions
        include CompletionActions

        class << self
          # Folder containing plugins in the gem's main folder
          def gem_plugins_folder
            File.dirname(File.expand_path(__FILE__))
          end

          # @return [String] main folder where code is, i.e. .../lib
          # Go up as many times as englobing modules (not counting class, as it is a file)
          def gem_src_root
            # Module.nesting[2] is Cli::Plugins
            File.expand_path(Module.nesting[2].to_s.gsub('::', '/').gsub(%r{[^/]+}, '..'), gem_plugins_folder)
          end

          # Commands `wizard` (the plugin detected) and `options` (the plugin given) create an instance of any plugin, besides the mounted ones.
          # Loads the code of all plugins: called only if an option of the command line is not declared when the command starts (see `Runner`).
          # @return [Array<Class>]
          def used_plugin_classes
            factory = Factory.instance
            super + factory.plugin_list.filter_map do |name|
              factory.plugin_class(name)
            rescue Cli::Error => e
              # Its code cannot be loaded: no instance, its options are not declared
              Log.log.debug { e.message }
              nil
            end
          end
        end

        DEFAULT_CHECK_NEW_VERSION_DAYS = 7
        private_constant :DEFAULT_CHECK_NEW_VERSION_DAYS

        def initialize(**_)
          super
          @sdk_default_location = false
          @wizard = Wizard.new(self, context.main_folder)
          # Values set through `on_set` callbacks are used below (sdk.folder)
          options.parse_options!
          # Method of the module `AscpActions` mounted by bundle `xfer`: config still works if this mount failed (see `include_mounts`)
          set_sdk_dir if respond_to?(:set_sdk_dir)
        end

        preset_commands
        command(
          # Runs a program (the editor) on the host
          :open, description: 'Open the configuration file in the default editor', security: :low,
          action: lambda do |**|
            Aspera.assert(!context.presets.config_file.nil?, type: Cli::BadArgument) { 'No configuration file (option config_file)' }
            Environment.instance.open_editor(context.presets.config_file)
            Result::Nothing.new
          end
        )
        # Starts the browser
        command :documentation, description: 'Open the documentation in the default browser', security: :medium,
          arguments: [
            {name: :location, description: 'github: web page, local: installed manual, toc: its titles', type: Symbol, mandatory: false, default: :github, allowed: %i[github local toc]},
            {name: :section, description: 'Anchor of the section of the manual to show', mandatory: false}
          ]
        command(
          :skill, description: 'Display the agent skill: how an AI drives IBM Aspera products with ascli (same as llms.txt)',
          action: lambda do |**|
            skill_file = File.join(self.class.gem_src_root, '..', 'skills', 'ascli', 'SKILL.md')
            Aspera.assert(File.exist?(skill_file), type: Cli::Error) { "Agent skill not found: #{skill_file}" }
            Result::Text.new(File.read(skill_file))
          end
        )
        command(
          :genkey, description: 'Generate a new RSA private key',
          arguments: [
            {name: :private_key_path, description: 'File to write the private key to', complete: :file, access: :write},
            {name: :private_key_length, description: 'Size of the key in bits (default: 4096)', type: Integer, mandatory: false, default: OAuth::Jwt::DEFAULT_PRIV_KEY_LENGTH}
          ],
          action: lambda do |private_key_path:, private_key_length: OAuth::Jwt::DEFAULT_PRIV_KEY_LENGTH, **|
            OAuth::Jwt.generate_rsa_private_key(path: private_key_path, length: private_key_length)
            Result::Status.new("Generated #{private_key_length} bit RSA key: #{private_key_path}")
          end
        )
        command :pubkey, description: 'Show the public key of an RSA private key',
          arguments: [{name: :private_key_pem, description: 'PEM private key, e.g. `@file:<PATH>`'}],
          action: ->(private_key_pem:, **) { Result::Text.new(OpenSSL::PKey::RSA.new(private_key_pem).public_key.to_s) }
        command :remote_certificate, description: 'Retrieve the certificate chain of a remote HTTPS server'
        command :echo, read_only: true, description: 'Show the value of a given argument',
          arguments: [{name: :value, description: 'Value to show, e.g. an extended value', type: nil}],
          action: ->(value:, **) { Result.auto(value) }
        command :download, description: 'Download a file from a URL',
          arguments: [
            {name: :file_url, description: 'URL of the file'},
            {name: :file_dest, description: 'Destination file (default: in folder of option to_folder)', mandatory: false, complete: :file, access: :write}
          ]
        command :web_login, description: 'Web login for ascli on another host (option ui.web_auth=paste): open the login page, show a code to paste there',
          security: :low,
          arguments: [{name: :code, description: 'Login code given by ascli on the other host'}]
        command :tokens, description: 'Manage OAuth tokens'
        command :plugins, description: 'Manage CLI plugins'
        command(
          :detect, description: 'Detect the Aspera product from a URL (interactive)',
          arguments: [{name: :params, description: 'URL to look at and plugin to try (else asked)', type: Hash, mandatory: false, default: {}, schema: Schema::Registry::DETECT_OPTIONS}],
          action: lambda do |params:, **|
            Result::ObjectList.new(@wizard.identify_plugins_for_url(url: ask_url(params), plugin_name: params['plugin']).freeze)
          end
        )
        command(
          :wizard, description: 'Run the setup wizard for an Aspera product (interactive)', security: :low,
          arguments: [{name: :params, description: 'URL, plugin and preset settings of the wizard', type: Hash, mandatory: false, default: {}, schema: Schema::Registry::WIZARD_OPTIONS}],
          action: lambda do |params:, **|
            apps = @wizard.identify_plugins_for_url(url: ask_url(params), plugin_name: params['plugin']).freeze
            # Options of the plugin (`--username`, `--password`, `--private-key`, ...) are read from the command line.
            # The product wizard prompts for missing mandatory options (username, password, ...)
            options.with_interactive do
              @wizard.find(
                apps,
                preset_name: params['preset'] || '',
                override:    params.fetch('override', false),
                default:     params.fetch('default', true)
              )
            end
          end
        )
        command :coffee, description: 'Show a coffee image', action: ->(**) { Result::Image.new(COFFEE_IMAGE_URL) }
        command(
          :image, description: 'Show an image',
          arguments: [{name: :image_uri, description: 'URL of the image', type: nil}],
          # A `file:` URL reads a local file chosen by the client: checked against the security level (refused at `high`), like `access: :read`.
          action: lambda do |image_uri:, **|
            image_uri = UriReader.file_url(Security.instance.readable_path(UriReader.file_path(image_uri))) if image_uri.is_a?(String) && UriReader.file?(image_uri)
            Result::Image.new(image_uri)
          end
        )
        command :gem, description: 'Show gem information'
        command :folder, description: 'Show the configuration folder path', action: ->(**) { Result::Text.new(context.main_folder) }
        command :file, description: 'Show the configuration file path', action: ->(**) { context.presets.config_file.nil? ? Result::Null.new : Result::Text.new(context.presets.config_file) }
        command(
          :email_test, description: 'Send a test email',
          action: lambda do |**|
            context.mailer.send_email_template(email_template_default: EMAIL_TEST_TEMPLATE)
            Result::Nothing.new
          end
        )
        command :smtp_settings, description: 'Show the current SMTP settings', action: ->(**) { Result::SingleObject.new(context.mailer.email_settings) }
        command(
          :proxy_check, description: 'Check the proxies used for a given URL: of option http.proxy (PAC script or URL)',
          arguments: [{name: :server_url, description: 'URL to reach through the proxy'}],
          action: lambda do |server_url:, **|
            proxy_list = http_config.proxies(server_url)
            Aspera.assert(!proxy_list.nil?, type: Cli::BadArgument) { 'No proxy configured, use --http.proxy.pac or --http.proxy.url' }
            Result::ValueList.new(proxy_list, name: 'proxy')
          end
        )
        command :check_update, description: 'Check if a newer version of the gem is available', action: ->(**) { Result::SingleObject.new(context.update_checker.gem_version) }
        command :initdemo, description: 'Initialize the demo server preset', security: :low
        vault_commands
        command :commands, description: 'List all available commands, of all plugins or only the given one, optionally under a command path',
          arguments: [{name: :plugin_name, description: 'Plugin whose commands are listed (default: all)', mandatory: false, default: nil},
                      {name: :command_path, description: 'Command under which commands are listed', multiple: true, mandatory: false, default: nil}]
        command :options, description: 'List all options available for a plugin',
          arguments: [{name: :plugin_name, description: 'Plugin name'}]
        command :test, description: 'Internal test commands'
        command :platform, description: 'Show the current platform/architecture', action: ->(**) { Result::Text.new(Environment.instance.architecture) }
        command :completion, description: 'Shell completion: activation scripts and next words'

        # remote_certificate sub-commands
        commands_under :remote_certificate do
          command(
            :chain, description: 'Show the full certificate chain as PEM',
            arguments: [{name: :remote_url, description: 'URL of the HTTPS server'}],
            action: ->(remote_url:, **) { Result::Text.new(remote_certificate_chain(remote_url).map(&:to_pem).join("\n")) }
          )
          command(
            :only, description: 'Show only the server certificate as PEM',
            arguments: [{name: :remote_url, description: 'URL of the HTTPS server'}],
            action: ->(remote_url:, **) { Result::Text.new(remote_certificate_chain(remote_url).first.to_pem) }
          )
          command(
            :name, description: 'Show the CN of the server certificate',
            arguments: [{name: :remote_url, description: 'URL of the HTTPS server'}],
            action: ->(remote_url:, **) { Result::Text.new(remote_certificate_chain(remote_url).first.subject.to_a.find { |name, _, _| name == 'CN' }[1]) }
          )
        end

        # tokens sub-commands
        commands_under :tokens do
          command(
            # Deletes files of the operator (the cache of tokens)
            :flush, description: 'Delete all cached OAuth tokens', security: :low,
            action: lambda do |**|
              Result::ValueList.new(OAuth::Factory.instance.flush_tokens, name: 'file')
            end
          )
          command(
            :list, description: 'List all cached OAuth tokens',
            action: lambda do |**|
              Result::ObjectList.new(OAuth::Factory.instance.persisted_tokens)
            end
          )
          command :show, description: 'Show details of a cached OAuth token',
            arguments: [{name: :token_id, description: 'Token identifier, as shown by `tokens list`', type: :identifier}]
        end

        plugins_commands

        # Commands of the modules that bundles mount on config (manifest `mounts`), here: bundle `xfer` adds `ascp`, `agents`, `transfer`, and `sync` (before `gem`),
        # then bundle `transferd` adds the deprecated `transferd`
        include_mounts

        # Options of config come after the options of the mounted modules (`sql`, `ascp_logs`): same order as when config included them.
        # Mounted modules may place theirs before an option of config (`option ..., before:`).
        option :preset,             description: 'Load the named option preset from current config file',             short: 'P', on_set: :load_preset, complete: :preset
        option :version_check_days, description: 'Period in days to check new version (zero to disable)',             allowed: Option::Type::INTEGER, default: DEFAULT_CHECK_NEW_VERSION_DAYS
        option :plugin,             description: 'Plugins: folders where they are looked up, and markets', schema: Schema::Registry::PLUGIN_OPTIONS
        option :plugin_folder,      description: "Folders where to find additional plugins (#{SpecialValues::DEF}: folder plugins of the configuration folder)", allowed: Option::Type::STRING_ARRAY, complete: :folder, security: :low,
          on_set: :plugin_folder_converted, deprecation: {last: '4.30.0', message: 'use --plugin.folder'}
        option :smtp,               schema: Schema::Registry::SMTP_OPTIONS
        option :notify,             schema: Schema::Registry::NOTIFY_OPTIONS
        # Deprecated options: read when the key of option `notify` is not set, see `Mailer.notify_value`
        option :notify_to,          description: 'Email: Recipient for notification of transfers', deprecation: {last: '4.30.0', message: 'use --notify.to'}
        option :notify_template,    description: 'Email: ERB template for notification of transfers', security: :low, deprecation: {last: '4.30.0', message: 'use --notify.template'}
        option :cache_tokens,       description: 'Save and reuse OAuth tokens', allowed: Option::Type::BOOLEAN, default: true
        option :expand_mounts,      description: 'Commands: list commands of sub-trees provided by another plugin', allowed: Option::Type::BOOLEAN, default: false
        # `on_set` callbacks of HTTP options are methods of `http_config`
        use_options Http, target: -> { http_config }

        # gem sub-commands
        commands_under :gem do
          command :path,    description: 'Show the gem source root path',    action: ->(**) { Result::Text.new(self.class.gem_src_root) }
          command :version, description: 'Show the gem version',             action: ->(**) { Result::Text.new(Cli::VERSION) }
          command :name,    description: 'Show the gem name',                action: ->(**) { Result::Text.new(Info::GEM_NAME) }
        end

        # test sub-commands
        commands_under :test do
          command(
            :throw, description: 'Raise an exception (for testing)',
            arguments: [
              {name: :exception_class_name, description: 'Ruby exception class to raise'},
              {name: :exception_text, description: 'Message of the exception'}
            ],
            action: lambda do |exception_class_name:, exception_text:, **|
              type = Object.const_get(exception_class_name)
              Aspera.assert(type <= Exception) { "#{type} is not an exception: #{type.class}" }
              raise type, exception_text
            end
          )
          command :web, description: 'Test web browser interaction', action: ->(**) {}
        end

        completion_commands

        # `on_set` callback of the deprecated option `plugin_folder`: its value is the key `folder` of option `plugin`,
        # with less priority than a value of option `plugin` from any source (a configuration with the former option, and the new one on the command line)
        # @param value [Array<String>] Folders
        def plugin_folder_converted(value)
          # Not the initial value of the option (a list option without default is empty, set while it is declared): only a value given by the user
          return if value.nil? || !options.option_declared?(:plugin_folder) || options.option_def(:plugin_folder).source.eql?(:default)
          options.set_option(:plugin, {PluginEnvironment::FOLDER_KEY => value}, source: :plugin_preset, warn_deprecation: false, configured: true)
        end

        # `on_set` callback of option `preset`
        # @param value [String, Hash] preset name, or set of option values
        def load_preset(value)
          case value
          when Hash
            options.add_option_preset(value, 'set')
          when String
            options.add_option_preset(presets.by_name(value), 'set_by_name', configured: true)
          else
            raise BadArgument, 'Preset definition must be a String for preset name, or Hash for set of values'
          end
        end

        # DSL handlers - one method per leaf command

        # URL of the application to detect or configure: from `params`, else asked to the user
        # @param params [Hash] parameters of `detect` or `wizard`
        # @return [String] URL
        def ask_url(params)
          params['url'] || options.with_interactive { options.get_interactive('url') }
        end

        def action_documentation(location: :github, section: nil, **)
          case location
          when :github
            section = "##{section}" unless section.nil?
            Environment.instance.open_uri("#{Info::DOC_URL}#{section}")
            return Result::Nothing.new
          when :toc, :local
            require_relative '../../markdown'
            local_doc = File.join(self.class.gem_src_root, '..', 'docs', 'README.md')
            Aspera.assert(File.exist?(local_doc), type: Cli::Error) { "Local documentation not found: #{local_doc}" }
            content = File.read(local_doc)
            if location == :toc
              entries = Markdown.toc(content)
              return Result::ObjectList.new(entries, fields: %w[level title anchor])
            end
            # :local
            if section
              text = Markdown.extract_section(content, section)
              Aspera.assert(!text.nil?, type: Cli::Error) { "Section not found: #{section}" }
              return Result::Text.new(text)
            end
            if Environment.instance.url_method.eql?(:graphical)
              Environment.instance.open_uri("file://#{local_doc}")
              return Result::Nothing.new
            end
            return Result::Text.new(content)
          end
        end

        # Web login for `ascli` that runs on another host, started with `--ui.web_auth=paste`.
        # The code comes from another host, or from a message: the host of the login page is confirmed by the user the first time.
        # @param code [String] Code of type login, given by the remote `ascli`
        def action_web_login(code:, **)
          data = SealedHash.unseal(code, base_key: Cli::Info::CMD_NAME)
          raise BadArgument, 'This code is for ascli that waits for the login: run this command with the code that ascli gives' unless data.is_a?(Hash) && data.key?('login_url')
          login = WebAuth::Relay.parse(data)
          confirm_web_login_host(login.host)
          Log.log.debug { "Redirection to #{login.redirect_uri}" }
          WebAuth::Relay.run(login)
          Result::Status.new('Login done: paste the code shown by the browser in the terminal of ascli that waits for it')
        rescue ParameterError => e
          raise BadArgument, e.message
        rescue Errno::EADDRINUSE
          raise Cli::Error, "Cannot listen on #{login.redirect_uri}: the port is used. The URL is registered for the login, it cannot be changed: free the port, and retry."
        end

        # The login page opened by `web_login` comes from a code given by another host (or in a message): ask the user to accept its host the first time.
        # Accepted hosts are kept in persistency. Without a terminal, an unknown host is refused.
        # @param host [String] Host of the login page
        # @raise [BadArgument] if the host is not accepted
        def confirm_web_login_host(host)
          persist = context.persistency
          hosts = persist.get(WEB_LOGIN_HOSTS_ID).to_s.split("\n")
          return if hosts.include?(host)
          raise BadArgument, "Host of the login page is not known: #{host}. Run this command in a terminal to accept it." unless $stdin.tty?
          Log.log.warn { "This code opens the login page of: #{host}" }
          answer = Prompt.prompt_user_input("Open it, and trust this host for next logins? (yes/no)")
          raise BadArgument, "Host of the login page refused: #{host}" unless %w[y yes].include?(answer.strip.downcase)
          persist.put(WEB_LOGIN_HOSTS_ID, (hosts + [host]).join("\n"))
        end

        def action_download(file_url:, file_dest: nil, **)
          file_url = file_url.chomp
          client = Rest::Client.new(base_url: file_url)
          Log.log.info("Downloading: #{file_url}")
          if file_dest.nil?
            # Default: destination folder of downloads of the service `transfer` (option `to_folder`), the server can name the file (header `Content-Disposition`)
            file_dest = Security.instance.writable_path(File.join(transfer.destination_folder(:receive), file_url.rpartition('/').last))
            client.call(operation: 'GET', save_to: file_dest)
          else
            file_dest = Security.instance.writable_path(file_dest)
            # The file named by the user is the one written: the client saves under the name given by the server, in the folder given.
            # So it saves in a folder of its own, next to the file (same volume: the file is then renamed).
            FileUtils.mkdir_p(File.dirname(file_dest))
            Dir.mktmpdir('.download-', File.dirname(file_dest)) do |folder|
              client.call(operation: 'GET', save_to: File.join(folder, 'content'))
              saved = Dir.children(folder)
              Aspera.assert(saved.length.eql?(1)) { "download: files saved: #{saved.length}" }
              File.rename(File.join(folder, saved.first), file_dest)
            end
          end
          Result::Status.new("Saved to: #{file_dest}")
        end

        # @param url [String] URL of a server
        # @return [Array<OpenSSL::X509::Certificate>] Certificates given by the server, its own one first
        def remote_certificate_chain(url)
          chain = Rest.remote_certificate_chain(url, as_string: false)
          Aspera.assert(chain&.first, type: Cli::Error) { "No certificate found for #{url}" }
          chain
        end

        def action_tokens_show(token_id:, **)
          data = OAuth::Factory.instance.get_token_info(token_id)
          Aspera.assert(!data.nil?, type: Cli::Error) { 'Unknown identifier' }
          Result::SingleObject.new(data)
        end

        def action_initdemo(**)
          cp = presets.config_presets
          if cp.key?(DEMO_PRESET)
            Log.log.warn { "Demo server preset already present: #{DEMO_PRESET}" }
          else
            Log.log.info { "Creating Demo server preset: #{DEMO_PRESET}" }
            cp[DEMO_PRESET] = {
              'url'                                    => "ssh://#{DEMO_SERVER}.asperasoft.com:33001",
              'username'                               => ASPERA,
              'ssAP'.downcase.reverse + 'drow'.reverse => DEMO_SERVER + ASPERA,
              # The demo server offers only host key `ssh-rsa` (SHA-1), not enabled by default in `Net::SSH` (browse, delete...)
              'ssh'                                    => {'host_key' => DEMO_SERVER_HOST_KEYS}
            }
          end
          cp[PresetManager::Key::DEFAULTS] ||= {}
          if cp[PresetManager::Key::DEFAULTS].key?(SERVER_COMMAND)
            Log.log.warn { "Server default preset already set to: #{cp[PresetManager::Key::DEFAULTS][SERVER_COMMAND]}" }
            Log.log.warn { "Use #{DEMO_PRESET} for demo: -P#{DEMO_PRESET}" } unless
              DEMO_PRESET.eql?(cp[PresetManager::Key::DEFAULTS][SERVER_COMMAND])
          else
            cp[PresetManager::Key::DEFAULTS][SERVER_COMMAND] = DEMO_PRESET
            Log.log.info { "Setting server default preset to : #{DEMO_PRESET}" }
          end
          Result::Status.new('Done')
        end

        # Persistency identifier of the hosts of login pages that the user accepted for `web_login`
        WEB_LOGIN_HOSTS_ID = 'web_login_hosts'
        ASPERA = 'aspera'
        SERVER_COMMAND = 'server'
        DEMO_SERVER = 'demo'
        DEMO_PRESET = 'demoserver'
        # SSH host key algorithms for the demo server: `ssh-rsa` last, used only if the server offers nothing better
        DEMO_SERVER_HOST_KEYS = %w[rsa-sha2-512 rsa-sha2-256 ssh-rsa].freeze
        EMAIL_TEST_TEMPLATE = <<~END_OF_TEMPLATE.freeze
          From: <%=from_name%> <<%=from_email%>>
          To: <<%=to%>>
          Subject: #{Info::GEM_NAME} email test

          This email was sent to test #{Info::CMD_NAME}.
        END_OF_TEMPLATE
        COFFEE_IMAGE_URL = 'https://enjoyjava.com/wp-content/uploads/2018/01/How-to-make-strong-coffee.jpg'
        private_constant :WEB_LOGIN_HOSTS_ID,
          :ASPERA,
          :SERVER_COMMAND,
          :DEMO_SERVER,
          :DEMO_PRESET,
          :DEMO_SERVER_HOST_KEYS,
          :EMAIL_TEST_TEMPLATE,
          :COFFEE_IMAGE_URL
      end
    end
  end
end
