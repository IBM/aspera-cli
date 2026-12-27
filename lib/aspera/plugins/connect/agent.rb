# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../agent/base'
require_relative '../../products/connect'
require_relative '../../products/desktop'
require_relative '../../products'
require_relative '../../rest'
require_relative '../../transfer/spec'
require_relative '../../environment'
require_relative '../../rainbow'
require 'securerandom'
using Rainbow

module Aspera
  module Plugins
    module Connect
      class Agent < Aspera::Agent::Base
        # try twice the main init url in sequence
        CONNECT_START_URIS = ['fasp://initialize', 'fasp://initialize', 'aspera-drive://initialize', 'https://test-connect.ibmaspera.com/'].freeze
        # delay between each try to start connect
        SLEEP_SEC_BETWEEN_RETRY = 5
        # Connect is end of life in 2027, replaced by Aspera for Desktop
        DEPRECATION_MESSAGE = "#{Aspera::Products::Connect::APP_NAME} will be deprecated in 2027: use #{Aspera::Products::Desktop::APP_NAME} instead (--transfer=desktop)".freeze
        private_constant :CONNECT_START_URIS, :SLEEP_SEC_BETWEEN_RETRY, :DEPRECATION_MESSAGE

        class << self
          # Uses the local Connect application, on the local host: refused at level `high` (see `Cli::Security`).
          def required_security_level(_options) = :medium

          # Re-query a previously started transfer via the Connect REST API.
          # agent_params must contain 'app_id'; the Connect URL is auto-discovered.
          # @return [Hash] normalized status hash
          def transfer_status(transfer_id, agent_params)
            connect_api = Rest::Client.new(
              base_url: "#{connect_api_url}/v5/connect",
              headers:  {'Origin' => Rest::Parameters.instance.user_agent}
            )
            tr_info = connect_api.create("transfers/info/#{transfer_id}", {'aspera_connect_settings' => {'app_id' => agent_params['app_id']}})
            normalize_status(tr_info['transfer_info']).to_async
          end

          # @param transfer [Hash, nil] Field `transfer_info` given by Connect
          # @return [Aspera::Agent::Status]
          def normalize_status(transfer)
            return Aspera::Agent::Status.new(:waiting, message: 'no information') unless transfer.is_a?(Hash)
            Aspera::Agent::Status.from_client_app(transfer)
          end

          # Auto-discover the Connect API base URL from its local URI file.
          def connect_api_url
            folder = File.join(Aspera::Products.find(Aspera::Products::Connect.locations).first[:run_root], 'var', 'run')
            ['', 's'].each do |ext|
              uri_file = File.join(folder, "http#{ext}.uri")
              return File.open(uri_file, &:gets).strip if File.exist?(uri_file)
            end
            raise "no connect uri file found in #{folder}"
          end
        end

        # @param remote_hosts [Array<String>, nil] Transfer spec parameter `remote_hosts`, if not `nil`
        # @param base_options [Hash] Base class options
        def initialize(remote_hosts: nil, **base_options)
          super(**base_options)
          Log.log.warn { DEPRECATION_MESSAGE.red }
          Aspera.assert_array_all(remote_hosts, String, type: ParameterError) { 'remote_hosts' } unless remote_hosts.nil?
          @remote_hosts = remote_hosts
          @transfer_id = nil
          @connect_settings = {
            'app_id' => SecureRandom.uuid
          }
          Aspera.assert(Environment.instance.graphical?, type: EnvironmentError) { 'Using connect requires a graphical environment' }
          method_index = 0
          begin
            # raise exception if connect not started and file does not exist
            connect_url = self.class.connect_api_url
            Log.log.debug { "found: #{connect_url}" }
            @connect_api = Rest::Client.new(
              base_url: "#{connect_url}/v5/connect", # could use v6 also now
              headers: {'Origin' => Rest::Parameters.instance.user_agent}
            )
            connect_info = @connect_api.read('info/version')
            Log.log.debug('Connect was reached') if method_index > 0
            Log.dump(:connect_version, connect_info)
          rescue StandardError => e # Errno::ECONNREFUSED
            Log.log.debug { "Exception: #{e}" }
            start_url = CONNECT_START_URIS[method_index]
            method_index += 1
            Aspera.assert(!start_url.nil?) { "Unable to start connect #{method_index} times" }
            Log.log.warn { "Aspera Connect is not started (#{e}). Trying to start it ##{method_index}..." }
            Environment.instance.open_uri_graphical(start_url)
            sleep(SLEEP_SEC_BETWEEN_RETRY)
            retry
          end
        end

        # @return [String] URL of the local application
        def api_url = @connect_api.base_url

        # Returns the app_id so callers can persist it in agent_params.
        def app_id
          @connect_settings['app_id']
        end

        # @return [Hash] `app_id`: for `transfer_status`
        def async_params
          {'app_id' => app_id}
        end

        # :reek:UnusedParameters token_regenerator
        def start_transfer(transfer_spec, token_regenerator: nil)
          transfer_spec['remote_hosts'] = @remote_hosts unless @remote_hosts.nil?
          Aspera::Transfer::Spec.for_agent(transfer_spec, :connect)
          if transfer_spec['direction'] == 'send'
            Log.log.warn { "Connect requires upload selection using GUI, ignoring #{transfer_spec['paths']}".red }
            transfer_spec.delete('paths')
            selection = @connect_api.create('windows/select-open-file-dialog/', {
              'aspera_connect_settings' => @connect_settings,
              'title'                   => 'Select Files',
              'suggestedName'           => '',
              'allowMultipleSelection'  => true,
              'allowedFileTypes'        => ''
            })
            transfer_spec['paths'] = selection['dataTransfer']['files'].map { |i| {'source' => i['name']} }
          end
          # if there is a token, we ask connect client to use well known ssh private keys
          # instead of asking password
          transfer_spec['authentication'] = 'token' if transfer_spec.key?('token')
          connect_transfer_args = {
            'aspera_connect_settings' => @connect_settings.merge({
              'request_id'    => SecureRandom.uuid,
              'allow_dialogs' => true
            }),
            'transfer_specs'          => [{
              'transfer_spec' => transfer_spec
            }]
          }
          # asynchronous anyway
          res = @connect_api.create('transfers/start', connect_transfer_args)
          @transfer_id = res['transfer_specs'].first['transfer_spec']['tags'][Aspera::Transfer::Spec::TAG_RESERVED]['xfer_id']
        end

        def wait_for_transfers_completion
          poll_until_done do
            info = @connect_api.create("transfers/info/#{@transfer_id}", {'aspera_connect_settings' => @connect_settings})
            Log.dump(:tr_info, info, level: :trace1)
            self.class.normalize_status(info['transfer_info'])
          end
        end
      end
    end
  end
end
