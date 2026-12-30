# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'base'
require_relative 'factory'

module Aspera
  module OAuth
    # Generic token creator
    class Generic < Base
      # @param cache_ids [Array] Unique identifiers of the caller for the cache id, added to those of this creator
      # @param base_params [Hash] Parameters of {Base}, e.g. `auth` of the token end point: with `type: :basic`, the client
      #   authenticates with HTTP Basic (RFC 6749 2.3.1), its `username` is the client ID, unless `params` has `client_id`.
      #   Else, `client_secret` of `params`, if any, is sent in the body with `client_id`.
      def initialize(
        grant_type:,
        response_type: nil,
        apikey: nil,
        receiver_client_ids: nil,
        cache_ids: [],
        **base_params
      )
        Aspera.assert_type(cache_ids, Array) { 'cache ids' }
        @basic_auth = base_params.dig(:auth, :type).eql?(:basic)
        basic_client_id = base_params.dig(:auth, :username) if @basic_auth && base_params.dig(:params, :client_id).nil?
        super(**base_params, cache_ids: [grant_type&.split(':')&.last, Base.id_digest(apikey), response_type, receiver_client_ids, basic_client_id, *cache_ids], credential: apikey)
        @create_params = {
          grant_type: grant_type
        }
        @create_params[:response_type] = response_type unless response_type.nil?
        @create_params[:apikey] = apikey unless apikey.nil?
        @create_params[:receiver_client_ids] = receiver_client_ids unless receiver_client_ids.nil?
      end

      def create_token
        # A client uses one method of authentication only in a request (RFC 6749 2.3)
        create_token_base(include_secret: !@basic_auth, **@create_params)
      end
    end
    Factory.instance.register_token_creator(Generic)
  end
end
