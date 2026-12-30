# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'factory'
require_relative 'token_error'
require_relative '../../rest/client'
require_relative '../../rest/network_error'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../secret/hider'
require_relative '../../mime'
require_relative '../../rainbow'
require 'date'
require 'time'
require 'json'
require 'openssl'
require 'securerandom'
using Rainbow

module Aspera
  module OAuth
    # OAuth 2 client for the REST client
    # Generate bearer token
    # Bearer tokens are cached in memory and in a file cache for later re-use
    # OAuth 2.0 Authorization Framework: https://tools.ietf.org/html/rfc6749
    # Bearer Token Usage: https://tools.ietf.org/html/rfc6750
    class Base
      Aspera.require_method!(:create_token)
      # Parameters of a token request that are credentials, but whose names do not denote a secret (see `Secret::Hider#secret?`)
      CREDENTIAL_PARAMS = %w[assertion code code_verifier].freeze
      # Hexadecimal characters of the digest of a secret that identifies the token (API key, token of a public link): two of them do not share a token
      ID_DIGEST_LENGTH = 24
      # Key of the digests of credentials (see {#cache_key}): only in the memory of this process
      CREDENTIAL_DIGEST_KEY = SecureRandom.bytes(32).freeze
      # HTTP codes (4XX) of a temporary refusal: the refresh token may still be valid
      TEMPORARY_REFUSAL_CODES = %w[408 429].freeze
      private_constant :CREDENTIAL_PARAMS, :ID_DIGEST_LENGTH, :TEMPORARY_REFUSAL_CODES, :CREDENTIAL_DIGEST_KEY
      class << self
        # @param path [String] Path of an end point
        # @return [Boolean] `true` if `path` is an absolute URL (`http` or `https`)
        def absolute_url?(path) = path.match?(%r{\Ahttps?://}i)

        # What identifies a token is saved with it, and shown by `config tokens list`:
        # a secret that tells tokens apart is there as a digest of fixed size, never as is.
        # @param value [String, nil] Secret (API key, token of a public link), not a password
        # @return [String, nil] Digest for `cache_ids`, `nil`: no value
        def id_digest(value)
          return if value.nil?
          OpenSSL::Digest::SHA256.hexdigest(value.to_s)[0, ID_DIGEST_LENGTH]
        end
      end
      # @param params         [Hash]    Parameters for token creation (client_id, client_secret, scope, etc...)
      # @param path_token     [String]  API end point to create a token: path from base URL, or absolute URL (`http` or `https`), e.g. on another host
      # @param use_query      [Boolean] Provide parameters in query instead of body
      # @param token_field    [String]  Field in result that contains the token, or dot-separated path of a nested field (e.g. `authed_user.access_token`)
      # @param cache_ids      [Array]   What identifies the token, in addition to the server, the client and the scope, e.g. the user.
      #   Saved with the token and displayed: a secret is given as a digest (see {Base.id_digest})
      # @param credential     [String, nil] Secret used by the token creator, if not in `params` or in the parameters for REST, e.g. a private key (see {#cache_key})
      # @param rest_params    [Hash]    Parameters for REST
      # @api public
      def initialize(
        params: {},
        path_token: 'token',
        use_query: false,
        token_field: Factory::TOKEN_FIELD,
        cache_ids: [],
        credential: nil,
        **rest_params
      )
        Aspera.assert_type(params, Hash)
        Aspera.assert_type(cache_ids, Array)
        # This is the OAuth API
        @api = Rest::Client.new(**rest_params)
        @params = params.dup.freeze
        @path_token = path_token
        @token_field = token_field
        @use_query = use_query
        cached_for = {
          url:       Factory.normalized_url(@api.base_url),
          grant:     Factory.class_to_id(self.class),
          ids:       cache_ids,
          client_id: @params[:client_id],
          scope:     @params[:scope]
        }
        @token_cache_id = Factory.cache_id(cached_for)
        # For display: without the absent values
        @cached_for = cached_for.merge(ids: cache_ids.flatten.compact).compact.freeze
        # Last token given by this object
        @last_token = nil
        @credential_digest = OpenSSL::HMAC.hexdigest('SHA256', CREDENTIAL_DIGEST_KEY, [credential, @params, rest_params.slice(:auth, :headers)].inspect)
      end

      # The OAuth API Object
      attr_reader :api
      # Parameters to generate token
      attr_reader :params
      # Sub path to generate token
      attr_reader :path_token

      # URL of an end point of the OAuth server
      # @param path [String] Path from the base URL, or absolute URL (`http` or `https`), used as is
      # @return [String] URL of the end point
      def endpoint_url(path)
        Base.absolute_url?(path) ? path : "#{@api.base_url}/#{path}"
      end

      # API and subpath to call an end point of the OAuth server
      # An absolute URL (e.g. token on another host than authorization) gets its own API, same parameters. It is used as is, also with a slash at its end.
      # The token cache id does not depend on it: it uses the base URL.
      # @param path [String] Path from the base URL, or absolute URL (`http` or `https`)
      # @return [Array(Rest::Client, String)] API and subpath
      def endpoint_api(path)
        return [@api, path] unless Base.absolute_url?(path)
        # End of the server: start of the path, or of the query
        server_end = path.index(%r{[/?]}, path.index('://') + 3) || path.length
        subpath = path[server_end..]
        subpath = subpath.delete_prefix('/') unless subpath.eql?('/')
        [Rest::Client.new(**@api.params.merge(base_url: path[0...server_end])), subpath]
      end

      # Parameters for token creation call
      # @param include_secret [Boolean] Add secret in default call parameters
      # @param other_params [Hash] Other parameters to merge
      # @return [Hash] Token creation parameters
      # @api public
      def base_parameters(include_secret: false, **other_params)
        (include_secret ? @params : @params.except(:client_secret)).merge(other_params)
      end

      # Helper method to create token as per RFC
      # @param include_secret [Boolean] Add secret in call parameters, unless the client authenticates with HTTP Basic (`auth`): it uses one method only (RFC 6749 2.3)
      # @param other_params [Hash] Additional parameter to base parameters
      # @return [Net::HTTPResponse] Raw HTTP response with token
      # @raise [Rest::CallError] If not 2XX code
      # @api public
      def create_token_base(include_secret: false, **other_params)
        Log.log.debug { 'Generating a new token'.bg(:green) }
        creation_params = base_parameters(include_secret: include_secret && !basic_auth?, **other_params)
        # Credentials of the request are hidden wherever they appear, e.g. logs of its body or URL
        Secret::Hider.instance.add_secrets_in(creation_params)
        Secret::Hider.instance.add_secret_values(*creation_params.filter_map { |k, v| v if CREDENTIAL_PARAMS.include?(k.to_s) })
        token_api, subpath = endpoint_api(@path_token)
        return token_api.create(subpath, nil, query: creation_params, ret: :resp) if @use_query
        token_api.create(subpath, creation_params, content_type: Mime::WWW, ret: :resp)
      end

      # Get the value of the HTTP `Authorization` header for this OAuth client, i.e. `Bearer <token>`.
      # The bearer token is obtained through {#token} (cached, refreshed or generated).
      # @return [String] Value suitable for Authorization header
      def authorization
        OAuth::Factory.bearer_authorization(token)
      end

      # Get the value of the HTTP `Authorization` header with a renewed token, i.e. `Bearer <token>`.
      # To be used when the server rejected the current token.
      # The bearer token is obtained through {#renew_token}.
      # @return [String] Value suitable for Authorization header
      def renewed_authorization
        OAuth::Factory.bearer_authorization(renew_token)
      end

      # Get a OAuth v2 token: the cached one, unless it expires soon, else a renewed one.
      # Checking expiration in advance helps a transfer agent which cannot renew the token itself
      # (`direct` agent is equipped with renewal code).
      # If the server rejects the token (API returns 4xx), call {#renew_token}.
      # @return [String] The bearer token
      def token
        usable_cached_token || Factory.instance.synchronize(cache_key) do
          # Maybe renewed by another process or thread in the meantime
          usable_cached_token || replace_token
        end
      end

      # Get a new OAuth v2 token, instead of the cached one.
      # If another process or thread already renewed the last token given by this object, its token is used:
      # a refresh token can often be used only once.
      # Else use the refresh token of the cached token, if any, else generate a new token.
      # @return [String] The bearer token
      # @raise [TokenError] No token given by the server
      def renew_token
        rejected_token = @last_token
        Factory.instance.synchronize(cache_key) do
          other_token = usable_cached_token unless rejected_token.nil?
          other_token.nil? || other_token.eql?(rejected_token) ? replace_token : other_token
        end
      end

      # Delete the cached token, if any, with its refresh token: the next call of {#token} creates a new one (e.g. after a logout).
      # @return [nil]
      # @api public
      def forget_token
        Factory.instance.persist_mgr.delete(cache_key)
        nil
      end

      private

      # @return [Boolean] `true` if the client authenticates with HTTP Basic
      def basic_auth? = @api.auth_params[:type].eql?(:basic)

      # Identifier of the token in the cache.
      # The cache in memory is shared by all the users of the library in the process, e.g. the steps of Orchestrator: the token obtained with a credential
      # is not given to a client that has another one (e.g. same user and wrong private key).
      # The cache in files belongs to one user: its identifiers, so the names of its files, do not depend on the credential.
      # @return [String] Identifier in the current cache
      def cache_key
        Factory.instance.persist_mgr.is_a?(PersistencyMemory) ? "#{@token_cache_id}_#{@credential_digest}" : @token_cache_id
      end

      # @return [Hash, nil] Token information from cache (see {Factory#get_token_info}), or `nil` if none
      def cached_token_info
        Factory.instance.get_token_info(cache_key, token_field: @token_field)
      end

      # @return [String, nil] The cached bearer token, or `nil` if none, or if it expires soon
      def usable_cached_token
        token_info = cached_token_info
        return if token_info.nil?
        return bearer_token(token_info[:data]) unless token_info[:expired]
        Log.log.trace1 { 'Cached token expires soon' }
        nil
      end

      # Refresh the cached token, else generate a new one, and save it in the cache.
      # The cached token stays in the cache until it is replaced, or until the server refuses its refresh token.
      # @return [String] The bearer token
      def replace_token
        cached_data = cached_token_info&.fetch(:data)
        if cached_data
          token_data = refreshed_token_data(cached_data)
          return bearer_token(token_data) if token_data
        end
        bearer_token(save_token_data(create_token))
      rescue Rest::CallError => e
        raise TokenError.from(e)
      end

      # Get a new token using the refresh token of the cached token.
      # NOTE: AoC admin token has no refresh token, and lives by default 1800 secs
      # @param cached_data [Hash{String => Object}] Cached token creation response
      # @return [Hash{String => Object}, nil] Token creation response, or `nil` if there is no refresh token or if refresh failed: a new token is to be generated
      # @raise [StandardError] The server cannot be reached: it cannot generate a new token either
      def refreshed_token_data(cached_data)
        refresh_token = cached_data['refresh_token']
        if refresh_token.nil? || refresh_token.eql?(Factory::REFRESH_NOT_SUPPORTED)
          Factory.instance.persist_mgr.delete(cache_key)
          return
        end
        http = create_token_base(include_secret: true, grant_type: 'refresh_token', refresh_token: refresh_token)
        # The server may not give a new refresh token: the same one is still used (RFC 6749 §6)
        save_token_data(http, previous: cached_data.slice('refresh_token', Factory::REFRESH_EXPIRES_AT_FIELD))
      rescue *Rest::NetworkError::ALL
        raise
      rescue StandardError => e
        Log.log.warn { "Refresh failed: #{e}" }
        Factory.instance.persist_mgr.delete(cache_key) if refused?(e)
        nil
      end

      # @param error [StandardError] Error of a refresh
      # @return [Boolean] `true` if the server refused the refresh token, `false` for an error that may be temporary (e.g. HTTP 503): it can be used later
      def refused?(error)
        # `TokenError`: answer without token (see {#save_token_data})
        return false unless error.is_a?(Rest::CallError) && !error.is_a?(TokenError) && error.response
        code = error.response.code.to_s
        # An error can be given with code 2XX
        code.start_with?('2', '4') && !TEMPORARY_REFUSAL_CODES.include?(code)
      end

      # Cache the token creation response
      # Adds `obtained_at` and, if the server gives `expires_in`, `expires_at` (expiration of an opaque token)
      # @param http     [Net::HTTPResponse] Response of the token creation (see {#create_token_base})
      # @param previous [Hash{String => Object}] Refresh token used, and its expiration if known: kept if the response has no refresh token
      # @return [Hash{String => Object}] Token creation response: `@token_field`, optional `refresh_token`, `expires_in`, ...
      # @raise [TokenError] Answer without token: it does not replace the cached token
      def save_token_data(http, previous: {})
        token_data = token_data_of(http)
        token_data = previous.merge(token_data) if token_data['refresh_token'].nil?
        now = Time.now
        token_data[Factory::OBTAINED_AT_FIELD] = now.utc.iso8601
        lifetime = Integer(token_data['expires_in'], exception: false)
        token_data[Factory::EXPIRES_AT_FIELD] = (now + lifetime).utc.iso8601 if lifetime && !token_data.key?(Factory::EXPIRES_AT_FIELD)
        # Lifetime of the refresh token, e.g. Keycloak (`0`: no expiration, e.g. offline token)
        refresh_lifetime = Integer(token_data['refresh_expires_in'], exception: false)
        token_data[Factory::REFRESH_EXPIRES_AT_FIELD] = (now + refresh_lifetime).utc.iso8601 if refresh_lifetime&.positive?
        cache_token_data(token_data)
        # Logs decoded token information
        cached_token_info
        token_data
      end

      # @param http [Net::HTTPResponse] Response of the token creation
      # @return [Hash{String => Object}] Its data, with a token
      # @raise [TokenError] Without the content: it can have a token
      def token_data_of(http)
        token_data = JSON.parse(http.body)
        return token_data unless Factory.token_value(token_data, @token_field).nil?
        names = " (fields: #{token_data.keys.join(', ')})" if token_data.is_a?(Hash)
        raise token_error("no field #{@token_field} in the response#{names}", http)
      rescue JSON::ParserError, TypeError
        raise token_error('not JSON in the response', http)
      end

      # @param message [String]            What is wrong in the response
      # @param http    [Net::HTTPResponse] Response of the token creation
      # @return [TokenError] Error
      def token_error(message, http)
        TokenError.new({messages: [message, endpoint_url(@path_token).split('?').first], response: http, data: http.body})
      end

      # Save in the cache, with what the token was obtained for
      # @param token_data [Hash{String => Object}] Token creation response
      # @return [nil]
      def cache_token_data(token_data)
        Factory.instance.persist_mgr.put(cache_key, JSON.generate(token_data.merge(Factory::CACHED_FOR_FIELD => @cached_for)))
        nil
      end

      # @param token_data [Hash{String => Object}] Token creation response
      # @return [String] The bearer token, registered as secret: hidden wherever it appears (logs, results)
      def bearer_token(token_data)
        token_value = Factory.token_value(token_data, @token_field)
        Aspera.assert(!token_value.nil?) { "API error: No such field in answer: #{@token_field}" }
        Secret::Hider.instance.add_secret_values(token_value, token_data['refresh_token'])
        @last_token = token_value
      end
    end
  end
end
