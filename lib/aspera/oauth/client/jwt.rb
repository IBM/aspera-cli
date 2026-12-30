# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'base'
require_relative '../../environment'
require_relative '../../assert'
require 'securerandom'
require 'openssl'
module Aspera
  module OAuth
    # remove 5 minutes to account for time offset between client and server (TODO: configurable?)
    Factory.instance.parameters[:jwt_accepted_offset_sec] = 300
    # one hour validity (TODO: configurable?)
    Factory.instance.parameters[:jwt_expiry_offset_sec] = 3600
    # Authentication using private key
    # https://tools.ietf.org/html/rfc7523
    # https://tools.ietf.org/html/rfc7519
    class Jwt < Base
      class << self
        def generate_rsa_private_key(path:, length: DEFAULT_PRIV_KEY_LENGTH)
          priv_key = OpenSSL::PKey::RSA.new(length)
          Environment.write_file_restricted(path, force: true) { priv_key.to_s }
          Environment.write_file_restricted("#{path}.pub", force: true) { priv_key.public_key.to_s }
          nil
        end
      end
      DEFAULT_PRIV_KEY_LENGTH = 4096
      GRANT_TYPE = 'urn:ietf:params:oauth:grant-type:jwt-bearer'
      # @param private_key_obj  [OpenSSL::PKey::RSA] private key object
      # @param payload          [Hash] payload to be included in the JWT, e.g. `iss`, `sub`, `aud`, and `scope` for a server that takes it there (Google)
      # @param headers          [Hash] headers to be included in the JWT
      # @param max_lifetime_sec [Integer, nil] Maximum validity of the JWT (`exp` - `iat`), e.g. `3600` for Google, `nil`: no limit
      # @param include_secret   [Boolean] `false`: `client_secret` of `params`, if any, is not sent with the JWT, only to refresh the token: for a server where the signature is enough
      # @param cache_ids        [Array] Unique identifiers of the caller for the cache id, `sub` and `scope` of the payload are added
      def initialize(
        private_key_obj:,
        payload:,
        headers: {},
        max_lifetime_sec: nil,
        include_secret: true,
        cache_ids: [],
        **base_params
      )
        Aspera.assert_type(private_key_obj, OpenSSL::PKey::RSA) { 'private_key_obj' }
        Aspera.assert_type(payload, Hash) { 'payload' }
        Aspera.assert_type(headers, Hash) { 'headers' }
        Aspera.assert_type(max_lifetime_sec, Integer, NilClass) { 'max_lifetime_sec' }
        Aspera.assert_type(cache_ids, Array) { 'cache ids' }
        # `nil` (e.g. no `scope` in payload) is not in the cache id
        new_cache_ids = cache_ids.clone.push(payload[:sub], payload[:scope])
        super(**base_params, cache_ids: new_cache_ids, credential: private_key_obj.to_der)
        @private_key_obj = private_key_obj
        @additional_payload = payload
        @headers = headers
        @max_lifetime_sec = max_lifetime_sec
        @include_secret = include_secret
      end

      def create_token
        require 'jwt'
        seconds_since_epoch = Time.now.to_i
        Log.log.debug { "seconds_since_epoch=#{seconds_since_epoch}" }
        issued_at = seconds_since_epoch - OAuth::Factory.instance.parameters[:jwt_accepted_offset_sec] + 1
        expires_at = seconds_since_epoch + OAuth::Factory.instance.parameters[:jwt_expiry_offset_sec]
        expires_at = [expires_at, issued_at + @max_lifetime_sec].min unless @max_lifetime_sec.nil?
        jwt_payload = {
          exp: expires_at, # expiration time
          nbf: seconds_since_epoch - OAuth::Factory.instance.parameters[:jwt_accepted_offset_sec], # not before
          iat: issued_at, # issued at
          jti: SecureRandom.uuid # JWT id
        }.merge(@additional_payload)
        Log.dump(:jwt_payload, jwt_payload)
        # The key is not in the request, only a signature made with it
        Rest::Parameters.instance.egress_cb&.call(url: endpoint_url(path_token), auth: {private_key: @private_key_obj.to_pem})
        assertion = JWT.encode(jwt_payload, @private_key_obj, 'RS256', @headers)
        create_token_base(include_secret: @include_secret, grant_type: GRANT_TYPE, assertion: assertion)
      end
    end
    Factory.instance.register_token_creator(Jwt)
  end
end
