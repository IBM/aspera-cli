# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'special_values'
require_relative 'bool_value'
require_relative 'security'
require_relative '../log'
require_relative '../assert'
require_relative '../line_logger'
require_relative '../units/duration'
require_relative '../schema/registry'
require_relative 'option/declarator'
require_relative 'option/type'
require_relative '../rest'
require_relative '../oauth/client/factory'
require_relative '../ssl'
require_relative '../proxy_auto_config'
require_relative '../secret/hider'
require 'openssl'
require 'socket'
require 'uri'

module Aspera
  module Cli
    # Encapsulates all HTTP/S and TLS runtime configuration options.
    # Extracted from Plugins::Config so it can be referenced independently
    # via Context#http_config without coupling to the plugin machinery.
    class Http
      extend Option::Declarator

      # Certificate file extensions recognized when scanning a folder
      CERT_EXT = %w[crt cer pem der].freeze
      # OpenSSL constant that disables peer verification (VERIFY_NONE)
      SELF_SIGNED_CERT = OpenSSL::SSL.const_get(:enon_yfirev.to_s.upcase.reverse) # cspell: disable-line

      # Keys of option `http` that are durations in seconds: a number, or a string decoded by {Units::Duration}
      DURATION_KEYS = %i[
        read_timeout write_timeout open_timeout keep_alive_timeout
        retry_sleep
        token_cache_max_age token_refresh_threshold token_refresh_max_age jwt_accepted_offset_sec jwt_expiry_offset_sec
      ].freeze

      # Keys of option `http` that are parameters of `Rest::Parameters` (not its callbacks, e.g. `session_cb`)
      REST_KEYS = %i[
        user_agent download_partial_suffix
        retry_on_error retry_on_timeout retry_on_unavailable retry_on_rate_limit retry_max retry_sleep
      ].freeze

      # Keys of `http.proxy`, see `#proxy=`
      PROXY_KEYS = %w[url pac username password].freeze

      # Schemes of `http.proxy.url`: `https` (TLS to the proxy) requires `Net::HTTP#proxy_use_ssl=` (not in Ruby 3.3)
      PROXY_SCHEMES = %w[http https].freeze

      # Address of the local host
      LOOPBACK_ADDRESS = /\A127\.|\A::1\z/
      private_constant :CERT_EXT, :SELF_SIGNED_CERT, :DURATION_KEYS, :REST_KEYS, :PROXY_KEYS, :PROXY_SCHEMES, :LOOPBACK_ADDRESS

      class << self
        # @param value [Numeric, String] Duration: number of seconds, or string, e.g. `12h`, `1d`, `1h 30m`, `0.5`
        # @return [Numeric] Number of seconds (integer, unless the string has milliseconds)
        def duration_seconds(value)
          return value if value.is_a?(Numeric)
          milliseconds = Units::Duration.new(value).to_unit('ms')
          (milliseconds % 1000).zero? ? milliseconds / 1000 : milliseconds / 1000.0
        end
      end

      # `on_set` callbacks are methods of the instance given as `target:` to `declare_options`.
      # Disabling or redirecting the validation of a server certificate, or routing through a proxy, lets a client intercept the connections
      # (and the credentials) of the server (man-in-the-middle): these options are available at security level `low` only.
      option :tls,                schema: Schema::Registry::TLS_OPTIONS,                                                                            on_set: :tls=
      # Deprecated options: given to the keys of option `tls`, with the same security level
      option :insecure,           description: 'HTTP/S: Do not validate any certificate',                   allowed: Option::Type::BOOLEAN, security: :low,
        deprecation: {last: '4.30.0', message: 'use --tls.insecure', key: 'tls.insecure'}
      option :ignore_certificate, description: 'HTTP/S: Do not validate certificate for these URLs',        allowed: Option::Type::STRING_ARRAY, security: :low,
        deprecation: {last: '4.30.0', message: 'use --tls.ignore', key: 'tls.ignore'}
      option :warn_insecure,      description: 'HTTP/S: Issue a warning if certificate is ignored',         allowed: Option::Type::BOOLEAN,
        deprecation: {last: '4.30.0', message: 'use --tls.warn', key: 'tls.warn'}
      option :cert_stores,        description: 'HTTP/S: List of folder with trusted certificates',          allowed: Option::Type::STRING_ARRAY, security: :low,
        deprecation: {last: '4.30.0', message: 'use --tls.trusted_certs', key: 'tls.trusted_certs'}
      option :http,               schema: Schema::Registry::HTTP_OPTIONS, help_depth: 2,                                                            on_set: :http=
      # Deprecated options: given to option `http` (merged, see `#http=` and `#proxy=`)
      option :http_options,       schema: Schema::Registry::HTTP_OPTIONS, deprecation: {last: '4.30.0', message: 'use --http', key: 'http'}
      option :http_proxy,         description: 'HTTP/S: URL for proxy with optional credentials', security: :low,
        deprecation: {last: '4.30.0', message: 'use --http.proxy.url, credentials in --http.proxy.username and --http.proxy.password', key: 'http.proxy', convert: :proxy_of_url}
      option :fpac,               description: 'Proxy auto configuration script', security: :low,
        deprecation: {last: '4.30.0', message: 'use --http.proxy.pac', key: 'http.proxy', convert: :proxy_of_pac}
      option :proxy_credentials,  description: 'HTTP proxy credentials for fpac: user, password', allowed: [Array, NilClass],
        deprecation: {last: '4.30.0', message: 'use --http.proxy.username and --http.proxy.password', key: 'http.proxy', convert: :proxy_of_credentials}

      def initialize
        @insecure              = false
        @warn_insecure         = true
        @ignore_cert_host_port = []
        @session_options       = {}
        @proxy                 = {}
        @proxy_pac             = nil
        # Deprecated option `http_proxy`: keys of `PROXY_KEYS`, its credentials are only for its URL
        @http_proxy            = {}
        # Deprecated option `proxy_credentials`: keys of `PROXY_KEYS`, not for the URL of `http_proxy`
        @proxy_credentials     = {}
        @http_proxy_warned     = false
        @ssl_warned_urls       = []
        @certificate_store     = nil
        @certificate_paths     = nil
      end

      attr_accessor :insecure, :warn_insecure
      # @return [Hash] Setters of the `Net::HTTP` session: keys of option `http` not dispatched elsewhere, see `#http=`
      attr_reader   :session_options
      attr_reader   :ignore_cert_host_port

      # Setter for option `http`: dispatch each key to its target immediately.
      # Keys of `REST_KEYS` go to Rest::Parameters, 'ssl_options' goes to SSL, `proxy` to `#proxy=`,
      # keys matching OAuth::Factory.instance.parameters go to OAuth, and the rest are kept
      # in `session_options` for Net::HTTP session configuration in update_session.
      # This runs on every assignment (JSON hash, dotted notation, preset merge) so timing
      # of option parsing never matters.
      # A key is merged with the current one (a `nil` value removes a key of `session_options`).
      # Durations (`DURATION_KEYS`) are converted to seconds first.
      # @param new_options [Hash] merged value of the option
      # @return [nil]
      # @raise [BadArgument] if a duration, an SSL option or the proxy is invalid
      def http=(new_options)
        Aspera.assert_type(new_options, Hash)
        new_options.each do |k, v|
          begin
            v = self.class.duration_seconds(v) if DURATION_KEYS.include?(k.to_sym) && !v.nil?
          rescue ParameterError => e
            raise BadArgument, "Option http: #{k}: #{e.message}"
          end
          if REST_KEYS.include?(k.to_sym)
            Rest::Parameters.instance.send(:"#{k}=", v)
          elsif k.to_s.eql?('ssl_options')
            begin
              Aspera::SSL.option_list = v
            rescue ParameterError => e
              raise BadArgument, e.message
            end
          elsif k.to_s.eql?('proxy')
            self.proxy = v || {}
          elsif OAuth::Factory.instance.parameters.key?(k.to_sym)
            OAuth::Factory.instance.parameters[k.to_sym] = v
          elsif v.nil?
            @session_options.delete(k)
          else
            @session_options[k] = v
          end
        end
        nil
      end

      # Setter for option `tls`.
      # A `nil` value sets the default of the key.
      # @param value [Hash] Merged value of the option, keys of schema `TlsOptions`
      # @return [nil]
      # @raise [BadArgument] if a key is unknown, or a value is invalid
      def tls=(value)
        Aspera.assert_type(value, Hash, type: BadArgument) { 'Option tls' }
        value.each do |k, v|
          case k.to_s
          when 'insecure' then @insecure = v.nil? ? false : BoolValue.true?(v)
          when 'ignore' then self.ignore_cert_host_port = Array(v)
          when 'warn' then @warn_insecure = v.nil? || BoolValue.true?(v)
          when 'trusted_certs' then self.trusted_cert_locations = Array(v)
          else Aspera.error_unexpected_value(k, type: BadArgument) { 'Option tls: key (insecure, ignore, warn, trusted_certs)' }
          end
        end
        nil
      end

      # ------------------------------------------------------------------
      # Proxy
      # ------------------------------------------------------------------

      # @return [Hash] Proxy: keys of `PROXY_KEYS` that are set, see `#proxy=`
      def proxy
        by_http_proxy = @proxy.key?('url') && @proxy['url'].eql?(@http_proxy['url'])
        (by_http_proxy ? @http_proxy : @proxy_credentials).merge(@proxy)
      end

      # Proxy of the HTTP/S sessions: key `proxy` of option `http`.
      # The deprecated options `http_proxy` and `fpac` may both be set, in any order: the PAC script is used, else the proxy of `http_proxy`.
      # @param value [Hash] Keys of `PROXY_KEYS`: `url` (empty: direct connection, whatever the environment) or `pac`, and credentials `username` and `password`; a `nil` value: key not set
      # @return [nil]
      # @raise [BadArgument] if a key is unknown, if both `url` and `pac` are set, or if `url` is not valid
      def proxy=(value)
        Aspera.assert_type(value, Hash, type: BadArgument) { 'Option http.proxy' }
        value = value.transform_keys(&:to_s)
        value.each_key { |k| Aspera.assert_values(k, PROXY_KEYS, type: BadArgument) { 'Option http.proxy: key' } }
        @proxy = value.compact
        if !@proxy.key?('pac')
          # `fpac` without value: it removed the URL of `http_proxy`, see `#proxy_of_pac`
          @proxy['url'] ||= @http_proxy['url'] if value.key?('pac') && @http_proxy.key?('url')
        elsif @proxy.key?('url') && @proxy['url'].eql?(@http_proxy['url'])
          warn_http_proxy_ignored unless @proxy['url'].empty?
          @proxy.delete('url')
        end
        Aspera.assert(@proxy['url'].nil? || @proxy['pac'].nil?, type: BadArgument) { 'Option http.proxy: url and pac are exclusive' }
        check_proxy_url(@proxy['url']) unless @proxy['url'].to_s.empty?
        @proxy_pac = @proxy['pac'].nil? ? nil : ProxyAutoConfig.new(@proxy['pac'])
        nil
      end

      # Deprecated option `http_proxy`: URL of the proxy, with optional credentials.
      # The whole value replaces a former one (e.g. of a preset), and its credentials are kept apart: the credentials of a proxy are not sent to another one.
      # @param value [String, nil] URL, e.g. `http://<USER>:<PASSWORD>@proxy.example.com:3128`, empty or `nil`: no proxy
      # @return [Hash] Value of `http.proxy`
      def proxy_of_url(value)
        @http_proxy =
          if value.to_s.empty? then {'url' => ''}
          else
            uri = parse_proxy_url(value)
            # Credentials are percent-encoded in a URL
            username, password = [uri.user, uri.password].map { |item| item.nil? ? nil : URI.decode_uri_component(item) }
            Secret::Hider.instance.add_secret_values(password)
            {'url' => "#{uri.scheme}://#{uri.host}:#{uri.port}", 'username' => username, 'password' => password}.compact
          end
        {'url' => @http_proxy['url'], 'username' => nil, 'password' => nil}
      end

      # Deprecated option `fpac`: PAC script, used instead of the URL of a source with a lower priority
      # @param value [String, nil] PAC script, `nil`: no script, the proxy of `http_proxy` is used, if any
      # @return [Hash] Value of `http.proxy`
      def proxy_of_pac(value)
        value.nil? ? {'pac' => nil} : {'pac' => value, 'url' => nil}
      end

      # Deprecated option `proxy_credentials`
      # @param value [Array<String>, nil] User name and password, `nil` or empty: no credentials
      # @return [Hash] Value of `http.proxy`
      def proxy_of_credentials(value)
        value = nil if value&.empty?
        Aspera.assert(value.nil? || value.length.eql?(2), type: BadArgument) { "Option proxy_credentials: shall have two elements (#{value.length})" }
        username, password = value
        Secret::Hider.instance.add_secret_values(password)
        @proxy_credentials = {'username' => username, 'password' => password}.compact
        {'username' => nil, 'password' => nil}
      end

      # Proxies for a URL, according to `http.proxy`, without credentials.
      # @param url [String] URL of the server
      # @return [Array<URI>, nil] Proxies to use in this order, empty for a direct connection; `nil` if no proxy is configured (environment variable `http_proxy`)
      def proxies(url)
        return @proxy_pac.get_proxies(url) unless @proxy_pac.nil?
        return if @proxy['url'].nil?
        return [] if @proxy['url'].empty?
        uri = URI.parse(url)
        # As for environment variable `http_proxy` (`URI::Generic#find_proxy`): not for the local host, nor for the hosts of `no_proxy`
        address = host_address(uri.hostname)
        return [] if address&.match?(LOOPBACK_ADDRESS)
        no_proxy = ENV['no_proxy'] || ENV.fetch('NO_PROXY', nil)
        return [] if no_proxy && !URI::Generic.use_proxy?(uri.hostname, address, uri.port, no_proxy)
        [URI.parse(@proxy['url'])]
      end

      # ------------------------------------------------------------------
      # Per-URL certificate ignore list
      # ------------------------------------------------------------------

      # @param url_list [Array<String>] URLs for which certificate is not validated
      def ignore_cert_host_port=(url_list)
        Aspera.assert_type(url_list, Array) { 'ignore certificate URLs' }
        @ignore_cert_host_port = url_list.map do |url|
          uri = URI.parse(url)
          Aspera.assert(uri.scheme.eql?('https'), type: Cli::BadArgument) { "Expecting https scheme: #{url}" }
          [uri.host, uri.port].freeze
        end
      end

      # Should the certificate be ignored for this host/port? (`tls.insecure`, `tls.ignore`)
      # Also logs a warning the first time (if `tls.warn` is set).
      def ignore_cert?(address, port)
        endpoint    = [address, port].freeze
        ignore_cert = @insecure || @ignore_cert_host_port.any?(endpoint)
        if ignore_cert && @warn_insecure
          base_url = "https://#{address}:#{port}"
          unless @ssl_warned_urls.include?(base_url)
            Log.log.warn { "Ignoring certificate for: #{base_url}. Do not deactivate certificate verification in production." }
            @ssl_warned_urls.push(base_url)
          end
        end
        Log.log.debug { "ignore cert? #{endpoint} -> #{ignore_cert}" }
        ignore_cert
      end

      # ------------------------------------------------------------------
      # Trusted certificate store / paths
      # ------------------------------------------------------------------

      # Replace the certificate store with the given locations (`tls.trusted_certs`)
      # @param path_list [Array<String>] files or folders, or `DEF` for system default; empty: system default
      def trusted_cert_locations=(path_list)
        Aspera.assert_type(path_list, Array) { 'cert locations' }
        # Empty: lazily initialized with system default
        @certificate_store = @certificate_paths = nil
        return if path_list.empty?
        Log.log.debug('Creating SSL Cert store')
        @certificate_store = OpenSSL::X509::Store.new
        @certificate_paths = []
        path_list.each do |path|
          paths_to_add = [path]
          Log.log.debug { "Adding cert location: #{path}" }
          if path.eql?(SpecialValues::DEF)
            @certificate_store.set_default_paths
            paths_to_add = [OpenSSL::X509::DEFAULT_CERT_DIR]
            paths_to_add.push(ENV.fetch(OpenSSL::X509::DEFAULT_CERT_FILE_ENV, OpenSSL::X509::DEFAULT_CERT_FILE)) unless defined?(JRUBY_VERSION)
            paths_to_add.select! { |f| File.exist?(f) }
          elsif File.file?(path)
            @certificate_store.add_file(path)
          elsif File.directory?(path)
            @certificate_store.add_path(path)
          else
            raise "No such file or folder: #{path}"
          end
          paths_to_add.each do |p|
            pp = [File.realpath(p)]
            if File.directory?(p)
              pp = Dir.children(p)
                .map { |e| File.realpath(File.join(p, e)) }
                .select { |entry| File.file?(entry) }
                .select { |entry| CERT_EXT.any? { |ext| entry.end_with?(ext) } }
            end
            @certificate_paths.concat(pp)
          end
        end
        @certificate_paths.uniq!
        nil
      end

      # Return cert file paths (computes OS defaults lazily if never set).
      def trusted_cert_locations
        if @certificate_paths.nil?
          self.trusted_cert_locations = [SpecialValues::DEF]
          locations = @certificate_paths
          # Restore to "lazy" state so next call recomputes if store was reset
          @certificate_paths = @certificate_store = nil
          return locations
        end
        @certificate_paths
      end

      # ------------------------------------------------------------------
      # HTTP session callback
      # Called every time a new Net::HTTP session is opened.
      # ------------------------------------------------------------------

      # @param http_session [Net::HTTP] HTTP session to configure
      # @return [nil]
      def update_session(http_session)
        http_session.set_debug_output(LineLogger.new(:trace2)) if Log.instance.logger.trace2?
        http_session.verify_mode = SELF_SIGNED_CERT if http_session.use_ssl? && ignore_cert?(http_session.address, http_session.port)
        http_session.cert_store = @certificate_store if @certificate_store
        Log.log.debug { "Using cert store #{http_session.cert_store} (#{@certificate_store})" } unless http_session.cert_store.nil?
        apply_proxy(http_session)
        # After the proxy: a setter of `Net::HTTP` (level low) has the last word, e.g. `proxy_address`
        @session_options.each do |k, v|
          method = "#{k}=".to_sym
          if http_session.respond_to?(method)
            http_session.send(method, v)
          else
            Log.log.error { "Unknown HTTP session attribute: #{k}" }
          end
        end
        nil
      end

      private

      # @param hostname [String] Name or address of a host
      # @return [String, nil] Address, `nil` if the name is not known here (the proxy may resolve it)
      def host_address(hostname)
        IPSocket.getaddress(hostname)
      rescue SocketError
        nil
      end

      # Set the proxy of `http.proxy` on the session, if configured: else, the session uses the one of environment variable `http_proxy`.
      # @param http_session [Net::HTTP] Session, not started
      # @return [nil]
      def apply_proxy(http_session)
        host = http_session.address
        host = "[#{host}]" if host.include?(':')
        proxy_list = proxies("#{http_session.use_ssl? ? 'https' : 'http'}://#{host}:#{http_session.port}")
        return if proxy_list.nil?
        # Configured: not the environment, also for a direct connection (PAC `DIRECT`, `no_proxy`)
        http_session.proxy_from_env = false
        proxy = proxy_list.first
        return if proxy.nil?
        Log.log.debug { "Proxy for #{host}: #{proxy}" }
        credentials = self.proxy.slice('username', 'password')
        # A proxy found by the PAC script is as trusted as the script
        Security.instance.service_url(proxy.to_s, from: @proxy['pac']) unless @proxy_pac.nil?
        Security.instance.check_egress(url: proxy.to_s, auth: credentials)
        http_session.proxy_address = proxy.hostname
        http_session.proxy_port = proxy.port
        http_session.proxy_user = credentials['username']
        http_session.proxy_pass = credentials['password']
        http_session.proxy_use_ssl = true if proxy.scheme.eql?('https')
        nil
      end

      # Only once: the options are evaluated several times
      # @return [nil]
      def warn_http_proxy_ignored
        return if @http_proxy_warned
        @http_proxy_warned = true
        Log.log.warn('Option http_proxy: ignored, the proxy is given by the PAC script')
        nil
      end

      # @param url [String] URL of a proxy
      # @return [URI] Parsed URL
      # @raise [BadArgument] if not a URL with a scheme of `PROXY_SCHEMES` and a host (the message does not include the URL: it may have credentials)
      def parse_proxy_url(url)
        Aspera.assert_type(url, String, type: BadArgument) { 'Proxy URL' }
        uri =
          begin
            URI.parse(url)
          rescue URI::InvalidURIError
            raise BadArgument, 'Proxy URL: not a valid URL, expect e.g. http://proxy.example.com:3128'
          end
        Aspera.assert_values(uri.scheme, PROXY_SCHEMES, type: BadArgument) { 'Proxy URL: scheme' }
        Aspera.assert(!uri.host.to_s.empty?, type: BadArgument) { 'Proxy URL: no host' }
        Aspera.assert(uri.scheme.eql?('http') || Net::HTTP.method_defined?(:proxy_use_ssl=), type: BadArgument) do
          'Proxy URL: scheme https (TLS to the proxy) is not supported by this version of Ruby (Net::HTTP)'
        end
        uri
      end

      # @param url [String] Value of `http.proxy.url`
      # @raise [BadArgument] if not valid, or with credentials: they go in `username` and `password` (hidden as secrets)
      def check_proxy_url(url)
        Aspera.assert(parse_proxy_url(url).userinfo.nil?, type: BadArgument) do
          'Option http.proxy.url: give the credentials in http.proxy.username and http.proxy.password'
        end
      end
    end
  end
end
