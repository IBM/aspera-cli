# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../cli/plugins/base'
require_relative '../../cli/info'
require_relative '../../cli/special_values'
require_relative '../../ascp/installation'
require_relative '../../products/transferd'
require_relative '../../schema/documentation'
require_relative '../../log'
require_relative '../../assert'
require_relative 'service'
require_relative 'product'
require_relative '../xfer/ascp_actions'

module Aspera
  module Plugins
    module Transferd
      # Install the Transfer Daemon (`transferd`), run it as a system service, and query a running daemon
      class Commands < Cli::Plugins::Base
        application_name 'Transfer Daemon'

        class << self
          # Seam for the client commands: object that gives `info(params)`, `transfer_status(id, params)` and `transfer_cancel(id, params)`,
          # with `params` a Hash with `url`, and optional `api_key`, `ca_file`.
          # `nil` (default): `Api`, loaded on first use, because it requires the optional gem `grpc`.
          # @return [#info, #transfer_status, #transfer_cancel, nil]
          attr_accessor :daemon_client
        end

        # Downloads executables, then runs them
        command :install, description: 'Install the transfer daemon', security: :low,
          arguments: [{name: :version, description: 'Version to install, or LATEST (default: the one of ascli)', mandatory: false, default: nil}]
        # Writes executables in a folder given by the client
        command :download, description: 'Download the complete SDK, with its folders, for a developer (option to_folder)', security: :low,
          arguments: [{name: :version, description: 'Version to download, or LATEST (default: the one of ascli)', mandatory: false, default: nil}]
        command :list, description: 'List available SDK locations'
        command :service, description: 'Manage the transfer daemon as a system service'
        commands_under :service do
          service_config_arg = {name: :config, description: 'Settings of the daemon and of its service', type: Hash, mandatory: false, default: {}, schema: Service::SERVICE_CONFIG}
          command(
            :spec, description: 'Show the transfer daemon configuration schema',
            action: lambda do |**|
              builder = Schema::Documentation.new(Cli::TerminalFormatter, Schema::Registry.instance.reader(Service::DAEMON_CONFIG_SCHEMA)).build
              Cli::Result::ObjectList.new(builder.rows, fields: builder.columns)
            end
          )
          command(
            # Downloads executables, writes system files (unit of the service) and runs them
            :install, description: 'Install the SDK if needed, then configure and start the service', security: :low,
            arguments: [service_config_arg],
            action: ->(config:, **) { transferd_service_install(config) }
          )
          command(
            :configure, description: 'Configure the transfer daemon service', security: :low,
            arguments: [service_config_arg],
            action: lambda do |config:, **|
              transferd_service do |host, sdk_folder, dry_run|
                steps = Service.configure(config, sdk_folder, host: host, dry_run: dry_run)
                Service.check_version(sdk_folder, host: host)
                transferd_service_steps(steps)
              end
            end
          )
          command(
            # Runs local programs (`transferd version`, `systemctl`) and reads system files
            :status, description: 'Show the state of the service (the API key is not shown)', security: :medium,
            arguments: [service_config_arg],
            action: lambda do |config:, **|
              transferd_service do |host, sdk_folder, _dry_run|
                check_unit_dir(config, host)
                Cli::Result::SingleObject.new(Service.status(config, sdk_folder, host: host))
              end
            end
          )
          command(
            :uninstall, description: 'Stop and remove the service (service.purge: also remove configuration and logs)', security: :low,
            arguments: [service_config_arg],
            action: lambda do |config:, **|
              transferd_service do |host, _sdk_folder, dry_run|
                purge = Service.service_options(config)['purge'].eql?(true)
                transferd_service_steps(Service.uninstall(config, host: host, dry_run: dry_run, purge: purge))
              end
            end
          )
          command(
            :use, description: 'Use an installed version of the SDK (SDK folder named current), and restart the service', security: :low,
            arguments: [{name: :version, description: 'Installed version, as shown by `versions`'}, service_config_arg],
            action: lambda do |version:, config:, **|
              transferd_service do |host, sdk_folder, dry_run|
                transferd_service_steps(Service.use(config, sdk_folder, version, host: host, dry_run: dry_run))
              end
            end
          )
          command(
            # Reads the local SDK folder
            :versions, description: 'List the installed versions of the SDK (SDK folder named current)', security: :medium,
            action: lambda do |**|
              sdk_folder = sdk_folder_option
              Cli::Result::ObjectList.new(Service.versions(sdk_folder), fields: %w[version folder current])
            end
          )
        end
        # Parameters first: they are checked (credentials, security level) before the gem `grpc` of the client is needed
        command(
          :info, description: 'Show information on a running daemon',
          action: lambda do |**|
            params = daemon_params
            Cli::Result::SingleObject.new(daemon_client.info(params))
          end
        )
        command :transfers, description: 'Query the transfers of a running daemon'
        commands_under :transfers do
          command(
            :show, description: 'Show the status of a transfer (the daemon keeps it for some time after its end)',
            arguments: [{name: :transfer_id, description: 'Transfer identifier, as known by the daemon'}],
            action: lambda do |transfer_id:, **|
              params = daemon_params
              Cli::Result::SingleObject.new(daemon_client.transfer_status(transfer_id, params))
            end
          )
          command(
            :cancel, description: 'Stop a transfer',
            arguments: [{name: :transfer_id, description: 'Transfer identifier, as known by the daemon'}],
            action: lambda do |transfer_id:, **|
              params = daemon_params
              daemon_client.transfer_cancel(transfer_id, params)
              Cli::Result::Status.new("Transfer #{transfer_id} stopped")
            end
          )
        end

        # A daemon on the local host: refused at level `high`, as the start of a local daemon by the agent
        command :stop, description: 'Stop a daemon left running by a transfer (parameter stop false), and delete its files', security: :medium

        option :url,     description: 'Client commands: endpoint of the running daemon, e.g. 127.0.0.1:55002'
        option :api_key, description: 'Client commands: API key of the daemon, if its authentication is enabled'
        # The client would choose the authority that the daemon is checked with: level low only, unless read from the configuration (as `tls.trusted_certs`)
        option :ca_file, description: 'Client commands: certificate authority (PEM file) of the daemon, if its TLS is enabled', security: :low

        # Install the transfer SDK (ascp + transferd) from a URL or using the default source.
        # Version defaults to `Cli::Info::SDK_VERSION`; pass `LATEST` as argument to install the latest available version.
        # Nothing is done if this version is already installed in the SDK folder (not checked if option `sdk.url` is set).
        # SDK locations are read once, and only if needed (each read is counted as a download in statistics):
        # not if the given version is already installed, but always for `LATEST` (to know that version).
        # Also called by the deprecated command `config ascp install`.
        # @param version [String, nil] version to install; nil means use the default SDK version
        # @return [Cli::Result::Status] installation result message
        def action_install(version: nil, **)
          asked_version = sdk_version(version)
          installation = Ascp::Installation.instance
          url = sdk_url_option
          if url.nil?
            installed_version = installation.installed_sdk_version
            location = installation.sdk_location_for_platform(version: asked_version) unless !installed_version.nil? && installed_version.eql?(asked_version)
            wanted_version = location.nil? ? asked_version : location['version']
            return Cli::Result::Status.new("Version #{wanted_version} is already installed in #{Products::Transferd.sdk_directory}") if installed_version.eql?(wanted_version)
            url = location['url']
          end
          name, ver, folder = installation.install_sdk(url: url, version: asked_version)
          return Cli::Result::Status.new("Installed #{name} version #{ver} in #{folder}")
        end

        # Download the complete SDK (API definition, stub code, sample configuration, executables), with the folders of the archive, without its main folder.
        # The SDK used by `ascli` (option `sdk.folder`) is not changed, and nothing downloaded is executed.
        # The folder must be new or empty: neither files of the user, nor another version of the SDK are mixed with it.
        # @param version [String, nil] Same as `action_install`
        # @return [Cli::Result::Status]
        # @raise [Cli::BadArgument] if the destination is a file, or a folder that is not empty
        def action_download(version: nil, **)
          folder = Cli::Security.instance.writable_path(transfer.destination_folder(:receive))
          Aspera.assert(!File.exist?(folder) || (File.directory?(folder) && Dir.empty?(folder)), type: Cli::BadArgument) do
            "Not an empty folder: #{File.expand_path(folder)}: give a new or empty folder with #{Cli::Parser.option_name_to_line(:to_folder)}"
          end
          installation = Ascp::Installation.instance
          url = sdk_url_option || installation.sdk_url_for_platform(version: sdk_version(version))
          # Path in the archive, without its main folder (`nil`, not extracted: file out of this folder)
          installation.download_sdk(folder: folder, url: url, backup: false) { |entry_name| entry_name.split('/', 2)[1] }
          Aspera.assert(!Dir.empty?(folder), type: Cli::Error) { "Not an SDK archive (no main folder): #{url}" }
          Cli::Result::Status.new("Downloaded #{url.split('/').last} to #{File.expand_path(folder)}")
        end

        # Stop a daemon started by a transfer with parameter `stop` set to `false`, and delete its files (see `Product.left_running_folder`).
        # A daemon started otherwise (e.g. service, or by another tool) is not known here: refused.
        # @return [Cli::Result::Status]
        def action_stop(**)
          url = daemon_params['url']
          folder = Product.left_running_folder(context.main_folder, url)
          Aspera.assert(Dir.exist?(folder), type: Cli::BadArgument) do
            "No daemon left running by #{Cli::Info::CMD_NAME} on #{Product.endpoint(url)} (a daemon started otherwise, e.g. a service, is not stopped by this command)"
          end
          pid = Product.stop_left_running(folder)
          Cli::Result::Status.new(pid.nil? ? 'Daemon not running: its files are deleted' : "Daemon stopped (PID #{pid}), its files are deleted")
        end

        # @return [Cli::Result::ObjectList] The SDK locations
        def action_list(**)
          sdk_list = Ascp::Installation.instance.sdk_locations
          Cli::Result::ObjectList.new(sdk_list, fields: sdk_list.first.keys - ['url'])
        end

        private

        # @param version [String, nil] Argument of the command
        # @return [String, nil] Version of the SDK: by default the one tested with this version of the tool, `nil` for the latest (`LATEST`)
        def sdk_version(version)
          return Cli::Info::SDK_VERSION if version.nil?
          version.eql?(Cli::SpecialValues::LATEST) ? nil : version
        end

        # @return [#info, #transfer_status, #transfer_cancel] The client of the daemon
        # @raise [Cli::Error] if the optional gem `grpc` is missing
        def daemon_client
          injected = self.class.daemon_client
          return injected unless injected.nil?
          begin
            require_relative 'api'
          rescue LoadError => e
            raise Cli::Error, "Commands that query a running daemon require the gem grpc (#{e.message}). Install it with: gem install grpc"
          end
          Api
        end

        # Parameters of the connection to the daemon: option `url` is mandatory, `api_key` and `ca_file` are optional.
        # Options `url`, `api_key` and `ca_file` have priority, else the same keys of option `transfer` are used, if its agent is `transferd`.
        # @return [Hash]
        def daemon_params
          from_transfer = transfer_agent_params
          params = %w[url api_key ca_file].to_h { |key| [key, options.get_option(key.to_sym) || from_transfer[key]] }.compact
          Aspera.assert(params.key?('url'), type: Cli::BadArgument) do
            "Missing option #{Cli::Parser.option_name_to_line(:url)} (or #{Cli::Parser.option_name_to_line(:transfer)} with agent transferd and key url)"
          end
          # Options and keys of option `transfer` are merged: an API key of the configuration must not go to a URL of the client
          Cli::Security.instance.check_credentials_in(params, what: 'transferd daemon')
          unless Cli::Security.instance.allowed?(:medium)
            # Local by address, as the agent: else a URL of the client that resolves to a local address (`localhost.`, `127.0.0.2`, own IP)
            # queries or cancels the transfers of a daemon of this host at level high
            addresses = Product.endpoint_addresses(params['url'])
            Aspera.assert(!Product.local_addresses?(addresses), type: Cli::BadArgument) do
              "transferd daemon on the local host (#{params['url']}): disabled by security level #{Cli::Security.instance.level}"
            end
            # Connected at the address checked: resolved again, the name could give a local address (DNS rebinding)
            pinned = Product.pinned_endpoint(params['url'], addresses)
            params['address'] = pinned unless pinned.nil?
          end
          return params
        end

        # @return [Hash] Keys `url`, `api_key`, `ca_file` of option `transfer`, only if its agent is `transferd`, else empty
        def transfer_agent_params
          transfer_options = transfer.transfer_options
          return {} unless transfer_options['agent'].to_s.eql?('transferd')
          return transfer_options.slice('url', 'api_key', 'ca_file')
        end

        # @return [String, nil] Value of `sdk.url`, or nil to select the archive from the SDK locations (`DEF`, or not set)
        def sdk_url_option
          sdk_url = Xfer::AscpActions.sdk_value(options, 'url')
          return sdk_url.nil? || sdk_url.eql?(Cli::SpecialValues::DEF) ? nil : sdk_url
        end

        # @return [String] Value of `sdk.folder`: SDK folder, or product selector
        # @raise [Cli::BadArgument] if not set
        def sdk_folder_option
          sdk_folder = Xfer::AscpActions.sdk_value(options, 'folder')
          Aspera.assert(!sdk_folder.nil?, type: Cli::BadArgument) { 'Missing mandatory option: sdk.folder' }
          sdk_folder
        end

        # Common processing of the commands of `transferd service` that act on the system.
        # Refuses to run if the system is not supported or the user is not root, unless `--dry-run=yes`.
        # @yieldparam host       [Service::Host] Access to the system
        # @yieldparam sdk_folder [String]  Option `sdk.folder`, or link `current` of the layout
        # @yieldparam dry_run    [Boolean] Option `dry_run`
        def transferd_service
          host = Service::Host.new
          dry_run = options.get_option(:dry_run)
          Service.assert_supported(host, dry_run: dry_run)
          sdk_folder = sdk_folder_option
          Aspera.assert(!Ascp::Installation.product_selector?(sdk_folder), type: Cli::BadArgument) { 'The service requires a SDK folder, not a product' }
          yield(host, sdk_folder, dry_run)
        end

        # `service status` tells if the unit file exists in `service.unit_dir`, and reads it.
        # At level `medium`, a folder other than the default one is a path of the client, read as any other (`security.allowed_paths`),
        # with the same error for a missing folder and for a folder out of them. The unit file can be a link to a file elsewhere: checked too.
        # @param config [Hash]          `CONFIG`
        # @param host   [Service::Host] Access to the system
        # @return [nil]
        # @raise [Cli::BadArgument] If reading this folder is refused at current level
        def check_unit_dir(config, host)
          security = Cli::Security.instance
          return if security.level.eql?(:low)
          service = Service.service_options(config)
          return if service['unit_dir'].eql?(Service::DEFAULT_UNIT_DIR)
          unit_dir = host.path(service['unit_dir'])
          unit_file = File.join(unit_dir, "#{service['name']}.service")
          paths = [unit_dir]
          paths.push(unit_file) if File.exist?(unit_file) || File.symlink?(unit_file)
          paths.each { |path| security.readable_path(path) }
          nil
        rescue Cli::BadArgument => e
          raise Cli::BadArgument, "service.unit_dir: #{e.message}"
        end

        # @param steps [Array<String>] Actions done, or to do with `--dry-run=yes`
        # @return [Cli::Result] The list of actions, or a message if there is nothing to do
        def transferd_service_steps(steps)
          steps.empty? ? Cli::Result::Status.new('Nothing to do') : Cli::Result::ValueList.new(steps, name: 'action')
        end

        # Implementation of `transferd service install`
        # With the layout (SDK folder named `current`), the SDK is installed in a folder of the version, next to the link.
        # @param config [Hash] `CONFIG`
        def transferd_service_install(config)
          transferd_service do |host, sdk_folder, dry_run|
            version = Service.service_options(config)['version'] || Cli::Info::SDK_VERSION
            sdk_url = sdk_url_option
            installation = Ascp::Installation.instance
            install_sdk =
              if Service.layout?(sdk_folder)
                ->(folder) { installation.install_sdk(url: sdk_url, version: version, folder: folder) }
              else
                -> { installation.install_sdk(url: sdk_url, version: version) }
              end
            steps = Service.install(config, sdk_folder, host: host, dry_run: dry_run, install_sdk: install_sdk, version: version)
            Service.check_version(sdk_folder, host: host)
            transferd_service_steps(steps)
          end
        end
      end
    end
  end
end
