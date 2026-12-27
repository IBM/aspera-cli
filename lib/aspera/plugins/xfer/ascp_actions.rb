# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../agent/factory'
require_relative '../../schema/registry'
require_relative '../../schema/reader'
require_relative '../../schema/documentation'
require_relative '../../ascp/session_errors'
require_relative '../../ascp/installation'
require_relative '../../cli/bootstrapper'
require_relative '../../cli/option/type'
require_relative '../../cli/special_values'
require_relative 'transfer_agent'
require_relative '../../string_ext'
using Aspera::StringExt

module Aspera
  module Plugins
    module Xfer
      # Mounted on plugin config (manifest `mounts`): ASCP / Transferd related actions
      module AscpActions
        TRANSFERD_APP_NAME = 'sdk'
        # Schema of option `sdk`
        SDK_OPTIONS = 'transfer_opts:components.schemas.SdkOptions'
        # Key of option `sdk` => deprecated option that it replaces
        SDK_DEPRECATED = {'url' => :sdk_url, 'locations' => :locations_url, 'folder' => :sdk_folder}.freeze
        private_constant :SDK_DEPRECATED

        class << self
          # Options of `ascp`, in the plugin class that includes the module (config): before its option `smtp`
          # @param base [Class] Plugin class
          def included(base)
            # All its keys are available at level `low` only (`x-security` in the schema): executables are downloaded and run
            base.option(:sdk, schema: SDK_OPTIONS, allowed: [Hash, String], shorthand: 'folder', on_set: method(:sdk_option=), security: :low, before: :smtp)
            # Deprecated options: same state as the keys of option `sdk`, see `sdk_value`
            base.option(:sdk_url,       description: 'Ascp: URL to get Aspera Transfer Executables', security: :low, before: :smtp,
              deprecation: {last: '4.30.0', message: 'use --sdk.url'})
            base.option(:locations_url, description: 'Ascp: URLs to get download locations of Aspera Transfer Daemon', allowed: Cli::Option::Type::STRING_ARRAY, on_set: Ascp::Installation.instance.method(:transferd_urls=), security: :low, before: :smtp,
              deprecation: {last: '4.30.0', message: 'use --sdk.locations'})
            base.option(:sdk_folder,    description: 'Ascp: Path to folder with ascp (or product with "product:")', on_set: Ascp::Installation.instance.method(:sdk_folder=), complete: :folder, security: :low, before: :smtp,
              deprecation: {last: '4.30.0', message: 'use --sdk.folder'})
          end

          # Value of a key of option `sdk`, else of the deprecated option that it replaces.
          # @param options [Cli::Parser] Options, with option `sdk` declared
          # @param key     [String]      Key of option `sdk`: `url`, `locations` or `folder`
          # @return [Object, nil] Value, `nil` if not set
          def sdk_value(options, key)
            value = options.get_option(:sdk).transform_keys(&:to_s)[key]
            value.nil? ? options.get_option(SDK_DEPRECATED.fetch(key)) : value
          end

          # `on_set` callback of option `sdk`: keys `locations` and `folder` set the state of `Ascp::Installation`, `url` is read with `sdk_value`.
          # @param value [Hash] Merged value of the option
          # @return [nil]
          def sdk_option=(value)
            value.transform_keys(&:to_s).each do |k, v|
              case k
              when 'url' then nil
              when 'locations' then Ascp::Installation.instance.transferd_urls = Array(v)
              when 'folder' then Ascp::Installation.instance.sdk_folder = v unless v.nil?
              else Aspera.error_unexpected_value(k, type: Cli::BadArgument) { 'Option sdk: key (url, locations, folder)' }
              end
            end
            nil
          end
        end

        # Set the SDK directory, checking default and former locations
        # If a product is selected for `ascp`, the SDK directory is still needed (keys, conf, transferd)
        def set_sdk_dir
          sdk_folder = AscpActions.sdk_value(options, 'folder')
          product_selected = Ascp::Installation.product_selector?(sdk_folder)
          return unless sdk_folder.nil? || product_selected
          @sdk_default_location = true
          Log.log.debug('SDK folder is not set, checking default')
          sdk_dir = Cli::Bootstrapper.default_app_main_folder(app_name: TRANSFERD_APP_NAME)
          Log.log.debug { "Checking: #{sdk_dir}" }
          if !Dir.exist?(sdk_dir)
            Log.log.debug { "No such folder: #{sdk_dir}" }
            former_sdk_folder = File.join(Cli::Bootstrapper.default_app_main_folder(app_name: Cli::Info::CMD_NAME), TRANSFERD_APP_NAME)
            Log.log.debug { "Checking: #{former_sdk_folder}" }
            sdk_dir = former_sdk_folder if Dir.exist?(former_sdk_folder)
          end
          Log.log.debug { "Using: #{sdk_dir}" }
          if product_selected
            Products::Transferd.sdk_directory = sdk_dir
          else
            options.set_option(:sdk, {'folder' => sdk_dir}, source: :default)
          end
        end

        def action_ascp_info(**)
          Secret::Hider.instance.add_secret_keys(Ascp::DataRepository::ELEMENTS)
          data = Ascp::Installation.instance.ascp_info
          data['ts'] = transfer.user_transfer_spec
          Ascp::DataRepository::ELEMENTS.each_with_object(data) { |i, h| h[i.to_s] = Ascp::DataRepository.instance.item(i) }
          Cli::Result::SingleObject.new(data)
        end

        def action_ascp_schema(agent_name: nil, **)
          schema = Aspera::Transfer::Spec::SCHEMA.current.merge({'$comment'=>'DO NOT EDIT, this file was generated from the YAML.'})
          schema['properties'] = schema['properties'].select { |_k, v| Aspera::Transfer::CommandLineBuilder.supported_by_agent(agent_name, v) } unless agent_name.nil?
          schema['properties'] = schema['properties'].sort.to_h
          Cli::Result::SingleObject.new(schema)
        end

        # @param kind [Symbol] `management`: codes of the management port, `session`: codes of sessions, as `errcode` in logs
        def action_ascp_errors(kind: :management, **)
          return Cli::Result::ObjectList.new(Ascp::SessionErrors.list) if kind.eql?(:session)
          error_data = []
          Ascp::Management::ERRORS.each_pair do |code, prop|
            error_data.push(code: code, mnemonic: prop[:c], retry: prop[:r], info: prop[:a])
          end
          Cli::Result::ObjectList.new(error_data)
        end

        # @param agent [Symbol] Name of an agent
        # @return [String, nil] Schema of the parameters of the agent: component `<Name>AgentOptions` of the schema of option `transfer` (declared by the bundle that provides the agent); `nil` if none or if it has no parameter
        def agent_schema_key(agent)
          # Variant of `TransferAgentOptions`, see `Schema::Registry#add_variants`
          component = "#{agent.to_s.snake_to_capital}AgentOptions"
          key = TransferAgent::TRANSFER_OPTION_SCHEMA.split(':', 2).first
          schema = Schema::Registry.instance.reader(key)['components']['schemas'][component]
          return if schema.nil? || schema['properties'].to_h.empty?
          "#{key}:components.schemas.#{component}"
        end
        private :agent_schema_key

        def action_agents_list(**)
          rows = Aspera::Agent::Factory::ALL.map do |sym, names|
            schema_key = agent_schema_key(sym)
            param_names =
              if schema_key
                Schema::Registry.instance.reader(schema_key).current['properties']&.keys&.sort&.join(', ') || ''
              else
                ''
              end
            {
              'name'       => sym.to_s,
              'short'      => names[:short].to_s,
              'parameters' => param_names
            }
          end.sort_by { |r| r['name'] }
          Cli::Result::ObjectList.new(rows, fields: %w[name short parameters])
        end

        def action_agents_show(agent_name:, **)
          names = Aspera::Agent::Factory::ALL[agent_name]
          schema_key = agent_schema_key(agent_name)
          Cli::Result::SingleObject.new({
            'name'        => agent_name.to_s,
            'short'       => names[:short].to_s,
            'description' => schema_key ? Schema::Registry.instance.reader(schema_key).current['description'].to_s : '(no configurable parameters)'
          })
        end

        def action_agents_parameters(agent_name:, **)
          schema_key = agent_schema_key(agent_name)
          return Cli::Result::Nothing.new if schema_key.nil?
          builder = Schema::Documentation.new(Cli::TerminalFormatter, Schema::Registry.instance.reader(schema_key)).build
          Cli::Result::ObjectList.new(builder.rows, fields: builder.columns)
        end
      end
    end
  end
end
