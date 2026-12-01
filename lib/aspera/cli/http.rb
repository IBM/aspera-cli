# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'special_values'
require_relative '../log'
require_relative '../assert'
require_relative '../line_logger'
require_relative '../units/duration'
require_relative '../schema/registry'
require_relative 'option/declarator'
require_relative '../rest'
require_relative '../oauth/client/factory'
require_relative '../ssl'
require 'openssl'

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

      # Keys of `http_options` that are durations in seconds: a number, or a string decoded by {Units::Duration}
      DURATION_KEYS = %i[
        read_timeout write_timeout open_timeout keep_alive_timeout
        retry_sleep
        token_cache_max_age token_refresh_threshold token_refresh_max_age jwt_accepted_offset_sec jwt_expiry_offset_sec
      ].freeze

      # Keys of `http_options` that are parameters of `Rest::Parameters` (not its callbacks, e.g. `session_cb`)
      REST_KEYS = %i[
        user_agent download_partial_suffix
        retry_on_error retry_on_timeout retry_on_unavailable retry_max retry_sleep
      ].freeze

      private_constant :CERT_EXT, :SELF_SIGNED_CERT, :DURATION_KEYS, :REST_KEYS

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
      option :insecure,           description: 'HTTP/S: Do not validate any certificate',                   allowed: Option::Type::BOOLEAN, default: false, on_set: :insecure=, security: :low
      option :ignore_certificate, description: 'HTTP/S: Do not validate certificate for these URLs',        allowed: Option::Type::STRING_ARRAY,            on_set: :ignore_cert_host_port=, security: :low
      option :warn_insecure,      description: 'HTTP/S: Issue a warning if certificate is ignored',         allowed: Option::Type::BOOLEAN, default: true,  on_set: :warn_insecure=
      option :cert_stores,        description: 'HTTP/S: List of folder with trusted certificates',          allowed: Option::Type::STRING_ARRAY,            on_set: :trusted_cert_locations=, security: :low
      option :http_options,       schema: Schema::Registry::HTTP_OPTIONS,                                                                           on_set: :http_options=
      option :http_proxy,         description: 'HTTP/S: URL for proxy with optional credentials',                                                   on_set: :http_proxy=, security: :low

      def initialize
        @insecure              = false
        @warn_insecure         = true
        @ignore_cert_host_port = []
        @http_options          = {}
        @ssl_warned_urls       = []
        @certificate_store     = nil
        @certificate_paths     = nil
      end

      attr_accessor :insecure, :warn_insecure
      attr_reader   :ignore_cert_host_port, :http_options

      # Setter for http_options: dispatch each key to its target singleton immediately.
      # Keys of `REST_KEYS` go to Rest::Parameters, 'ssl_options' goes to SSL,
      # keys matching OAuth::Factory.instance.parameters go to OAuth, and the rest are kept
      # in @http_options for Net::HTTP session configuration in update_session.
      # This runs on every assignment (JSON hash, dotted notation, preset merge) so timing
      # of option parsing never matters.
      # Durations (`DURATION_KEYS`) are converted to seconds first.
      # @param new_options [Hash] merged http_options hash
      # @return [nil]
      # @raise [BadArgument] if a duration or an SSL option is invalid
      def http_options=(new_options)
        Aspera.assert_type(new_options, Hash)
        kept = {}
        new_options.each do |k, v|
          begin
            v = self.class.duration_seconds(v) if DURATION_KEYS.include?(k.to_sym)
          rescue ParameterError => e
            raise BadArgument, "Option http_options: #{k}: #{e.message}"
          end
          if REST_KEYS.include?(k.to_sym)
            Rest::Parameters.instance.send(:"#{k}=", v)
          elsif k.to_s.eql?('ssl_options')
            begin
              Aspera::SSL.option_list = v
            rescue ParameterError => e
              raise BadArgument, e.message
            end
          elsif OAuth::Factory.instance.parameters.key?(k.to_sym)
            OAuth::Factory.instance.parameters[k.to_sym] = v
          else
            kept[k] = v
          end
        end
        @http_options = kept
        nil
      end

      # ------------------------------------------------------------------
      # Proxy
      # ------------------------------------------------------------------

      def http_proxy=(value)
        URI.parse(value)
        ENV['http_proxy'] = value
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

      # Should the certificate be ignored for this host/port?
      # Also logs a warning the first time (if warn_insecure is set).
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

      # Add files, folders or the default OS locations to the cert store.
      # @param path_list [Array<String>] list of file/folder paths to add to the certificate store
      # @return [nil]
      # Replace the certificate store with the given locations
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
        @http_options.each do |k, v|
          method = "#{k}=".to_sym
          if http_session.respond_to?(method)
            http_session.send(method, v)
          else
            Log.log.error { "Unknown HTTP session attribute: #{k}" }
          end
        end
        nil
      end
    end
  end
end
