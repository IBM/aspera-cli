# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'cyberark_base'

module Aspera
  module Secret
    module Store
      # Read secrets with the CyberArk Central Credential Provider (CCP), web service `GetPassword`
      # https://docs.cyberark.com/credential-providers/latest/en/content/ccp/calling-the-web-service-using-rest.htm
      #
      # A label, or the path of a reference, is `<safe>/<object>`, or `<object>` in the default safe.
      # Fields are the properties of the account by name, and `password` (`Content`), `username` (`UserName`), `url` (`Address`).
      class CyberarkCcp < CyberarkBase
        NAME = 'CyberArk CCP'
        PARAMETERS = %i[url app_id safe folder web_service cert key key_passphrase ca_file].freeze
        WEB_SERVICE = 'AIMWebService'
        # Field → property of account
        FIELDS = {'password' => 'Content', 'username' => 'UserName', 'url' => 'Address'}.freeze # HashiCorpIgnore
        # Not accepted in values: `+`, `&`, `%` (not supported in the URL by CCP), `;` (separator of a query), `*` (pattern), control characters
        REGEX_REFUSED = /[+&%;*[:cntrl:]]/
        REGEX_ERROR_CODE = /\A[A-Z]{3,8}\d{2,5}[A-Z]\z/
        NOT_UNIQUE = 'several accounts match, or the name is ambiguous'
        # Codes of errors → class and reason
        ERRORS = {
          'APPAP004E' => [NotFound, 'account not found, or not allowed for the application'],
          'APPAP007E' => [Error, 'the provider cannot connect to the vault'],
          'APPAP008E' => [AuthenticationError, 'application or user not defined in the vault, or not allowed'],
          'APPAP081E' => [Error, 'invalid request'],
          'APPAP227E' => [NotFound, NOT_UNIQUE],
          'APPAP228E' => [NotFound, NOT_UNIQUE],
          'APPAP229E' => [NotFound, NOT_UNIQUE],
          'APPAP282E' => [Error, 'a change of the password is in progress'],
          'APPAP306E' => [AuthenticationError, 'authentication of the application refused (client certificate, address or user)'],
          'AIMWS030E' => [Error, 'invalid query'],
          'AIMWS031E' => [Error, 'app_id is missing'],
          'CASVL010E' => [Error, 'invalid character in a parameter']
        }.freeze
        # Codes of HTTP → class and reason, when there is no known code of error
        HTTP_ERRORS = {
          '401' => [AuthenticationError, 'authentication refused'],
          '403' => [AuthenticationError, 'access refused, check the client certificate (cert, key) and app_id'],
          '404' => [NotFound, 'not found, check url and web_service']
        }.freeze
        private_constant :WEB_SERVICE, :FIELDS, :REGEX_REFUSED, :REGEX_ERROR_CODE, :NOT_UNIQUE, :ERRORS, :HTTP_ERRORS

        class << self
          def arguments(params)
            missing = %i[url app_id] - params.keys
            raise Error, "missing keys: #{missing.join(', ')}" unless missing.empty?
            params
          end
        end

        # @param url            [String]      URL of the server of CCP, e.g. `https://ccp.example.com`
        # @param app_id         [String]      Application ID
        # @param safe           [String, nil] Default safe
        # @param folder         [String, nil] Folder in the safe (self-hosted only), `nil`: default of the server (`Root`)
        # @param web_service    [String]      Name of the web service in IIS
        # @param cert           [String, nil] Path of the client certificate (PEM), followed by its intermediate certificates if any
        # @param key            [String, nil] Path of the private key (PEM), `nil`: in the file of `cert`
        # @param key_passphrase [String, nil] Passphrase of the private key: the value, or `@file:<path>`
        # @param ca_file        [String, nil] File with the CA certificates of the server
        def initialize(url:, app_id:, safe: nil, folder: nil, web_service: WEB_SERVICE, cert: nil, key: nil, key_passphrase: nil, ca_file: nil)
          super(url: url, ca_file: ca_file)
          @app_id = account_value('app_id', text_parameter('app_id', app_id))
          @safe = account_value('safe', text_parameter('safe', safe)) unless safe.nil?
          @folder = account_value('folder', text_parameter('folder', folder)) unless folder.nil?
          raise ParameterError, 'web_service: expecting a name (letters, digits, `_`, `.`, `-`)' unless web_service.is_a?(String) && web_service.match?(/\A\w[\w.-]*\z/)
          @web_service = web_service
          raise ParameterError, 'key, key_passphrase: cert is required' if cert.nil? && !(key.nil? && key_passphrase.nil?)
          @cert = existing_file('cert', cert)
          @key = existing_file('key', key) || @cert
          @key_passphrase = Bootstrap.new('key_passphrase', key_passphrase) unless key_passphrase.nil?
        end

        def info
          {
            source:      'ccp',
            url:         @url,
            web_service: @web_service,
            app_id:      @app_id,
            safe:        @safe,
            folder:      @folder,
            auth:        @cert.nil? ? 'none' : 'client certificate'
          }.compact
        end

        def ids
          not_listed
        end

        def all
          not_listed
        end

        def list_folder(_path, _options = {})
          not_listed
        end

        def get(label:, exception: true)
          account = read(label)
          fields = FIELDS.to_h { |field, property| [field, account[property]] }.compact
          readable_fields(account.except(*FIELDS.values).merge(fields)).merge(label: label)
        rescue NotFound
          raise if exception
          nil
        end

        def check_reference(ref)
          super
          safe_and_object(ref.path)
          nil
        end

        def read_reference(ref)
          field = ref.field || DEFAULT_FIELD
          {value: field_value(read(ref.path), ref.with(field: FIELDS.fetch(field, field))), version: nil, updated_time: nil}
        end

        def read_fields(ref)
          names = field_names(read(ref.path))
          {fields: names.map { |name| FIELDS.key(name) || name }, version: nil, updated_time: nil}
        end

        private

        def not_listed
          raise Error, "#{NAME}: accounts cannot be listed: give the name of the account"
        end

        # @param name  [String] Name of parameter, for errors
        # @param value [String] Text sent to CCP
        # @return [String] The text
        # @raise [Error] CCP does not support it, or could read it as something else than a name
        def account_value(name, value)
          raise Error, "#{name}: characters + & % ; * and control characters are not supported" if value.match?(REGEX_REFUSED)
          value
        end

        # @param path [String] `<safe>/<object>` or `<object>`
        # @return [Array<String>] Safe and object
        def safe_and_object(path)
          safe, object, extra = path.split('/', -1)
          safe, object = @safe, safe if object.nil?
          raise Error, "path shall be <safe>/<object>: #{path}" unless extra.nil? && !object.to_s.empty? && !(safe && safe.empty?)
          # Without safe, CCP searches the object as a pattern in all safes
          raise Error, "path shall be <safe>/<object> (no default safe): #{path}" if safe.nil?
          [account_value('safe', safe), account_value('object', object)]
        end

        # @param path [String] `<safe>/<object>` or `<object>`
        # @return [Hash<String,Object>] Properties of account
        # @raise [NotFound] No account, or several
        def read(path)
          safe, object = safe_and_object(path)
          query = {'AppID' => @app_id, 'Safe' => safe, 'Folder' => @folder, 'Object' => object, 'QueryFormat' => 'Exact'}.compact
          response = request('GET', "#{@web_service}/api/Accounts", query: query, headers: {'Accept' => 'application/json'})
          raise_error(response) unless response.is_a?(Net::HTTPOK)
          account = json_body(response)
          raise Error, "#{NAME}: unexpected response, check url" unless account.is_a?(Hash)
          raise_error(response) if account.key?('ErrorCode')
          Hider.instance.add_secret_values(account['Content'])
          # Names are not case sensitive in the vault
          same = {'Safe' => safe, 'Name' => object}.all? { |property, expected| account[property].nil? || account[property].to_s.casecmp?(expected) }
          raise NotFound, "#{NAME}: the account received is not the one of the path" unless same
          account
        end

        # Reason from the code of error of CCP, else the one of HTTP: the message of the server is not shown
        # @param response [Net::HTTPResponse] Response that is not a success
        # @raise [Error]
        def raise_error(response)
          data = JSON.parse(response.body.to_s) rescue nil
          code = data['ErrorCode'].to_s if data.is_a?(Hash)
          code = nil unless code&.match?(REGEX_ERROR_CODE)
          type, reason = ERRORS[code] || HTTP_ERRORS[response.code] || [Error, 'request refused']
          raise type, "#{NAME}: #{[response.code, code].compact.join(' ')}: #{reason}"
        end

        # Read at each session: the files may be renewed
        # @return [Hash, nil] Client certificate, `nil` if not configured
        def client_certificate
          return if @cert.nil?
          chain = File.read(@cert).scan(REGEX_CERTIFICATE).map { |pem| OpenSSL::X509::Certificate.new(pem) }
          raise Error, "cert: no certificate (PEM) in file: #{@cert}" if chain.empty?
          key = private_key
          raise Error, 'key: not the private key of cert' unless chain.first.check_private_key(key)
          {chain: chain, key: key}
        rescue OpenSSL::X509::CertificateError
          raise Error, "cert: invalid certificate in file: #{@cert}", cause: nil
        rescue SystemCallError => e
          raise Error, "client certificate: #{e.message}"
        end

        # @return [OpenSSL::PKey::PKey] Private key of client certificate
        def private_key
          # With `nil`, OpenSSL would ask the passphrase on the terminal
          OpenSSL::PKey.read(File.read(@key), @key_passphrase&.value || '')
        rescue OpenSSL::PKey::PKeyError, ArgumentError
          raise Error, "key: cannot read a private key (PEM) in #{@key}, check its passphrase", cause: nil
        end
      end
    end
  end
end
