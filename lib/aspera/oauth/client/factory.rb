# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../log'
require_relative '../../persistency_memory'
require_relative '../../string_ext'
require 'singleton'
require 'base64'
require 'json'
require 'openssl'
require 'time'
require 'uri'
using Aspera::StringExt
module Aspera
  module OAuth
    # Factory to create tokens and manage their cache
    #
    # @!method self.instance
    #   Returns the singleton instance of Factory
    #   @return [Factory] the singleton instance
    class Factory
      include Singleton

      # prefix for persistency of tokens (simplify garbage collect)
      PERSIST_CATEGORY_TOKEN = 'token'
      # prefix for bearer authorization when in header
      SPACE_BEARER_AUTH_SCHEME = 'Bearer '
      TOKEN_FIELD = 'access_token'
      # Separator of the path of a nested token field, e.g. `authed_user.access_token`
      FIELD_PATH_SEPARATOR = '.'
      # fields added to the cached token creation response
      OBTAINED_AT_FIELD = 'obtained_at'
      EXPIRES_AT_FIELD = 'expires_at'
      # Expiration of the refresh token, if the server gives `refresh_expires_in` (e.g. Keycloak)
      REFRESH_EXPIRES_AT_FIELD = 'refresh_expires_at'
      # Field added to the cached token creation response: what the token was obtained for (server, grant, client, scope...), see {Factory.cache_id}
      CACHED_FOR_FIELD = 'cached_for'
      # Value of `refresh_token` of a server that does not give one
      REFRESH_NOT_SUPPORTED = 'not_supported'

      # Hexadecimal characters of the digest in the identifier of a cached token (128 bits)
      CACHE_DIGEST_LENGTH = 32

      private_constant :PERSIST_CATEGORY_TOKEN, :SPACE_BEARER_AUTH_SCHEME, :FIELD_PATH_SEPARATOR, :CACHE_DIGEST_LENGTH

      class << self
        # Format a token for use in Authorization header
        # @param token [String] The token alone
        # @return [String] Value suitable for Authorization header
        def bearer_authorization(token)
          return "#{SPACE_BEARER_AUTH_SCHEME}#{token}"
        end

        # Check if the authorization contains a bearer token
        # @param authorization [String] The authorization header value
        # @return [Boolean] true if the authorization contains a bearer token, i.e. auth scheme is bearer
        def bearer_auth?(authorization)
          return authorization.start_with?(SPACE_BEARER_AUTH_SCHEME)
        end

        # Extract only token from Authorization (remove scheme)
        # @param authorization [String] The authorization header value
        # @return [String] The bearer token without the scheme prefix
        def bearer_token(authorization)
          Aspera.assert(bearer_auth?(authorization)) { 'not a bearer token, wrong prefix scheme' }
          return authorization.delete_prefix(SPACE_BEARER_AUTH_SCHEME)
        end

        # Identifier of a token in the cache: also the name of its file.
        # A digest of all that the token was obtained for, without loss (case, punctuation, position of absent values): two different tokens do not have the same.
        # It is not readable: the cached token has the same information in field `cached_for`, displayed by `config tokens list`.
        # @param cached_for [Hash] What the token is obtained for: values that JSON can represent, always the same keys, in the same order
        # @return [String] Identifier, of fixed size
        def cache_id(cached_for)
          "#{PERSIST_CATEGORY_TOKEN}_#{OpenSSL::Digest::SHA256.hexdigest(JSON.generate(cached_for))[0, CACHE_DIGEST_LENGTH]}"
        end

        # The same URL written in another way (case of the host, default port, slash at the end) designates the same server
        # @param url [String] Base URL of the OAuth server
        # @return [String] URL in normal form, or as is if it is not valid
        def normalized_url(url)
          URI.parse(url).normalize.to_s.chomp('/')
        rescue URI::InvalidURIError
          url
        end

        # Value of the token in a token creation response
        # @param token_data  [Hash{String => Object}] Token creation response
        # @param token_field [String]                 Field that contains the token, or dot-separated path of a nested field, e.g. `authed_user.access_token`
        # @return [Object, nil] Value of the field, `nil` if absent (or an intermediate value is not a Hash)
        def token_value(token_data, token_field)
          token_field.split(FIELD_PATH_SEPARATOR).reduce(token_data) { |data, key| data.is_a?(Hash) ? data[key] : nil }
        end

        # Convert a class name to snake_case symbol
        # @param creator_class [Class] The class to convert
        # @return [Symbol] snake_case version of class name
        # @api public
        def class_to_id(creator_class)
          return creator_class.name.split('::').last.capital_to_snake.to_sym
        end
      end

      private

      # Initialize the factory with default parameters and empty collections
      def initialize
        # Cache of tokens: in the memory of the process, unless the application gives another one
        @persist = PersistencyMemory.new
        # `true`: unusable tokens are deleted from the cache on its first access
        @garbage_collect_pending = false
        # token creation methods
        @token_type_classes = {}
        # list of lambda
        @decoders = []
        # default parameters, others can be added by handlers
        @parameters = {
          # tokens whose end of validity is unknown (token, and refresh token if any) are discarded from cache after this duration in sec. since obtained
          token_cache_max_age:     30 * 86_400,
          # tokens valid for less than this duration in sec. will be regenerated
          token_refresh_threshold: 120,
          # tokens obtained since more than this duration in sec. will be regenerated (0: no limit)
          token_refresh_max_age:   0
        }
      end

      public

      attr_reader :parameters

      # Set the cache of tokens, e.g. `PersistencyFolder` to keep them after the end of the process (default: `PersistencyMemory`).
      # Unusable tokens are deleted on the first access to the cache, when the parameters (e.g. `token_cache_max_age` of a default preset of a plugin) are known.
      # @param manager [PersistencyFolder, PersistencyMemory] Cache, with methods `get`, `put`, `delete`, `garbage_collect` and `current_items`, and optional `synchronize`
      def persist_mgr=(manager)
        @persist = manager
        @garbage_collect_pending = true
      end

      # @return [PersistencyFolder, PersistencyMemory] Cache of tokens
      def persist_mgr
        if @garbage_collect_pending
          @garbage_collect_pending = false
          @persist.garbage_collect(PERSIST_CATEGORY_TOKEN) { |value, saved_at| unusable_token?(value, saved_at) }
        end
        return @persist
      end

      # Execute the block while no other thread, nor process for a cache in files, does it for the same token.
      # In the block, the cache gives the token as last saved, also by another process.
      # @param id [String] Identifier of token
      # @return [Object] Result of the block
      def synchronize(id, &block)
        # A cache given by an application may not have this method
        return yield unless persist_mgr.respond_to?(:synchronize)
        persist_mgr.synchronize(id, &block)
      end

      # Delete all existing tokens in cache
      # @return [Array<String>] List of deleted files (or identifiers, for a cache in memory)
      def flush_tokens
        persist_mgr.garbage_collect(PERSIST_CATEGORY_TOKEN)
      end

      # Retrieve all persisted tokens with their decoded information
      # @return [Array<Hash>] Array of token information hashes
      def persisted_tokens
        data = persist_mgr.current_items(PERSIST_CATEGORY_TOKEN)
        data.each.map do |k, v|
          info = {id: k}
          token_data = begin; JSON.parse(v); rescue StandardError; nil; end
          # First what identifies the token for the user
          info.merge!(token_data.slice(CACHED_FOR_FIELD), token_data) if token_data.is_a?(Hash)
          token_val = info.delete(TOKEN_FIELD) || info.delete('token')
          # Information decoded from the token, e.g. `exp` and `sub` of a JWT
          d = decode_token(token_val)
          info.merge!(d) if d.is_a?(Hash)
          info
        end
      end

      # Get token information from cache
      # @param id [String] identifier of token
      # @param token_field [String, nil] Field containing the token (or dot-separated path), or nil to auto-detect
      # @return [Hash] token internal information , including Date object for `expiration_date`
      def get_token_info(id, token_field: nil)
        token_raw_string = persist_mgr.get(id)
        return if token_raw_string.nil?
        token_data = JSON.parse(token_raw_string)
        Aspera.assert_type(token_data, Hash)
        decoded_token = decode_token(cached_token_value(token_data, token_field))
        info = {data: token_data}
        info[:decoded] = decoded_token if decoded_token.is_a?(Hash)
        expiration_date = token_expiration(token_data, decoded_token)
        unless expiration_date.nil?
          info[:expiration] = expiration_date
          info[:ttl_sec] = expiration_date - Time.now
          info[:expired] = info[:ttl_sec] < @parameters[:token_refresh_threshold]
        end
        # Force refresh of an old token, e.g. before its refresh token expires
        max_age = @parameters[:token_refresh_max_age].to_i
        obtained_at = token_data[OBTAINED_AT_FIELD]
        info[:expired] = true if max_age.positive? && obtained_at.is_a?(String) && Time.now - Time.parse(obtained_at) > max_age
        Log.dump(:token_info, info)
        return info
      end

      # A cached token is unusable when neither the token nor its refresh token can be used: deleted from the cache.
      # - With a refresh token: when the refresh token expires (`refresh_expires_at`), else `token_cache_max_age` after it was obtained, and not before the token expires.
      # - Without: when the token expires, else `token_cache_max_age` after it was obtained.
      # Keeping a refresh token that has expired costs one failed refresh, then a new token is created.
      # @param value    [String] Cached token creation response (JSON)
      # @param saved_at [Time]   Time of the last save of the cache, used if the time the token was obtained is not cached
      # @return [Boolean] `true` if the cached token can no longer be used
      def unusable_token?(value, saved_at)
        token_data = JSON.parse(value)
        return true unless token_data.is_a?(Hash)
        obtained_at = token_data[OBTAINED_AT_FIELD].is_a?(String) ? Time.parse(token_data[OBTAINED_AT_FIELD]) : saved_at
        unknown_end = obtained_at + @parameters[:token_cache_max_age]
        token_end = token_expiration(token_data, decode_token(cached_token_value(token_data, nil)))
        end_of_use =
          if token_data['refresh_token'].nil? || token_data['refresh_token'].eql?(REFRESH_NOT_SUPPORTED)
            token_end || unknown_end
          else
            refresh_end = token_data[REFRESH_EXPIRES_AT_FIELD].is_a?(String) ? Time.parse(token_data[REFRESH_EXPIRES_AT_FIELD]) : unknown_end
            [token_end, refresh_end].compact.max
          end
        Time.now > end_of_use
      rescue JSON::ParserError, ArgumentError, TypeError => e
        Log.log.debug { "Unreadable cached token: #{e}" }
        true
      end

      # Register a bearer token decoder for inspecting token properties
      # @param method [Proc] The decoder lambda/proc to register
      # @return [nil]
      def register_decoder(method)
        @decoders.push(method)
        nil
      end

      # Decode a token using all registered decoders
      # @param token [String] The token to decode
      # @return [Hash, nil] Decoded token data or nil if no decoder succeeded
      def decode_token(token)
        @decoders.each do |decoder|
          result = begin; decoder.call(token); rescue StandardError; nil; end
          return result unless result.nil?
        end
        return
      end

      # Register a token creation method
      # @param creator_class [Class] The token creator class to register
      # @return [nil]
      # @api public
      def register_token_creator(creator_class)
        Aspera.assert_type(creator_class, Class)
        id = Factory.class_to_id(creator_class)
        Log.log.debug { "registering creator for #{id}" }
        @token_type_classes[id] = creator_class
        nil
      end

      # Create a token creator instance for the specified grant method
      # The class of the grant method is registered by its file (`register_token_creator`): the caller requires it.
      # @param parameters [Hash] Parameters including :grant_method and creator-specific options
      # @return [Object] An instance of the registered token creator class
      def create(**parameters)
        Aspera.assert_type(parameters, Hash)
        id = parameters[:grant_method]
        Aspera.assert(@token_type_classes.key?(id)) { "token grant method unknown: '#{id}'" }
        create_parameters = parameters.reject { |k, _v| k.eql?(:grant_method) }
        @token_type_classes[id].new(**create_parameters)
      end

      private

      # @param token_data  [Hash]        Cached token creation response
      # @param token_field [String, nil] Field containing the token (or dot-separated path), or `nil` for the usual fields
      # @return [String, nil] Value of the token
      def cached_token_value(token_data, token_field)
        (self.class.token_value(token_data, token_field) unless token_field.nil?) || token_data[TOKEN_FIELD] || token_data['token']
      end

      # @param token_data    [Hash]      Cached token creation response
      # @param decoded_token [Hash, nil] Decoded token (e.g. JWT)
      # @return [Time, nil] Expiration of the token: in the token, else as given with its creation (`expires_in`), else `nil` if unknown
      def token_expiration(token_data, decoded_token)
        if    decoded_token.is_a?(Hash) && decoded_token['expires_at'].is_a?(String) then Time.parse(decoded_token['expires_at'])
        elsif decoded_token.is_a?(Hash) && decoded_token['exp'].is_a?(Integer)       then Time.at(decoded_token['exp'])
        elsif token_data[EXPIRES_AT_FIELD].is_a?(String)                             then Time.parse(token_data[EXPIRES_AT_FIELD])
        end
      end
    end
    # JSON Web Signature (JWS) compact serialization: https://datatracker.ietf.org/doc/html/rfc7515
    Factory.instance.register_decoder(lambda { |token| parts = token.split('.'); Aspera.assert_values(parts.length, [3]) { 'JWS token parts' }; JSON.parse(Base64.decode64(parts[1])) }) # rubocop:disable Style/Semicolon
  end
end
