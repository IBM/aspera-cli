# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'environment'
require_relative 'log'
require_relative 'secret/hider'
require_relative 'assert'
require 'delegate'
require 'ipaddr'
require 'webrick'

module Aspera
  # Simple WEBrick server with HTTPS support
  class WebServerSimple < WEBrick::HTTPServer
    PARAMS = %i[cert key chain].freeze
    DEFAULT_URL = 'http://localhost:8080'
    GENERIC_ISSUER = '/C=FR/O=Test/OU=Test/CN=Test'
    ONE_YEAR_SECONDS = 365 * 24 * 60 * 60
    PKCS12_EXT = %w[p12 pfx].map { |i| ".#{i}" }.freeze
    CLOCK_SKEW_OFFSET_SEC = 5
    # Largest body of a refused request that is read before the connection is closed, see `#service`
    DRAIN_MAX_BYTES = 1 << 20
    # Largest body of a request: a servlet reads it whole, in memory (JSON, form). A larger one is refused (413), see `#service`
    BODY_MAX_BYTES = 8 << 20
    # Addresses of `localhost`: a browser tries both, whatever the system declares for this name
    LOCALHOST_ADDRESSES = %w[127.0.0.1 ::1].freeze
    # Errors when the machine does not have an address, e.g. IPv6 disabled: no other process can listen on it either
    NO_ADDRESS_ERRORS = [Errno::EADDRNOTAVAIL, Errno::EAFNOSUPPORT].freeze
    # Errors when another process uses the port. Windows: `EACCES` if that process does not share it, or if the system reserves the port.
    PORT_USED_ERRORS = [Errno::EADDRINUSE, *(Errno::EACCES if Environment.instance.os.eql?(Environment::OS_WINDOWS))].freeze
    # Maximum number of ports tried, when any port that is free on all addresses is requested
    FREE_PORT_TRIES = 10

    private_constant :PARAMS, :DEFAULT_URL, :GENERIC_ISSUER, :ONE_YEAR_SECONDS, :PKCS12_EXT, :CLOCK_SKEW_OFFSET_SEC, :DRAIN_MAX_BYTES,
      :LOCALHOST_ADDRESSES, :NO_ADDRESS_ERRORS, :PORT_USED_ERRORS, :FREE_PORT_TRIES

    # Logger of WEBrick: its information messages (version, start, shutdown) at debug level, the server logs its URL
    class WebrickLogger < SimpleDelegator
      def info(message = nil, &block) = debug(message, &block)
      def info? = debug?
    end
    private_constant :WebrickLogger

    # Body of a request sent in chunks: its size is not announced, so it is counted when a servlet reads it
    module LimitedBody
      # @yieldparam chunk [String] Part of the body, if a block is given: nothing is kept
      # @return [String, nil] Body, read whole when no block is given
      # @raise [WEBrick::HTTPStatus::RequestEntityTooLarge] If the body is larger than `BODY_MAX_BYTES`
      def body(&block)
        # Once read, the request has no more `Transfer-Encoding`
        return super if block || !self['transfer-encoding']
        super do |chunk|
          raise WEBrick::HTTPStatus::RequestEntityTooLarge if @body.bytesize + chunk.bytesize > BODY_MAX_BYTES
          @body << chunk
        end
      end
    end
    private_constant :LimitedBody

    # Socket under a TLS connection: ready to read also when the TLS layer already holds data.
    # WEBrick waits for a request on the raw socket. JRuby can read the request from the socket with the end of the TLS 1.3 handshake:
    # nothing more comes on the raw socket, and WEBrick closed the connection without response after `RequestTimeout` (30 seconds).
    class TlsRawSocket < SimpleDelegator
      # @param tls_socket [OpenSSL::SSL::SSLSocket] TLS connection
      def initialize(tls_socket)
        super(tls_socket.to_io)
        @tls_socket = tls_socket
      end

      # @param timeout [Numeric, nil] Maximum time to wait, in seconds
      # @return [Object, nil] `nil` if there is nothing to read after `timeout`
      def wait_readable(timeout = nil)
        data = @tls_socket.read_nonblock(1, exception: false)
        return __getobj__.wait_readable(timeout) if data.is_a?(Symbol)
        # `nil`: end of the connection, found by the next read
        @tls_socket.ungetc(data) unless data.nil?
        self
      end
    end
    private_constant :TlsRawSocket

    # @return [URI] URL of the server, with the port it listens on: any free port if `0` was given
    attr_reader :uri

    class << self
      # @param host [String] Host name or IP address the server listens on
      # @return [Boolean] `true` if the server is reachable from the local host only
      def loopback?(host)
        return true if host.eql?('localhost')
        address = IPAddr.new(host)
        # Older versions of ipaddr do not see IPv4-mapped IPv6 addresses (::ffff:127.0.0.1) as loopback
        address = address.native if address.ipv4_mapped?
        address.loopback?
      rescue IPAddr::Error
        false
      end

      # @param parameters [Hash] Parameters of a command that starts a server (symbol keys): `url`, `cert`, `key`, `chain`, others are for the servlet
      # @return [URI] URL of the server: `url`, or `DEFAULT_URL`
      def url(parameters) = URI.parse(parameters.fetch(:url, DEFAULT_URL))

      # @param parameters [Hash] Parameters of a command that starts a server, see `url`
      # @return [Hash] Parameters of the servlet: other than `url`, `cert`, `key`, `chain`
      def servlet_parameters(parameters) = parameters.except(:url, *PARAMS)

      # Start a server with one servlet on the path of `url`, until signal INT or TERM.
      # A server without protection reachable from the network is refused, see `assert_protected`.
      # @param parameters [Hash]      Parameters of the command, see `url`
      # @param servlet    [Class]     Servlet
      # @param protected  [Boolean]   `true` if requests are authenticated or restricted
      # @param what       [String]    Parameters that protect the server, for the error message
      # @param type       [Exception] Exception to raise
      # @yieldreturn [Array] Arguments of the servlet, evaluated once parameters are checked
      def serve(parameters, servlet, protected:, what:, type: ParameterError)
        uri = url(parameters)
        assert_protected(uri.hostname, protected: protected, what: what, type: type)
        server = new(uri, **parameters.slice(*PARAMS))
        server.mount(uri.path, servlet, *yield)
        server.start
      end

      # Refuse a server without protection reachable from the network: anyone could call it
      # @param host      [String]    Host name or IP address the server listens on
      # @param protected [Boolean]   `true` if requests are authenticated or restricted
      # @param what      [String]    Parameters that protect the server, for the error message
      # @param type      [Exception] Exception to raise
      # @raise [Exception] if not protected and `host` is not a loopback address
      def assert_protected(host, protected:, what:, type: ParameterError)
        Aspera.assert(protected || loopback?(host), type: type) do
          "#{what} is required when the server listens on an address that is not loopback (localhost, 127.0.0.0/8, ::1): #{host}"
        end
      end

      # Generate or fill and self sign certificate
      def self_signed_cert(private_key, digest: 'SHA256')
        cert = OpenSSL::X509::Certificate.new
        cert.subject = cert.issuer = OpenSSL::X509::Name.parse(GENERIC_ISSUER)
        cert.not_before = Time.now - CLOCK_SKEW_OFFSET_SEC
        cert.not_after  = cert.not_before + ONE_YEAR_SECONDS
        cert.public_key = private_key.public_key
        cert.serial = 0x0
        cert.version = 2
        ef = OpenSSL::X509::ExtensionFactory.new
        ef.issuer_certificate = cert
        ef.subject_certificate = cert
        cert.extensions = [
          ef.create_extension('basicConstraints', 'CA:TRUE', true),
          ef.create_extension('subjectKeyIdentifier', 'hash')
          # ef.create_extension('keyUsage', 'cRLSign,keyCertSign', true),
        ]
        cert.add_extension(ef.create_extension('authorityKeyIdentifier', 'keyid:always,issuer:always'))
        cert.sign(private_key, OpenSSL::Digest.new(digest))
        cert
      end

      # @return [Array<OpenSSL::X509::Certificate>] list of Certificates from chain file
      def read_chain_file(chain)
        File.read(chain).scan(/-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----/m).map { |i| OpenSSL::X509::Certificate.new(i) }
      end
    end

    # @param uri   [URI]    Local address where server will listen (use scheme, host and port only), port `0` for any free port
    # @param cert  [String] Path to certificate file, either with extension .p12 or .pfx, else assumed PEM
    # @param key   [String] Path to key file (PEM) or passphrase (pkcs12)
    # @param chain [String] Path to certificate chain file (PEM only)
    def initialize(uri, cert: nil, key: nil, chain: nil)
      Aspera.assert_type(uri, URI)
      @uri = uri.dup
      # see https://www.rubydoc.info/stdlib/webrick/WEBrick/Config
      webrick_options = {
        # without brackets of IPv6 address
        BindAddress: @uri.hostname,
        Port:        @uri.port,
        Logger:      WebrickLogger.new(Log.log),
        AccessLog:   [[self, WEBrick::AccessLog::COMMON_LOG_FORMAT]] # replace default access log to call local method "<<" below
      }
      case @uri.scheme
      when 'http'
        Log.log.debug('HTTP mode')
      when 'https'
        # Required lazily: webrick/ssl.rb reads OpenSSL::OPENSSL_VERSION at load time,
        # a constant CosmoRuby's OpenSSL shim does not define, so requiring it
        # unconditionally at file load would break any command in a Cosmo build
        # even when no HTTPS server is ever started.
        require 'webrick/https'
        webrick_options[:SSLEnable] = true
        if cert.nil? && key.nil?
          webrick_options[:SSLCertName] = [['CN', WEBrick::Utils.getservername]]
        elsif cert && PKCS12_EXT.include?(File.extname(cert).downcase)
          # PKCS12
          Log.log.debug('Using PKCS12 certificate')
          Aspera.assert(!key.nil?, type: ParameterError) { 'PKCS12 requires a key (password)' }
          pkcs12 = OpenSSL::PKCS12.new(File.read(cert), key)
          webrick_options[:SSLCertificate] = pkcs12.certificate
          webrick_options[:SSLPrivateKey] = pkcs12.key
          webrick_options[:SSLExtraChainCert] = pkcs12.ca_certs
        else
          Log.log.debug('Using PEM certificate')
          webrick_options[:SSLPrivateKey] = if key.nil?
            OpenSSL::PKey::RSA.new(4096)
          else
            OpenSSL::PKey::RSA.new(File.read(key))
          end
          webrick_options[:SSLCertificate] = if cert.nil?
            self.class.self_signed_cert(webrick_options[:SSLPrivateKey])
          else
            OpenSSL::X509::Certificate.new(File.read(cert))
          end
          webrick_options[:SSLExtraChainCert] = self.class.read_chain_file(chain) unless chain.nil?
          Aspera.assert(webrick_options[:SSLCertificate].public_key.to_der == webrick_options[:SSLPrivateKey].public_key.to_der, type: ParameterError) { 'key and cert do not match' }
        end
      end
      # call constructor of parent class, but capture STDERR
      # self signed certificate generates characters on STDERR
      # see create_self_signed_cert in webrick/ssl.rb
      Log.capture_stderr { super(webrick_options) }
      @uri.port = config[:Port]
    end

    # Listen on all addresses of the host name, or fail.
    # WEBrick ignores an address used by another process as long as it can open one: clients that use the other address,
    # e.g. the browser with the result of a login, would then talk to that process, which may belong to another user.
    # Called by the constructor of WEBrick.
    # @param address [String, nil] Host name or IP address
    # @param port    [Integer]     Port, `0` for any port that is free on all addresses
    # @raise [Errno::EADDRINUSE] The port is used on one of the addresses
    def listen(address, port)
      tries ||= 0
      selected = port
      no_address = nil
      listen_addresses(address).each do |ip|
        super(ip, selected)
        selected = @listeners.last.addr[1] if selected.eql?(0)
      rescue *NO_ADDRESS_ERRORS => e
        Log.log.debug { "Not listening on #{ip}: #{e.message}" }
        no_address = e
      end
      raise no_address if @listeners.empty? && no_address
    rescue SystemCallError => e
      @listeners.each(&:close)
      @listeners.clear
      raise unless PORT_USED_ERRORS.any? { |type| e.is_a?(type) }
      retry if port.eql?(0) && (tries += 1) < FREE_PORT_TRIES
      raise e if e.is_a?(Errno::EADDRINUSE)
      raise Errno::EADDRINUSE, e.message
    end

    # Serve requests until #shutdown.
    # In the main thread, signals INT and TERM call #shutdown.
    # In another thread, signals are left to the application, which calls #shutdown, e.g. INT interrupts the main thread.
    def start
      Log.log.info { "Listening on #{@uri}" }
      if Thread.current.equal?(Thread.main)
        # kill (-TERM) for graceful shutdown
        handler = proc { shutdown }
        %i{INT TERM}.each { |sig| trap(sig, &handler) }
      end
      super
    end

    # Serve the requests of a connection, see `TlsRawSocket`
    # @param sock [TCPSocket, OpenSSL::SSL::SSLSocket] Connection
    def run(sock)
      if RUBY_ENGINE.eql?('jruby') && config[:SSLEnable]
        raw_socket = TlsRawSocket.new(sock)
        sock.define_singleton_method(:to_io) { raw_socket }
      end
      super
    end

    # On an error (e.g. 404 for a path with no servlet, raised before a servlet reads the body), WEBrick closes the connection
    # without reading the body of the request. Closing a socket with unread data makes the TCP stack send a reset,
    # which can reach the client before it reads the response: `Connection reset by peer`.
    # With TLS, `Net::HTTP` sends headers and body in separate records, so the body is often unread.
    # So the body is read first, unless it is large or chunked.
    # A body larger than `BODY_MAX_BYTES` is refused: here by its announced size, else when it is read (see `LimitedBody`).
    def service(request, response)
      if request['transfer-encoding']
        request.extend(LimitedBody)
      elsif request['content-length'].to_i > BODY_MAX_BYTES
        raise WEBrick::HTTPStatus::RequestEntityTooLarge
      end
      super
    rescue StandardError
      drain_body(request)
      raise
    end

    # Log of web server access (option `AccessLog`): the request line has the query, e.g. the code of a browser login, which is hidden
    # (see `Secret::Hider#hide_serialized_secrets`), also with the logger of a host application
    def <<(access_log)
      Log.log.debug do
        line = access_log.chomp
        line = Secret::Hider.instance.hide_serialized_secrets(line) unless Secret::Hider.instance.log_secrets
        "webrick log #{line}"
      end
    end

    private

    # @param address [String, nil] Host name or IP address
    # @return [Array<String, nil>] IP addresses to listen on
    def listen_addresses(address)
      return LOCALHOST_ADDRESSES if address.to_s.casecmp?('localhost')
      return [address] if address.to_s.empty?
      Addrinfo.getaddrinfo(address, nil, nil, :STREAM).map(&:ip_address).uniq
    end

    # Read the rest of the body of a request: with a `Content-Length` up to `DRAIN_MAX_BYTES`
    # @param request [WEBrick::HTTPRequest] Request
    def drain_body(request)
      length = request['content-length']
      return if length.nil? || request['transfer-encoding'] || Integer(length, exception: false).to_i > DRAIN_MAX_BYTES
      request.body
    rescue StandardError => e
      # e.g. timeout or connection closed: the connection is closed anyway
      Log.log.debug { "drain request body: #{e.class}: #{e.message}" }
    end
  end
end
