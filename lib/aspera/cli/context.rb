# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../log'
require_relative 'error'
require_relative 'mailer'
require_relative 'plugin_environment'
require_relative 'secret_finder'
require_relative 'update_checker'

module Aspera
  module Cli
    # Global objects shared with plugins
    class Context
      # @type [Array<Symbol>]
      # Members that must be non-nil after bootstrap (validated in #validate)
      MEMBERS = %i[options config formatter persistency man_header presets vault http_config main_folder mailer secret_finder].freeze
      # @!attribute [rw] options
      #   @return [Parser] the command line options manager
      # @!attribute [rw] config
      #   @return [Plugins::Config] the configuration plugin, used by plugins to get configuration values and presets
      # @!attribute [rw] formatter
      #   @return [Formatter] the formatter, used by plugins to display results and messages
      # @!attribute [rw] persistency
      #   @return [Object] # whatever the type is
      # @!attribute [rw] man_header
      #   @return [Boolean] whether to display the manual header in plugin help
      # @!attribute [rw] presets
      #   @return [PresetManager] manages the YAML config file and preset resolution
      # @!attribute [rw] vault
      #   @return [VaultManager] secrets of the vault: `@vault:`, `config vault`, presets
      # @!attribute [rw] http_config
      #   @return [Http] manages HTTP/S and TLS runtime options
      # @!attribute [rw] main_folder
      #   @return [String] the configuration folder (option `home`), e.g. for files kept by a plugin
      #   @api public
      # @!attribute [rw] mailer
      #   @return [Mailer] sends emails (SMTP) via ERB templates
      # @!attribute [rw] secret_finder
      #   @return [SecretFinder] resolves secrets for url+username pairs
      attr_accessor(*MEMBERS)
      # Optional: nil when progress bar is disabled
      attr_accessor :progress_bar
      # `true` when help is requested (`-h`)
      attr_accessor :help_requested

      # Initialize all members to nil, so that they are defined and can be validated later
      # @param registry [BundleRegistry] Registry of the bundles that provide services
      # @return [nil]
      def initialize(registry: BundleRegistry.instance)
        MEMBERS.each { |i| instance_variable_set(:"@#{i}", nil) }
        @progress_bar = nil
        @help_requested = false
        @registry = registry
        # Services created, by name
        @services = {}
      end

      # Object shared by plugins, provided by a bundle (manifest `services`): created once, on first use, with the context (`new(context)`).
      # @param name [Symbol] Name of the service
      # @return [Object] The service
      # @raise [Cli::Error] If no available bundle provides the service, or its code cannot be loaded
      def service(name)
        @services[name] ||= @registry.load_entry(@registry.service(name)).new(self)
      rescue BundleRegistry::Unavailable => e
        raise Cli::Error, e.message
      end

      # @return [PluginEnvironment] Plugin folders and markets, by option `plugin`
      def plugin_environment = @plugin_environment ||= PluginEnvironment.new(self)

      # @return [UpdateChecker] Checks of new versions, by option `version_check_days`
      def update_checker = @update_checker ||= UpdateChecker.new(self)

      # Names of the options of the services that can be created (see `service`): a service declares its options when it is created (e.g. `transfer`).
      # Loads the code of the services.
      # @return [Array<Symbol>]
      def service_option_names
        @registry.services.flat_map do |service|
          # Refused at the current security level: not created
          next [] unless @registry.allowed?(service.bundle)
          klass = @registry.load_entry(service)
          klass.respond_to?(:option_specs) ? klass.option_specs.keys : []
        rescue BundleRegistry::Unavailable => e
          # Its code cannot be loaded: not created
          Log.log.debug { e.message }
          []
        end
      end

      # Service `transfer`: transfer agent of bundle `xfer`, used by plugins that transfer files
      # @return [Object] The service, see `service`
      def transfer = service(:transfer)

      # @param value [Object] Object used as service `transfer` (e.g. a test double)
      def transfer=(value)
        @services[:transfer] = value
      end

      # Validate that all mandatory members are non-nil (detect bootstrap bugs)
      # @raise [Aspera::AssertionError] if any member is not set
      # @return [nil]
      def validate
        MEMBERS.each do |i|
          Aspera.assert(instance_variable_defined?(:"@#{i}")) { "context member @#{i} is not defined" }
          Aspera.assert(!instance_variable_get(:"@#{i}").nil?) { "context member @#{i} is nil" }
        end
      end
    end
  end
end
