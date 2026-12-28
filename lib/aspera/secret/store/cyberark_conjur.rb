# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'cyberark_base'
require 'base64'

module Aspera
  module Secret
    module Store
      # Read secrets of CyberArk Conjur (open source, Secrets Manager self-hosted and SaaS)
      # https://github.com/cyberark/conjur-openapi-spec
      #
      # A label, or the path of a reference, is the identifier of a variable, e.g. `ops/db/password`.
      # A value that is a JSON object has fields, else its only field is `password`, which is the default field.
      class CyberarkConjur < CyberarkBase
        NAME = 'CyberArk Conjur'
        PARAMETERS = %i[url account login api_key ca_file].freeze
        KIND = 'variable'
        # Seconds, if the token does not tell it
        TOKEN_LIFETIME = 480
        # The token is renewed after this part of its lifetime
        RENEW_RATIO = 2.0 / 3
        # The variable is visible for login, not its value
        class Forbidden < Error
        end
        # Codes of HTTP → class and reason
        HTTP_ERRORS = {
          '401' => [AuthenticationError, 'access refused'],
          '403' => [Forbidden, 'login has no permission to read the value'],
          '404' => [NotFound, 'no variable, no value, or not visible for login']
        }.freeze
        private_constant :KIND, :TOKEN_LIFETIME, :RENEW_RATIO, :Forbidden, :HTTP_ERRORS

        class << self
          def arguments(params)
            missing = PARAMETERS - [:ca_file] - params.keys
            raise Error, "missing keys: #{missing.join(', ')}" unless missing.empty?
            params
          end
        end

        # @param url     [String]      URL of Conjur, e.g. `https://conjur.example.com`, or `https://<TENANT>.secretsmgr.cyberark.cloud/api`
        # @param account [String]      Account (organization), `conjur` for SaaS
        # @param login   [String]      User, or `host/<id>`
        # @param api_key [String]      API key of login: the value, or `@file:<path>`, read again when it is modified
        # @param ca_file [String, nil] File with the CA certificates of the server
        def initialize(url:, account:, login:, api_key:, ca_file: nil)
          super(url: url, ca_file: ca_file)
          @account = text_parameter('account', account)
          @login = text_parameter('login', login)
          @api_key = Bootstrap.new('api_key', api_key)
          # Access token in base64, time of its renewal (monotonic), and modification time of the file of API key
          @token = @renew_at = @api_key_mtime = nil
          @token_lock = Mutex.new
        end

        def info
          {
            source:  'conjur',
            url:     @url,
            account: @account,
            login:   @login,
            auth:    @api_key.file? ? 'API key file' : 'API key'
          }
        end

        # Labels of the variables visible for login, also those whose value it cannot read
        def ids
          prefix = "#{@account}:#{KIND}:"
          resources.map { |resource| {label: resource['id'].to_s.delete_prefix(prefix)} }
        end

        # Secrets that login can read
        def all
          ids.filter_map do |item|
            get(label: item[:label], exception: false)
          rescue Forbidden => e
            Log.log.warn { "#{item[:label]}: #{e.message}" }
            nil
          end
        end

        def get(label:, exception: true)
          readable_fields(fields_of(read(label))).merge(label: label)
        rescue NotFound
          raise if exception
          nil
        end

        def check_reference(ref)
          super
          check_identifier(ref.path)
        end

        def read_reference(ref)
          {value: field_value(fields_of(read(ref.path)), ref, default: DEFAULT_FIELD), version: nil, updated_time: nil}
        end

        def read_fields(ref)
          {fields: field_names(fields_of(read(ref.path))), version: nil, updated_time: nil}
        end

        # Variables and folders of a folder: identifiers are paths
        # @param path [String] Folder, `/` at the end optional, empty for the top
        def list_folder(path, options = {})
          check_list_options(options)
          folder = path.delete_suffix('/')
          check_identifier(folder) unless folder.empty?
          prefix = folder.empty? ? '' : "#{folder}/"
          entries = ids.filter_map do |item|
            next unless item[:label].start_with?(prefix)
            name, rest = item[:label].delete_prefix(prefix).split('/', 2)
            {name: name, folder: !rest.nil?}
          end
          entries.uniq.sort_by { |entry| [entry[:name], entry[:folder] ? 0 : 1] }
        end

        private

        # @param identifier [String] Identifier of variable
        # @raise [Error] Could be read as another path
        def check_identifier(identifier)
          raise Error, "invalid path: #{identifier}" if identifier.match?(/[[:cntrl:]]/) || identifier.split('/', -1).any? { |s| INVALID_SEGMENTS.include?(s) }
          nil
        end

        # @param identifier [String] Identifier of variable
        # @return [String] Value of variable
        # @raise [NotFound] No variable, or no value
        def read(identifier)
          check_identifier(identifier)
          response = authenticated_get("secrets/#{encode(@account)}/#{KIND}/#{encode(identifier)}")
          value = utf8_body(response)
          Hider.instance.add_secret_values(value)
          value
        end

        # @param value [String] Value of variable
        # @return [Hash] Fields: those of the JSON object, else `password`
        def fields_of(value)
          json_object(value) || {DEFAULT_FIELD => value}
        end

        # The server limits the size of a list, without telling that it is not complete: next pages have the size of the first one
        # @return [Array<Hash>] All the variables visible for login
        def resources
          result = []
          page_size = nil
          loop do
            query = page_size.nil? ? {} : {'offset' => result.size.to_s, 'limit' => page_size.to_s}
            page = json_body(authenticated_get("resources/#{encode(@account)}/#{KIND}", query: query))
            raise Error, "#{NAME}: unexpected response, check url" unless page.is_a?(Array)
            result.concat(page)
            page_size ||= page.size
            return result if page.empty? || page.size < page_size
          end
        end

        # `GET` with the access token. On `401`, once again with a new token.
        # @return [Net::HTTPResponse] Successful response
        def authenticated_get(path, query: {})
          token = access_token
          response = request('GET', path, query: query, headers: token_header(token))
          response = request('GET', path, query: query, headers: token_header(access_token(refused: token))) if response.is_a?(Net::HTTPUnauthorized)
          return response if response.is_a?(Net::HTTPOK)
          type, reason = HTTP_ERRORS[response.code] || [Error, 'request refused']
          raise type, "#{NAME}: #{response.code}: #{reason}"
        end

        def token_header(token) = {'Authorization' => "Token token=\"#{token}\""}

        # @param refused [String, nil] Token refused by the server, replaced unless another thread already did it
        # @return [String] Access token in base64, a new one if needed
        def access_token(refused: nil)
          @token_lock.synchronize do
            mtime = @api_key.mtime
            login if @token.nil? || @token.eql?(refused) || monotonic_time >= @renew_at || !mtime.eql?(@api_key_mtime)
            @api_key_mtime = mtime
            @token
          end
        end

        # Get an access token with the API key
        def login
          @token = nil
          response = request('POST', "authn/#{encode(@account)}/#{encode(@login)}/authenticate", body: @api_key.value, headers: {'Accept-Encoding' => 'base64', 'Content-Type' => 'text/plain'})
          raise AuthenticationError, "#{NAME}: 401: login refused, check login and its API key" if response.is_a?(Net::HTTPUnauthorized)
          raise Error, "#{NAME}: #{response.code}: authentication failed, check url and account" unless response.is_a?(Net::HTTPOK)
          token = response.body.to_s
          # Not encoded by the server: JSON
          token = Base64.strict_encode64(token) if token.start_with?('{')
          token = token.delete("\r\n")
          raise Error, "#{NAME}: unexpected response to authentication, check url" unless token.match?(%r{\A[A-Za-z0-9+/]+={0,2}\z})
          Hider.instance.add_secret_values(token)
          @renew_at = monotonic_time + (token_lifetime(token) * RENEW_RATIO)
          @token = token
        end

        # @param token [String] Access token in base64
        # @return [Numeric] Lifetime in seconds: from the token (`iat`, `exp`), else the default one
        def token_lifetime(token)
          payload = JSON.parse(Base64.decode64(JSON.parse(Base64.decode64(token)).fetch('payload')))
          lifetime = Integer(payload['exp']) - Integer(payload['iat'])
          lifetime.positive? ? lifetime : TOKEN_LIFETIME
        rescue JSON::ParserError, KeyError, TypeError, ArgumentError, NoMethodError
          TOKEN_LIFETIME
        end

        # `/` is encoded too
        def encode(text) = URI.encode_uri_component(text)

        def monotonic_time
          ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
        end
      end
    end
  end
end
