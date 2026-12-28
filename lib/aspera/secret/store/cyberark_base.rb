# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative '../../rest'
require_relative '../hider'
require_relative '../reference'
require_relative 'base'
require 'json'
require 'net/http'
require 'openssl'
require 'uri'

module Aspera
  module Secret
    module Store
      # Common part of the CyberArk stores: read only, HTTP requests to the host of `url` only.
      #
      # `Rest::Client` is not used: it writes the body of responses in the logs, and here it is the secret itself,
      # under a name that does not denote a secret (`Content`), or without name.
      class CyberarkBase < Base
        # Errors of the connection to the server
        NETWORK_ERRORS = [SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse].freeze
        # Certificates in a PEM file
        REGEX_CERTIFICATE = /-----BEGIN CERTIFICATE-----.+?-----END CERTIFICATE-----/m
        # Invalid segments of a name with `/`
        INVALID_SEGMENTS = ['', '.', '..'].freeze
        private_constant :NETWORK_ERRORS, :REGEX_CERTIFICATE, :INVALID_SEGMENTS

        # Settings of an HTTP session with a server that gives secrets
        class Session < Rest::SessionSettings
          # @param url         [String]      URL of the server
          # @param ca_file     [String, nil] File with the CA certificates of the server, `nil`: common settings
          # @param certificate [Hash, nil]   Client certificate: `chain` (`Array<OpenSSL::X509::Certificate>`), `key` (`OpenSSL::PKey::PKey`)
          def initialize(url:, ca_file: nil, certificate: nil)
            # Before `super`: it freezes the object
            @certificate = certificate
            # The certificate of the server is always validated
            super(url: url, tls: {insecure: false, trusted_certs: ca_file.nil? ? nil : [ca_file]})
          end

          # @param http [Net::HTTP] Session, not started
          def apply(http)
            super
            # The debug output has the body of requests and responses
            http.set_debug_output(nil)
            return if @certificate.nil?
            http.cert, *http.extra_chain_cert = @certificate[:chain]
            http.key = @certificate[:key]
          end
        end
        private_constant :Session

        class << self
          # @return [String, nil] Reason of a failed connection
          def error_reason(error)
            "#{self::NAME}: cannot connect: #{error.message}" if NETWORK_ERRORS.any? { |type| error.is_a?(type) }
          end
        end

        # @param url     [String]      URL of the server: `https`, or `http` on this computer
        # @param ca_file [String, nil] File with the CA certificates of the server
        def initialize(url:, ca_file: nil)
          super()
          @url = server_url(url)
          @ca_file = existing_file('ca_file', ca_file)
        end

        def read_only? = true

        def set(_options)
          read_only
        end

        def delete(**_)
          read_only
        end

        def write_reference(_ref, _fields)
          read_only
        end

        private

        def read_only
          raise Error, "#{self.class::NAME}: read only store: create and delete secrets in CyberArk"
        end

        # @return [String] URL without `/` at the end
        # @raise [Error] Not a URL of a server, or secrets would be sent in clear on the network
        def server_url(url)
          uri = URI.parse(url) if url.is_a?(String)
          raise Error, 'url: expecting https://<host>[:<port>][/<path>]' unless uri.is_a?(URI::HTTP) && !uri.hostname.to_s.empty? && [uri.userinfo, uri.query, uri.fragment].all?(&:nil?)
          raise Error, 'url: https is required, http is accepted only for localhost' unless uri.is_a?(URI::HTTPS) || loopback?(uri.hostname)
          url[0..url.rindex(%r{[^/]})]
        rescue URI::InvalidURIError
          raise Error, 'url: not a valid URL', cause: nil
        end

        # @param name  [String]      Name of parameter, for errors
        # @param value [Object]      Value of parameter
        # @return [String] Value
        def text_parameter(name, value)
          raise Error, "#{name}: expecting a text" unless value.is_a?(String) && !value.empty? && !value.match?(/[[:cntrl:]]/)
          value
        end

        # @param name [String]      Name of parameter, for errors
        # @param path [String, nil] Path of file
        # @return [String, nil] Path
        def existing_file(name, path)
          return if path.nil?
          raise Error, "#{name}: no such file: #{path}" unless File.file?(text_parameter(name, path))
          path
        end

        # @return [Hash, nil] Client certificate of a session (see `Session`), `nil`: none
        def client_certificate
          nil
        end

        # Send a request, in a new session: the store can be used by several threads.
        # Method, path and code only are logged. A redirect is not followed.
        # @param operation [String]              HTTP method
        # @param path      [String]              Path after `url`, its segments are encoded
        # @param query     [Hash<String,String>] Query, encoded here
        # @param headers   [Hash<String,String>] Headers
        # @param body      [String, nil]         Raw body
        # @return [Net::HTTPResponse] Response, of any code
        # @raise [Error] No response
        def request(operation, path, query: {}, headers: {}, body: nil)
          # As for any request of the library: the application checks where secrets go
          Rest::Parameters.instance.egress_cb&.call(url: @url, path: path, headers: headers, query: query, body: body)
          uri = URI.parse("#{@url}/#{path}")
          # A space is `%20`, not `+`
          uri.query = query.map { |name, value| "#{name}=#{URI.encode_uri_component(value)}" }.join('&') unless query.empty?
          http_request = Net::HTTP.const_get(operation.capitalize).new(uri, {'User-Agent' => Rest::Parameters.instance.user_agent}.merge(headers))
          http_request.body = body unless body.nil?
          session = Session.new(url: @url, ca_file: @ca_file, certificate: client_certificate)
          http = Rest.start_http_session(@url, session: session)
          begin
            response = http.request(http_request)
          ensure
            http.finish if http.started?
          end
          Log.log.debug { "#{self.class::NAME}: #{operation} #{uri} -> #{response.code}" }
          response
        rescue *NETWORK_ERRORS => e
          raise Error, self.class.error_reason(e)
        end

        # @param response [Net::HTTPResponse] Response with a JSON object or list
        # @return [Hash, Array] Parsed body
        # @raise [Error] Not JSON: without the text, which may be a secret
        def json_body(response)
          JSON.parse(utf8_body(response))
        rescue JSON::ParserError
          raise Error, "#{self.class::NAME}: the response is not JSON, check url", cause: nil
        end

        # @return [String] Body of response, in UTF-8
        # @raise [Error] Binary value
        def utf8_body(response)
          text = response.body.to_s.dup.force_encoding(Encoding::UTF_8)
          raise Error, "#{self.class::NAME}: the value is not a text in UTF-8" unless text.valid_encoding?
          text
        end

        # @param data [Hash] Properties of a secret
        # @return [Hash] Those that a reference can read, keys are Symbol
        def readable_fields(data)
          data.slice(*field_names(data)).transform_keys(&:to_sym)
        end
      end
    end
  end
end
