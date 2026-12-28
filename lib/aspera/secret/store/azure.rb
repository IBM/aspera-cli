# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../environment'
require_relative '../../log'
require_relative '../../mime'
require_relative '../hider'
require_relative '../reference'
require_relative 'base'
require_relative 'quiet_client'
require 'json'
require 'openssl'
require 'time'
require 'uri'

module Aspera
  module Secret
    module Store
      # Read secrets of Azure Key Vault, with its REST API: read only
      # https://learn.microsoft.com/en-us/rest/api/keyvault/secrets/operation-groups
      #
      # Reference: `secret://<store>/<name>[?version=<version>][#<field>]`: the value of the secret,
      # or a field of the value when it is a JSON object (`password` by default). The label is the name.
      class Azure < Base
        PARAMETERS = %i[url auth tenant_id client_id client_secret authority scope].freeze
        REFERENCE_OPTIONS = %w[version].freeze
        # Default value of `auth`: the only one that does not depend on the computer (a VM of Azure, a user signed in)
        DEFAULT_AUTH = 'client_credentials'
        # Value of `auth` => parameters of the type that it uses
        AUTH_PARAMETERS = {
          DEFAULT_AUTH       => {required: %i[tenant_id client_id client_secret], optional: %i[authority]},
          'managed_identity' => {required: [], optional: %i[client_id]},
          'cli'              => {required: [], optional: %i[tenant_id]}
        }.freeze
        # Domain of the vaults of each Azure cloud => login server (Microsoft Entra ID)
        # https://learn.microsoft.com/en-us/entra/identity-platform/authentication-national-cloud
        CLOUDS = {
          'vault.azure.net'         => 'https://login.microsoftonline.com',
          'vault.azure.cn'          => 'https://login.partner.microsoftonline.cn',
          'vault.usgovcloudapi.net' => 'https://login.microsoftonline.us'
        }.freeze
        # Versions of API of Key Vault, and of the metadata service
        API_VERSION = '2025-07-01'
        METADATA_API_VERSION = '2018-02-01'
        # Metadata service of a VM of Azure: HTTP on a link-local address, without proxy
        METADATA_URL = 'http://169.254.169.254'
        METADATA_CONNECT_TIMEOUT = 2
        CLI_EXECUTABLE = 'az'
        SCOPE_SUFFIX = '/.default'
        # A new token is requested when it expires in less than this time, in seconds
        TOKEN_MARGIN = 60
        # Hosts accepted with `http`
        LOCAL_HOSTS = %w[localhost 127.0.0.1 ::1].freeze
        NAME_FORMAT = /\A[0-9A-Za-z-]{1,127}\z/
        VERSION_FORMAT = /\A[0-9A-Za-z]+\z/
        # Identifier or domain name
        TENANT_FORMAT = /\A[0-9A-Za-z][0-9A-Za-z.-]*\z/
        SCOPE_FORMAT = %r{\Ahttps://[0-9A-Za-z.-]+/\.default\z}
        HTTP_UNAUTHORIZED = '401'
        HTTP_NOT_FOUND = '404'
        NETWORK_ERRORS = [SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError].freeze
        private_constant :DEFAULT_AUTH, :AUTH_PARAMETERS, :CLOUDS, :API_VERSION, :METADATA_API_VERSION, :METADATA_URL, :METADATA_CONNECT_TIMEOUT, :CLI_EXECUTABLE,
          :SCOPE_SUFFIX, :TOKEN_MARGIN, :LOCAL_HOSTS, :NAME_FORMAT, :VERSION_FORMAT, :TENANT_FORMAT, :SCOPE_FORMAT, :HTTP_UNAUTHORIZED, :HTTP_NOT_FOUND, :NETWORK_ERRORS

        class << self
          # Login server of the Azure cloud of a vault
          # @param url [String] URL of vault
          # @return [String, nil] URL of login server, `nil` if the domain is not the one of an Azure cloud
          def default_authority(url) = CLOUDS[cloud_domain(url)]

          # @param url [String] URL of vault
          # @return [String, nil] Domain of the vaults of the Azure cloud, `nil` if it is not one
          def cloud_domain(url)
            host = URI.parse(url.to_s).host.to_s.downcase
            CLOUDS.keys.find { |domain| host.end_with?(".#{domain}") }
          rescue URI::InvalidURIError
            nil
          end

          # @return [String, nil] Reason of an error of Key Vault, of the login server or of the metadata service, or of the network
          def error_reason(error)
            case error
            when Rest::CallError then response_reason(error.response.code, error.data)
            when *NETWORK_ERRORS then "cannot connect: #{error.message}"
            end
          end

          # Name of an error of Key Vault: the most specific one, e.g. `SecretDisabled` instead of `Forbidden`
          # @param data [Object] Body of response
          # @return [String, nil] `nil` if it is not an error of Key Vault
          def error_name(data)
            error = data['error'] if data.is_a?(Hash)
            return unless error.is_a?(Hash)
            inner = error['innererror']
            (inner['code'] if inner.is_a?(Hash)) || error['code']
          end

          # First sentence of the message of a service: the rest is advice, identifiers and dates
          # @param text [String, nil] Message
          def short_message(text)
            line = Environment.to_utf8(text.to_s).strip.lines.first.to_s.strip
            Secret::Hider.instance.hide_secrets_in_string(line[/\A.*?\.(?=\s)/] || line)
          end

          private

          # @param code [String] HTTP code
          # @param data [Object] Body of response
          # @return [String] Reason: `error` is an object for Key Vault, a text for OAuth
          def response_reason(code, data)
            error = data['error'] if data.is_a?(Hash)
            case error
            when Hash then "Key Vault: #{code} #{error_name(data)}: #{short_message(error['message'])}"
            when String then "access token refused: #{code} #{error}: #{short_message(data['error_description'])}"
            else "HTTP #{code}"
            end
          end
        end

        # @param url           [String]      URL of vault: `https://<vault name>.vault.azure.net`
        # @param auth          [String]      `client_credentials` (application), `managed_identity` (VM of Azure) or `cli` (user signed in with `az login`)
        # @param tenant_id     [String, nil] Tenant (directory): identifier or domain name
        # @param client_id     [String, nil] Identifier of the application, or of the user-assigned managed identity
        # @param client_secret [String, nil] Secret of the application: the value, or `@file:<path>`, read each time a token is requested
        # @param authority     [String, nil] URL of login server, `nil`: the one of the Azure cloud of `url`
        # @param scope         [String, nil] Scope of the token, `nil`: the one of the Azure cloud of `url`
        def initialize(url:, auth: DEFAULT_AUTH, tenant_id: nil, client_id: nil, client_secret: nil, authority: nil, scope: nil)
          super()
          @url = server_url('url', url)
          @auth = auth
          check_auth_parameters(tenant_id: tenant_id, client_id: client_id, client_secret: client_secret, authority: authority)
          @scope = scope || default_scope
          Aspera.assert(SCOPE_FORMAT.match?(@scope.to_s), type: ParameterError) { "azure scope: expecting https://<domain>#{SCOPE_SUFFIX}" }
          Aspera.assert(tenant_id.nil? || TENANT_FORMAT.match?(tenant_id), type: ParameterError) { 'azure tenant_id: expecting an identifier or a domain name' }
          @tenant_id = tenant_id
          @client_id = client_id
          @client_secret = Bootstrap.new('client_secret', client_secret) unless client_secret.nil?
          @authority = authority_url(authority) if @auth.eql?(DEFAULT_AUTH)
          @api = QuietClient.new(base_url: @url)
          @token = nil
          # Monotonic time when a new token is needed
          @token_expiry = nil
          # The client is used by one thread at a time
          @lock = Mutex.new
        end

        def info
          {
            url:       @url,
            auth:      @auth,
            tenant_id: @tenant_id,
            client_id: @client_id,
            authority: @authority,
            scope:     @scope
          }.compact
        end

        # Names of the secrets that can be read: not the disabled ones
        def ids
          secret_items.filter_map do |item|
            {label: item['id'].split('/').last} unless item.dig('attributes', 'enabled').eql?(false)
          end
        end

        def all
          ids.map { |item| get(label: item[:label]) }
        end

        # @return [Hash, nil] `label`, and the fields of a value that is a JSON object, else `password`
        def get(label:, exception: true)
          check_name(label)
          value = read(label)[:value]
          {label: label}.merge(json_object(value)&.transform_keys(&:to_sym) || {password: value}) # HashiCorpIgnore
        rescue NotFound
          raise if exception
          nil
        end

        def read_only? = true

        def set(_options)
          raise_read_only
        end

        def delete(label:)
          raise_read_only
        end

        def check_reference(ref)
          super
          check_name(ref.path)
          version = ref.options['version']
          raise Error, "invalid version: #{version}" unless version.nil? || VERSION_FORMAT.match?(version)
          nil
        end

        # Field of a value that is a JSON object (`password` by default), else the value
        def read_reference(ref)
          secret = read(ref.path, ref.options['version'])
          fields = json_object(secret[:value])
          return secret.merge(value: field_value(fields, ref, default: DEFAULT_FIELD)) unless fields.nil?
          raise NotFound, "no field: #{ref.field}: the value is not a JSON object" unless ref.field.nil? || ref.field.eql?(DEFAULT_FIELD)
          secret
        end

        # Fields of a value that is a JSON object, else `password`
        def read_fields(ref)
          secret = read(ref.path, ref.options['version'])
          fields = json_object(secret[:value])
          {fields: fields.nil? ? [DEFAULT_FIELD] : field_names(fields)}.merge(secret.except(:value))
        end

        # A listing has no option
        def list_folder(path, options = {})
          raise Error, "unsupported options: #{options.keys.join(', ')}" unless options.empty?
          super
        end

        # No secret in logs and errors
        def inspect = "#<#{self.class} #{@url} #{@auth}>"

        private

        def raise_read_only
          raise Error, 'type azure is read only: change secrets with the tools of Azure, e.g. az keyvault secret set'
        end

        # @param params [Hash] Parameters that depend on `auth`, `nil` if not set
        def check_auth_parameters(params)
          Aspera.assert_values(@auth, AUTH_PARAMETERS.keys, type: ParameterError) { 'azure auth' }
          given = params.compact
          given.each { |name, value| Aspera.assert(value.is_a?(String) && !value.empty?, type: ParameterError) { "azure #{name}: expecting a text" } }
          required, optional = AUTH_PARAMETERS[@auth].values_at(:required, :optional)
          missing = required - given.keys
          Aspera.assert(missing.empty?, type: ParameterError) { "azure auth #{@auth}: missing parameters: #{missing.join(', ')}" }
          unused = given.keys - required - optional
          Aspera.assert(unused.empty?, type: ParameterError) { "azure auth #{@auth}: unsupported parameters: #{unused.join(', ')}" }
        end

        # @param name [String] Name of parameter
        # @param url  [String] URL of a server that receives credentials
        # @return [String] URL without final `/`
        def server_url(name, url)
          uri = URI.parse(url.to_s)
          secure = uri.scheme.eql?('https') || (uri.scheme.eql?('http') && LOCAL_HOSTS.include?(uri.hostname))
          Aspera.assert(secure && !uri.host.to_s.empty? && uri.userinfo.nil? && ['', '/'].include?(uri.path) && uri.query.nil? && uri.fragment.nil?, type: ParameterError) do
            "azure #{name}: expecting https://<host>"
          end
          url.chomp('/')
        rescue URI::InvalidURIError
          raise ParameterError, "azure #{name}: expecting https://<host>"
        end

        # @return [String] URL of login server
        def authority_url(authority)
          authority ||= self.class.default_authority(@url)
          Aspera.assert(!authority.nil?, type: ParameterError) { "azure authority: required, as url is not in a known Azure cloud (#{CLOUDS.keys.join(', ')})" }
          server_url('authority', authority)
        end

        # The token is only for the vaults of the cloud of `url`: no default for another domain, so that a token of Azure is not sent to an unknown server
        # @return [String] Scope of the Azure cloud of the vault
        def default_scope
          domain = self.class.cloud_domain(@url)
          Aspera.assert(!domain.nil?, type: ParameterError) { "azure scope: required, as url is not in a known Azure cloud (#{CLOUDS.keys.join(', ')})" }
          "https://#{domain}#{SCOPE_SUFFIX}"
        end

        def check_name(name)
          raise Error, "invalid name: #{name}: expecting letters, digits and -" unless NAME_FORMAT.match?(name)
        end

        # @param name    [String]      Name of secret
        # @param version [String, nil] Identifier of version, `nil` for current
        # @return [Hash] `value`, `version` (`String`), `updated_time` (`Time`)
        # @raise [NotFound] No such secret or version
        def read(name, version = nil)
          data = vault_get(['secrets', name, version].compact.join('/'), {'api-version' => API_VERSION})
          raise Error, 'Key Vault: unexpected response' unless data.is_a?(Hash) && data['value'].is_a?(String)
          attributes = data['attributes'] || {}
          warn_validity(name, attributes)
          {
            value:        data['value'],
            version:      data['id']&.split('/')&.last,
            updated_time: attributes['updated'].nil? ? nil : Time.at(attributes['updated']).utc
          }
        end

        # Key Vault gives the value of a secret out of its dates of validity: they are for information only
        # The name is not after the word `secret` in the message: it would be hidden in logs
        def warn_validity(name, attributes)
          now = Time.now.to_i
          expiry, start = attributes.values_at('exp', 'nbf')
          Log.log.warn { "Key Vault: #{name}: expired since #{Time.at(expiry).utc.iso8601}" } unless expiry.nil? || expiry > now
          Log.log.warn { "Key Vault: #{name}: not valid before #{Time.at(start).utc.iso8601}" } unless start.nil? || start <= now
        end

        # @return [Array<Hash>] Secrets of the vault, without values: `id`, `attributes`...
        def secret_items
          items = []
          path = 'secrets'
          query = {'api-version' => API_VERSION}
          until path.nil?
            page = vault_get(path, query)
            raise Error, 'Key Vault: unexpected response' unless page.is_a?(Hash) && page['value'].is_a?(Array)
            items.concat(page['value'])
            path, query = next_page(page['nextLink'])
          end
          items
        end

        # The token is sent only to the server of `url`
        # @param link [String, nil] URL of next page
        # @return [Array(String, String), nil] Path and query, `nil` after the last page
        def next_page(link)
          return if link.nil? || link.empty?
          uri = URI.parse(link)
          raise Error, 'Key Vault: the next page is on another server' unless origin(uri).eql?(origin(URI.parse(@url)))
          [uri.path.delete_prefix('/'), uri.query]
        rescue URI::InvalidURIError
          raise Error, 'Key Vault: invalid link of next page'
        end

        def origin(uri) = [uri.scheme, uri.host&.downcase, uri.port]

        # Call Key Vault, once again with a new token if it is refused
        # @return [Object] Body of response
        def vault_get(path, query)
          @lock.synchronize do
            renewed = false
            begin
              authorization = "Bearer #{access_token}"
              service_call { @api.read(path, query, headers: {'Authorization' => authorization}) }
            rescue AuthenticationError
              # Not for an error of `access_token`: there is no token
              raise if renewed || @token.nil?
              renewed = true
              @token = nil
              retry
            end
          end
        end

        # @yieldreturn [Object] Result of HTTP request
        # @raise [Error] With the reason
        def service_call
          yield
        rescue Rest::CallError => e
          klass =
            # The error is a text for a token refused by the login server or the metadata service (OAuth)
            if e.response.code.eql?(HTTP_UNAUTHORIZED) || (e.data.is_a?(Hash) && e.data['error'].is_a?(String)) then AuthenticationError
            elsif e.response.code.eql?(HTTP_NOT_FOUND) && !self.class.error_name(e.data).nil? then NotFound
            else Error
            end
          raise klass, self.class.error_reason(e)
        rescue *NETWORK_ERRORS => e
          raise Error, self.class.error_reason(e)
        end

        # @return [String] Token, kept until shortly before its expiry
        def access_token
          return @token unless @token.nil? || monotonic_time >= @token_expiry
          @token = nil
          token, lifetime =
            case @auth
            when DEFAULT_AUTH then client_credentials_token
            when 'managed_identity' then managed_identity_token
            when 'cli' then cli_token
            else Aspera.error_unexpected_value(@auth) { 'azure auth' }
            end
          raise AuthenticationError, "no access token in the response (#{@auth})" unless token.is_a?(String) && !token.empty?
          Secret::Hider.instance.add_secret_values(token)
          Log.log.debug { "azure: token (#{@auth}), lifetime: #{lifetime} s" }
          @token_expiry = monotonic_time + lifetime - TOKEN_MARGIN
          @token = token
        end

        # Application: https://learn.microsoft.com/en-us/entra/identity-platform/v2-oauth2-client-creds-grant-flow
        # @return [Array(String, Integer)] Token, and its lifetime in seconds
        def client_credentials_token
          oauth_token do
            QuietClient.new(base_url: @authority).call(
              operation:    'POST',
              subpath:      "#{@tenant_id}/oauth2/v2.0/token",
              content_type: Mime::WWW,
              headers:      {'Accept' => Mime::JSON},
              body:         {
                'grant_type'    => 'client_credentials',
                'client_id'     => @client_id,
                'client_secret' => @client_secret.value,
                'scope'         => @scope
              }
            )
          end
        end

        # VM of Azure: https://learn.microsoft.com/en-us/entra/identity/managed-identities-azure-resources/how-to-use-vm-token
        # @return [Array(String, Integer)] Token, and its lifetime in seconds
        def managed_identity_token
          oauth_token do
            QuietClient.new(base_url: METADATA_URL, settings: {proxy: {url: nil}, open_timeout: METADATA_CONNECT_TIMEOUT}).read(
              'metadata/identity/oauth2/token',
              {'api-version' => METADATA_API_VERSION, 'resource' => @scope.delete_suffix(SCOPE_SUFFIX), 'client_id' => @client_id}.compact,
              headers: {'Metadata' => 'true'}
            )
          rescue *NETWORK_ERRORS => e
            raise Error, "managed identity: no metadata service, only on a VM of Azure: #{e.message}"
          end
        end

        # @yieldreturn [Hash] Response with a token
        # @return [Array(String, Integer)] Token, and its lifetime in seconds
        # @raise [AuthenticationError] Token refused
        def oauth_token(&)
          data = service_call(&)
          data.is_a?(Hash) ? [data['access_token'], data['expires_in'].to_i] : [nil, 0]
        end

        # User signed in with `az login`: https://learn.microsoft.com/en-us/cli/azure/account#az-account-get-access-token
        # On Windows, Ruby finds `az.cmd` in the `PATH`, and the parameters have no special character of `cmd.exe` (see `SCOPE_FORMAT`, `TENANT_FORMAT`).
        # @return [Array(String, Integer)] Token, and its lifetime in seconds
        def cli_token
          command = [CLI_EXECUTABLE, 'account', 'get-access-token', '--scope', @scope, '--output', 'json']
          command.push('--tenant', @tenant_id) unless @tenant_id.nil?
          stdout, stderr, status = Environment.secure_execute(*command, mode: :capture, exception: false)
          raise AuthenticationError, cli_reason(stderr) unless status.success?
          data = JSON.parse(stdout)
          # `expires_on`: POSIX time, not in versions before 2.54.0. `expiresOn`: local time
          expiry = data['expires_on']&.to_i || Time.parse(data['expiresOn'].to_s).to_i
          [data['accessToken'], expiry - Time.now.to_i]
        rescue Errno::ENOENT
          raise Error, "command #{CLI_EXECUTABLE} not found: install Azure CLI, or use another value of auth"
        rescue JSON::ParserError, ArgumentError
          # No message: it may contain a part of the output
          raise Error, "command #{CLI_EXECUTABLE}: unexpected output"
        end

        # @param stderr [String] Error output of `az`
        # @return [String] Reason, without the warnings
        def cli_reason(stderr)
          text = Environment.to_utf8(stderr)
          reason = self.class.short_message(text[/^ERROR: (.*)/, 1] || text)
          reason = "#{reason} Sign in with az login." if text.include?('az login') && !reason.include?('az login')
          "command #{CLI_EXECUTABLE}: #{reason}"
        end

        def monotonic_time
          ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
        end
      end
    end
  end
end
