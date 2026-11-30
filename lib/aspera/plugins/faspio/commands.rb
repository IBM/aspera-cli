# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../rest'
require_relative '../../nagios'
require_relative '../../oauth/client/jwt'
require_relative '../../cli/plugins/basic_auth'

module Aspera
  module Plugins
    module Faspio
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::BasicAuth
        describe_option :url, 'URL of the faspio Gateway API, e.g. https://faspio.example.com'
        describe_option :username, 'User of the faspio Gateway (authentication `basic`)'
        describe_option :password, 'Password of the user of the faspio Gateway (authentication `basic`)'

        API_SCHEMA = 'faspio'
        application_name 'faspio Gateway'

        class << self
          # @return [Hash,NilClass]
          def detect(base_url)
            api = Rest::Client.new(base_url: base_url)
            data, http = api.read('ping', ret: :both)
            server_type = http['Server']
            return unless data.is_a?(Hash) && data.empty?
            return unless server_type.is_a?(String) && server_type.include?('faspio')
            return {
              version: server_type.gsub(%r{^.*/}, ''),
              url:     base_url
            }
          end
        end

        # @param wizard  [Wizard] The wizard object
        # @param app_url [String] Tested URL
        # @return [Hash] :preset_value, :test_args
        def wizard(wizard, app_url)
          auth_type = options.get_option(:auth, mandatory: wizard.required) || :basic
          preset_value = {
            url:  app_url,
            auth: auth_type.to_s
          }
          preset_ids = []
          case auth_type
          when :none
            # No credentials needed
          when :basic
            username = options.get_option(:username, mandatory: true)
            preset_value[:username] = username
            preset_value[:password] = options.get_option(:password, mandatory: true)
            preset_ids.push(username)
          when :jwt
            client_id = options.get_option(:client_id, mandatory: true)
            preset_value[:client_id] = client_id
            preset_value[:private_key] = options.get_option(:private_key, mandatory: true)
            passphrase = options.get_option(:passphrase)
            preset_value[:passphrase] = passphrase unless passphrase.nil?
            preset_ids.push(client_id)
          end
          return {
            preset_ids:   preset_ids,
            preset_value: preset_value,
            test_args:    'bridges list'
          }
        end

        command :health,  description: 'Check faspio Gateway health'
        command :metrics, description: 'Get Prometheus metrics'

        commands_under :bridges do
          crud_commands entity: 'bridges',
            api: :build_api,
            operations: %i[create list show delete],
            lookup: %w[name],
            body_component: API_SCHEMA
        end

        option :auth,        description: 'Type of authentication', allowed: %i[basic jwt none]
        option :client_id,   description: 'OAuth client identifier'
        option :private_key, description: 'OAuth JWT RSA private key PEM **value**'
        option :passphrase,  description: 'OAuth JWT RSA private key passphrase'

        # Build the REST API object based on the configured auth type.
        # @return [Rest::Client]
        def build_api
          base_url = options.get_option(:url, mandatory: true)
          case options.get_option(:auth, mandatory: true)
          when :none
            Rest::Client.new(base_url: base_url)
          when :basic
            basic_auth_api
          when :jwt
            app_client_id = options.get_option(:client_id, mandatory: true)
            Rest::Client.new(
              base_url: base_url,
              auth:     {
                type:            :oauth2,
                grant_method:    :jwt,
                base_url:        "#{base_url}/auth",
                params:          {
                  client_id: app_client_id
                },
                use_query:       true,
                payload:         {
                  iss: app_client_id, # issuer
                  sub: app_client_id  # subject
                },
                private_key_obj: OpenSSL::PKey::RSA.new(options.get_option(:private_key, mandatory: true), options.get_option(:passphrase)),
                headers:         {typ: 'JWT'}
              }
            )
          end
        end

        def action_health(**)
          nagios = Nagios.new
          begin
            result = build_api.read('ping')
            if result.is_a?(Hash) && result.empty?
              nagios.add_ok('api', 'answered ok')
            else
              nagios.add_critical('api', 'not expected answer')
            end
          rescue StandardError => e
            nagios.add_critical('api', e.to_s)
          end
          Cli::Result::ObjectList.new(nagios.status_list)
        end

        def action_metrics(**)
          Cli::Result::Text.new(build_api.read('metrics', headers: {'Accept' => 'text/plain'}))
        end
      end
    end
  end
end
