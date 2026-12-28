# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../agent/base'
require_relative '../../transfer/spec'
require_relative 'api'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../oauth/client/factory'
require_relative '../../rest/poll_reader'
require_relative '../../hash_ext'
using Aspera::HashExt

module Aspera
  module Plugins
    module Node
      # this singleton class is used by the CLI to provide a common interface to start a transfer
      # before using it, the use must set the `node_api` member.
      class Agent < Aspera::Agent::Base
        class << self
          # Re-query a previously started transfer via the Node REST API.
          # agent_params must contain 'url', 'username', 'password' (and optionally 'root_id').
          # @return [Hash] normalized status hash
          # @raise [ParameterError] A parameter is missing: the password of the agent is not saved with the job
          def transfer_status(transfer_id, agent_params)
            missing = %w[url password].select { |name| agent_params[name].nil? }
            Aspera.assert(missing.empty?, type: ParameterError) { "missing in option transfer: #{missing.join(', ')}" }
            rest_params = {base_url: agent_params['url']}
            if OAuth::Factory.bearer_auth?(agent_params['password'])
              rest_params[:headers] = Api.bearer_headers(agent_params['password'], access_key: agent_params['username'])
            else
              rest_params[:auth] = {type: :basic, username: agent_params['username'], password: agent_params['password']}
            end
            node_api = Rest::Client.new(**rest_params, errors: Api::ERROR_HANDLERS)
            data = node_api.read("ops/transfers/#{transfer_id}") || {'status' => 'unknown'}
            normalize_status(data).to_async
          end

          # @param data [Hash] Transfer given by the Node API
          # @return [Aspera::Agent::Status]
          def normalize_status(data)
            status, error = data.values_at('status', 'error_desc')
            error = error.to_s
            precalc = data['precalc'] if data['precalc'].is_a?(Hash) && data['precalc']['status'].eql?('ready')
            state, message =
              case status
              when 'waiting', 'partially_completed', 'paused', 'unknown', 'waiting(read error)' then [:waiting, status]
              when 'running' then [:running, error.empty? ? status : "#{status} (#{error})"]
              when 'completed' then [:completed, nil]
              when 'failed', 'canceled'
                # Bug in HSTS ? transfer is marked failed, but there is no reason
                if status.eql?('failed') && data['error_code'].eql?(0) && error.empty?
                  [:completed, nil]
                else
                  [status.eql?('failed') ? :failed : :cancelled, "status: #{status}. code: #{data['error_code']}. description: #{error}"]
                end
              else [:unknown, "unknown status: #{status}: #{error}"]
              end
            Aspera::Agent::Status.new(state, transferred: data['bytes_transferred'], expected: precalc&.fetch('bytes_expected', nil), message: message, error: error)
          end
        end

        # Base options used: `progress`, `preset_lookup` (when `url` is not given)
        # @param url          [String] the base url of the node api, else from the default preset of plugin `node`
        # @param username     [String] the username to use for the node api
        # @param password     [String] the password to use for the node api
        # @param root_id      [String] root file id if the node is an access key
        # @param base_options [Hash] base options (see `Base#initialize`)
        def initialize(
          url:      nil,
          username: nil,
          password: nil,
          root_id:  nil,
          **base_options
        )
          super(**base_options)
          node_params = {url: url, username: username, password: password, root_id: root_id}.compact
          # No URL: parameters of the default preset of plugin `node` (override the given ones)
          if url.nil?
            preset = preset_values(:node)
            node_params.merge!(preset.symbolize_keys) unless preset.nil?
          end
          setup_api(**node_params)
          # TODO: currently only supports one transfer. This is bad shortcut. but ok for CLI.
          @transfer_id = nil
        end

        # Files are read and written on the node, not on the local system
        # @return [Boolean] `false`
        def local_files?
          false
        end

        # generic method
        # :reek:UnusedParameters token_regenerator
        def start_transfer(transfer_spec, token_regenerator: nil)
          # add root id if access key
          if !@root_id.nil?
            case transfer_spec['direction']
            when Aspera::Transfer::Spec::DIRECTION_SEND then transfer_spec['source_root_id'] = @root_id
            when Aspera::Transfer::Spec::DIRECTION_RECEIVE then transfer_spec['destination_root_id'] = @root_id
            else Aspera.error_unexpected_value(transfer_spec['direction'])
            end
          end
          # add mandatory retry parameter for node api
          ts_tags = transfer_spec['tags']
          ts_tags[Aspera::Transfer::Spec::TAG_RESERVED]['xfer_retry'] ||= 150 if ts_tags.is_a?(Hash) && ts_tags[Aspera::Transfer::Spec::TAG_RESERVED].is_a?(Hash)
          # Optimization in case of sending to the same node
          # TODO: probably remove this, as /etc/hosts shall be used for that on server side.
          transfer_spec['remote_host'] = '127.0.0.1' if !transfer_spec['wss_enabled'] && transfer_spec['remote_host'].eql?(URI.parse(node_api_.base_url).host)
          Aspera::Transfer::Spec.for_agent(transfer_spec, :node)
          resp = node_api_.create('ops/transfers', transfer_spec)
          @transfer_id = resp['id']
          Log.log.debug { "tr_id=#{@transfer_id}" }
          return @transfer_id
        end

        def wait_for_transfers_completion
          @status_reader = Rest::PollReader.new("transfer #{@transfer_id}")
          poll_until_done { current_status }
        end

        private

        # @return [Aspera::Agent::Status] Status read from the node, or `waiting` if it is not available for a short time
        # @raise [StandardError] The status is not available for too long
        def current_status
          @status_reader.read do
            # status is empty sometimes with status 200...
            self.class.normalize_status(node_api_.read("ops/transfers/#{@transfer_id}") || {'status' => 'unknown'})
          end || Aspera::Agent::Status.new(:waiting, message: 'waiting(api error)')
        end

        # Keywords are checked here: missing or unknown ones raise `ArgumentError`
        # @param url      [String] the base url of the node api
        # @param username [String] the username to use for the node api
        # @param password [String] the password to use for the node api
        # @param root_id  [String] root file id if the node is an access key
        def setup_api(url:, username:, password:, root_id: nil)
          # root id is required for access key
          @root_id = root_id
          rest_params = {base_url: url}
          if OAuth::Factory.bearer_auth?(password)
            Aspera.assert(!@root_id.nil?, 'root_id is required with a bearer token (access key)', type: ParameterError)
            rest_params[:headers] = Api.bearer_headers(password, access_key: username)
          else
            rest_params[:auth] = {
              type:     :basic,
              username: username,
              password: password
            }
          end
          @node_api = Rest::Client.new(**rest_params, errors: Api::ERROR_HANDLERS)
        end

        # used internally to ensure node api is set before using.
        def node_api_
          Aspera.assert(!@node_api.nil?, 'Before using this object, set the node_api attribute to a Aspera::Rest::Client object')
          return @node_api
        end
      end
    end
  end
end
