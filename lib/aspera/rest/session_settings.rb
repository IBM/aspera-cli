# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'parameters'
require_relative '../assert'
require_relative '../log'
require_relative '../secret/hider'
require 'net/http'
require 'openssl'
require 'uri'

module Aspera
  module Rest
    # Settings of the HTTP/S sessions of one client (`Rest::Client.new(session:)`), e.g. for one remote node of an application that uses several ones.
    # They have the names of the keys of options `tls` and `http` of `ascli`.
    # Only the settings given are changed: for the others, the session has those of `Rest::Parameters#session_cb`, common to all clients, else of `Net::HTTP`.
    # An object is not modified after its creation: it can be shared by several clients and threads.
    class SessionSettings
      # Durations, in seconds
      TIMEOUTS = %i[open_timeout read_timeout write_timeout ssl_timeout keep_alive_timeout].freeze
      # Location that designates the certificates of the system
      SYSTEM_CERTIFICATES = 'DEF'
      # Keys of `tls`
      TLS_KEYS = %i[insecure trusted_certs].freeze
      # Keys of `proxy`
      PROXY_KEYS = %i[url username password].freeze
      private_constant :TIMEOUTS, :SYSTEM_CERTIFICATES, :TLS_KEYS, :PROXY_KEYS

      class << self
        # @param value [Hash, SessionSettings, nil] Settings (see {#initialize}), or object already created: returned as is
        # @param url   [String] URL of the server that the settings are for
        # @return [SessionSettings, nil] `nil` if there is no setting
        def create(value, url:)
          case value
          when nil, SessionSettings then value
          when Hash then new(url: url, **value)
          else Aspera.error_unexpected_value(value.class, type: ParameterError) { 'session settings' }
          end
        end
      end

      # @return [Integer, nil] See {#initialize}
      attr_reader :retry_max

      # @param url      [String] URL of the server that the settings are for
      # @param tls      [Hash]   `insecure`: `true` to not validate the certificate of the server of `url`, and only this one:
      #   the certificate of another server (redirect, login server, node found with an API) is validated; `false`: validate it, whatever the common settings.
      #   `trusted_certs`: files and folders of the trusted certificates (Array), `DEF` for those of the system (default: only the system)
      # @param proxy    [Hash]   `url` of the proxy (`nil`: no proxy, also if one is set in the environment), and its credentials `username` and `password`
      # @param retry_max [Integer, nil] Times that a request without answer, or refused for a time (e.g. HTTP 503), is sent again: `0` for an application
      #   that has its own retries; `nil`: the common setting (`Rest::Parameters#retry_max`)
      # @param timeouts [Hash]   Seconds: `open_timeout`, `read_timeout`, `write_timeout`, `ssl_timeout`, `keep_alive_timeout`
      # @raise [ParameterError] If a key is unknown, or a value is not valid
      def initialize(url:, tls: {}, proxy: nil, retry_max: nil, **timeouts)
        check_keys(tls, TLS_KEYS, 'session tls')
        check_keys(timeouts, TIMEOUTS, 'session')
        timeouts.each { |key, value| Aspera.assert(value.nil? || (value.is_a?(Numeric) && !value.negative?), type: ParameterError) { "session #{key}: expecting seconds, not #{value.inspect}" } }
        Aspera.assert_values(tls[:insecure], [nil, true, false], type: ParameterError) { 'session tls insecure' }
        Aspera.assert(retry_max.nil? || (retry_max.is_a?(Integer) && !retry_max.negative?), type: ParameterError) { "session retry_max: expecting a number of times, not #{retry_max.inspect}" }
        @server = server_of(URI.parse(url))
        @insecure = tls[:insecure]
        @certificate_store = certificate_store(tls[:trusted_certs]) unless tls[:trusted_certs].nil?
        @proxy = proxy_settings(proxy) unless proxy.nil?
        @retry_max = retry_max
        @timeouts = timeouts.dup.freeze
        freeze
      end

      # @param http [Net::HTTP] Session, not started
      # @return [nil]
      def apply(http)
        apply_tls(http) if http.use_ssl?
        apply_proxy(http) unless @proxy.nil?
        @timeouts.each { |key, value| http.public_send(:"#{key}=", value) }
        nil
      end

      # Without values: they may be secrets
      def inspect = "#<#{self.class} #{@server.join(':')}>"

      private

      # @param value [Object]        Expected: Hash
      # @param keys  [Array<Symbol>] Accepted keys
      # @param name  [String]        Name of the value in the error
      def check_keys(value, keys, name)
        Aspera.assert_type(value, Hash, type: ParameterError) { name }
        value.each_key { |key| Aspera.assert_values(key, keys, type: ParameterError) { "#{name}: key" } }
      end

      # @param uri [URI::HTTP] URL of a server
      # @return [Array] Host and port
      def server_of(uri)
        Aspera.assert_values(uri.scheme, %w[http https], type: ParameterError) { 'URL scheme' }
        [uri.host.to_s.downcase, uri.port].freeze
      end

      # @param locations [Array<String>] Files, folders, or `DEF`
      # @return [OpenSSL::X509::Store] Trusted certificates
      def certificate_store(locations)
        Aspera.assert_type(locations, Array, type: ParameterError) { 'session tls trusted_certs' }
        Aspera.assert(!locations.empty?, type: ParameterError) { 'session tls trusted_certs: empty list' }
        locations.each_with_object(OpenSSL::X509::Store.new) do |location, store|
          if location.eql?(SYSTEM_CERTIFICATES) then store.set_default_paths
          elsif File.file?(location) then store.add_file(location)
          elsif File.directory?(location) then store.add_path(location)
          else raise ParameterError, "session tls trusted_certs: no such file or folder: #{location}"
          end
        end
      end

      # @param proxy [Hash] Keys of `PROXY_KEYS`
      # @return [Hash] `uri` (`nil`: no proxy), `username` and `password`
      def proxy_settings(proxy)
        check_keys(proxy, PROXY_KEYS, 'session proxy')
        Secret::Hider.instance.add_secret_values(proxy[:password])
        return {uri: nil}.freeze if proxy[:url].nil?
        # The URL is not in the errors: it may have credentials
        uri =
          begin
            URI.parse(proxy[:url])
          rescue URI::InvalidURIError
            raise ParameterError, 'session proxy: not a valid URL, expect e.g. http://proxy.example.com:3128'
          end
        Aspera.assert_values(uri.scheme, %w[http https], type: ParameterError) { 'session proxy: scheme' }
        Aspera.assert(!uri.host.to_s.empty?, type: ParameterError) { 'session proxy: no host in the URL' }
        Aspera.assert(uri.userinfo.nil?, type: ParameterError) { 'session proxy: give the credentials in username and password, not in the URL' }
        Aspera.assert(uri.scheme.eql?('http') || Net::HTTP.method_defined?(:proxy_use_ssl=), type: ParameterError) { 'session proxy: scheme https is not supported by this version of Ruby' }
        {uri: uri, username: proxy[:username], password: proxy[:password]}.freeze
      end

      # @param http [Net::HTTP] Session
      def apply_tls(http)
        http.cert_store = @certificate_store unless @certificate_store.nil?
        case @insecure
        when true
          return unless [http.address.downcase, http.port].eql?(@server)
          Log.log.debug { "TLS: certificate of #{@server.join(':')} not validated" }
          http.verify_mode = OpenSSL::SSL::VERIFY_NONE
        when false
          http.verify_mode = OpenSSL::SSL::VERIFY_PEER
          http.verify_hostname = true
        end
      end

      # @param http [Net::HTTP] Session
      def apply_proxy(http)
        http.proxy_from_env = false
        uri = @proxy[:uri]
        http.proxy_address = uri&.hostname
        return if uri.nil?
        Parameters.instance.egress_cb&.call(url: uri.to_s, auth: @proxy.slice(:username, :password))
        http.proxy_port = uri.port
        http.proxy_user = @proxy[:username]
        http.proxy_pass = @proxy[:password]
        http.proxy_use_ssl = uri.scheme.eql?('https') if http.respond_to?(:proxy_use_ssl=)
      end
    end
  end
end
