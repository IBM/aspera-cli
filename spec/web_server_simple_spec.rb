# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/web_server_simple'
require 'openssl'
require 'net/http'
require 'tmpdir'
require 'uri'
require 'logger'
require 'securerandom'
require 'stringio'

RSpec.describe(Aspera::WebServerSimple) do
  describe '.loopback?' do
    it 'is true for local addresses' do
      %w[localhost 127.0.0.1 127.0.0.2 ::1].each { |host| expect(described_class.loopback?(host)).to(be(true), host) }
    end

    it 'is false for other addresses and host names' do
      ['0.0.0.0', '::', '192.168.1.10', 'myhost', '', nil].each { |host| expect(described_class.loopback?(host)).to(be(false), host.inspect) }
    end
  end

  describe '.assert_protected' do
    it 'accepts a loopback address without protection' do
      expect { described_class.assert_protected('localhost', protected: false, what: 'token') }.not_to(raise_error)
    end

    it 'accepts a protected server on any address' do
      expect { described_class.assert_protected('0.0.0.0', protected: true, what: 'token') }.not_to(raise_error)
    end

    it 'refuses an unprotected server on a non-loopback address' do
      expect { described_class.assert_protected('0.0.0.0', protected: false, what: 'token') }
        .to(raise_error(Aspera::ParameterError, /token is required when the server listens on an address that is not loopback .*: 0\.0\.0\.0/))
    end

    it 'raises the given exception' do
      expect { described_class.assert_protected('myhost', protected: false, what: 'token', type: ArgumentError) }.to(raise_error(ArgumentError))
    end
  end

  describe '.url and .servlet_parameters' do
    it 'splits the parameters of a command' do
      expect(described_class.url({})).to(eq(URI('http://localhost:8080')))
      expect(described_class.servlet_parameters({url: 'http://localhost:1', cert: 'c', key: 'k', chain: 'x', username: 'u'})).to(eq({username: 'u'}))
    end
  end

  describe '.serve' do
    let(:server) { instance_double(described_class, mount: nil, start: nil) }

    before { allow(described_class).to(receive(:new).and_return(server)) }

    it 'mounts the servlet on the path of url, with the arguments of the block, and starts' do
      described_class.serve({url: 'https://127.0.0.1:9443/path', cert: 'c', key: 'k', other: 1}, WEBrick::HTTPServlet::AbstractServlet, protected: false, what: 'token') { %w[a b] }
      expect(described_class).to(have_received(:new).with(URI('https://127.0.0.1:9443/path'), cert: 'c', key: 'k'))
      expect(server).to(have_received(:mount).with('/path', WEBrick::HTTPServlet::AbstractServlet, 'a', 'b'))
      expect(server).to(have_received(:start))
    end

    it 'refuses an unprotected server before creating it and evaluating the arguments' do
      evaluated = false
      expect do
        described_class.serve({url: 'http://0.0.0.0:8080'}, WEBrick::HTTPServlet::AbstractServlet, protected: false, what: 'token') do
          evaluated = true
          []
        end
      end.to(raise_error(Aspera::ParameterError, /token is required/))
      expect(evaluated).to(be(false))
      expect(described_class).not_to(have_received(:new))
    end
  end

  describe '#initialize' do
    it 'listens on an IPv6 address given in brackets in the URL' do
      skip('no IPv6 loopback') if Socket.ip_address_list.none?(&:ipv6_loopback?)
      server = described_class.new(URI('http://[::1]:0'))
      expect(server.config[:BindAddress]).to(eq('::1'))
      expect(server.listeners.map { |listener| listener.local_address.ip_address }).to(eq(['::1']))
    ensure
      server&.shutdown
    end
  end

  describe 'addresses of localhost' do
    # @return [TCPServer, nil] Socket on the address, `nil` if the machine does not have it (e.g. IPv6 disabled)
    def occupy(address, port = 0)
      TCPServer.new(address, port)
    rescue Errno::EADDRNOTAVAIL, Errno::EAFNOSUPPORT
      nil
    end

    let(:addresses) do
      %w[127.0.0.1 ::1].select do |address|
        socket = occupy(address)
        socket&.close
        !socket.nil?
      end
    end

    it 'listens on all of them, on the same port' do
      server = described_class.new(URI('http://localhost:0'))
      opened = server.listeners.map(&:local_address)
      expect(opened.map(&:ip_address)).to(match_array(addresses))
      expect(opened.map(&:ip_port).uniq).to(eq([server.uri.port]))
    ensure
      server&.listeners&.each(&:close)
    end

    it 'refuses to start if another process listens on one of them, and leaves no socket open' do
      addresses.each do |address|
        other = occupy(address)
        port = other.local_address.ip_port
        expect { described_class.new(URI("http://localhost:#{port}")) }.to(raise_error(Errno::EADDRINUSE))
        other.close
        # All addresses are free again
        server = described_class.new(URI("http://localhost:#{port}"))
        expect(server.listeners.size).to(eq(addresses.size))
        server.listeners.each(&:close)
      end
    end

    it 'gives the same error on Windows, where the system can refuse the access to a used port' do
      stub_const('Aspera::WebServerSimple::PORT_USED_ERRORS', [Errno::EADDRINUSE, Errno::EACCES])
      allow(Socket).to(receive(:tcp_server_sockets).and_raise(Errno::EACCES))
      expect { described_class.new(URI('http://localhost:8080')) }.to(raise_error(Errno::EADDRINUSE))
    end

    it 'does not need an address that the machine does not have' do
      allow(Socket).to(receive(:tcp_server_sockets).and_call_original)
      allow(Socket).to(receive(:tcp_server_sockets).with('::1', anything).and_raise(Errno::EADDRNOTAVAIL))
      server = described_class.new(URI('http://localhost:0'))
      expect(server.listeners.map { |listener| listener.local_address.ip_address }).to(eq(['127.0.0.1']))
    ensure
      server&.listeners&.each(&:close)
    end
  end

  describe '#uri and #start' do
    it 'listens on any free port with port 0, and in a thread leaves signals to the application' do
      server = described_class.new(URI('http://127.0.0.1:0'))
      server.mount_proc('/') { |_, res| res.body = 'ok' }
      expect(server.uri.port).to(eq(server.config[:Port]))
      expect(server.uri.port).not_to(eq(0))
      handler = proc {}
      previous = trap('INT', handler)
      thread = Thread.new { server.start }
      expect(Net::HTTP.get(server.uri)).to(eq('ok'))
      # not replaced by the server
      expect(trap('INT', previous)).to(be(handler))
    ensure
      server&.shutdown
      thread&.join
    end
  end

  describe '#initialize with HTTPS' do
    it 'loads PEM certificate, key and chain' do
      Dir.mktmpdir do |dir|
        key = OpenSSL::PKey::RSA.new(2048)
        cert = described_class.self_signed_cert(key)
        File.write(File.join(dir, 'key.pem'), key.to_pem)
        File.write(File.join(dir, 'cert.pem'), cert.to_pem)
        server = described_class.new(URI('https://127.0.0.1:0'), cert: File.join(dir, 'cert.pem'), key: File.join(dir, 'key.pem'), chain: File.join(dir, 'cert.pem'))
        expect(server.config[:SSLCertificate].to_der).to(eq(cert.to_der))
        expect(server.config[:SSLExtraChainCert].map(&:to_der)).to(eq([cert.to_der]))
      ensure
        server&.shutdown
      end
    end
  end

  describe 'TlsRawSocket' do
    let(:raw_socket) { instance_double(TCPSocket, wait_readable: nil) }
    let(:tls_socket) { instance_double(OpenSSL::SSL::SSLSocket, to_io: raw_socket, ungetc: nil) }
    let(:socket) { described_class.const_get(:TlsRawSocket).new(tls_socket) }

    it 'is ready when the TLS layer already holds data, which is kept for the next read' do
      allow(tls_socket).to(receive(:read_nonblock).with(1, exception: false).and_return('P'))
      expect(socket.wait_readable(0.5)).to(be_truthy)
      expect(tls_socket).to(have_received(:ungetc).with('P'))
      expect(raw_socket).not_to(have_received(:wait_readable))
    end

    it 'is ready at the end of the connection' do
      allow(tls_socket).to(receive(:read_nonblock).and_return(nil))
      expect(socket.wait_readable(0.5)).to(be_truthy)
      expect(tls_socket).not_to(have_received(:ungetc))
    end

    it 'waits on the socket when the TLS layer has nothing' do
      allow(tls_socket).to(receive(:read_nonblock).and_return(:wait_readable))
      expect(socket.wait_readable(0.5)).to(be_nil)
      expect(raw_socket).to(have_received(:wait_readable).with(0.5))
    end
  end

  describe '#service' do
    it 'reads the body of a refused request: no reset of the connection before the client reads the response' do
      server = described_class.new(URI('https://127.0.0.1:0'))
      thread = Thread.new { server.start }
      sleep(0.01) until server.status.eql?(:Running)
      # with TLS, Net::HTTP sends headers and body in separate records: the server refused the request on the headers
      codes = Array.new(100) do
        http = Net::HTTP.new('127.0.0.1', server.uri.port)
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_NONE
        http.start { |h| h.post('/wrong', '{}', 'Content-Type' => 'application/json').code }
      rescue SystemCallError, IOError, OpenSSL::SSL::SSLError => e
        e.class.name
      end
      expect(codes.tally).to(eq({'404' => 100}))
    ensure
      server&.shutdown
      thread&.join
    end

    it 'does not read a large or chunked body' do
      server = described_class.new(URI('http://127.0.0.1:0'))
      [{'content-length' => (2 << 20).to_s}, {'content-length' => nil, 'transfer-encoding' => 'chunked'}].each do |headers|
        request = instance_double(WEBrick::HTTPRequest, unparsed_uri: '/wrong', path: '/wrong', body: nil)
        allow(request).to(receive(:[]) { |name| headers[name] })
        expect { server.service(request, nil) }.to(raise_error(WEBrick::HTTPStatus::NotFound))
        expect(request).not_to(have_received(:body))
      end
    ensure
      server&.shutdown
    end
  end

  # A servlet reads the body of a request whole, in memory
  describe 'size of the body of a request' do
    let(:limit) { 1000 }
    let(:received) { [] }
    let(:server) { described_class.new(URI('http://127.0.0.1:0')) }
    let(:thread) { Thread.new { server.start } }

    before do
      stub_const("#{described_class}::BODY_MAX_BYTES", limit)
      bodies = received
      server.mount_proc('/echo') do |request, response|
        bodies.push(request.body)
        response.body = request.body.to_s.bytesize.to_s
      end
      thread
      sleep(0.01) until server.status.eql?(:Running)
    end

    after do
      server.shutdown
      thread.join
    end

    # @param body    [String, nil] Body sent with its size
    # @param chunked [String, nil] Body sent in chunks, without its size
    # @return [Array(String, String)] Status and body of the response
    def post(body: nil, chunked: nil)
      request = Net::HTTP::Post.new('/echo', 'Content-Type' => 'text/plain')
      if chunked.nil?
        request.body = body
      else
        request['Transfer-Encoding'] = 'chunked'
        request.body_stream = StringIO.new(chunked)
      end
      response = Net::HTTP.start('127.0.0.1', server.uri.port) { |http| http.request(request) }
      [response.code, response.body]
    rescue SystemCallError, IOError => e
      # The server answers and closes before the whole body is sent
      [e.class.name, nil]
    end

    it 'gives the servlet a body up to the limit, with its size or in chunks' do
      expect(post(body: 'a' * limit)).to(eq(['200', limit.to_s]))
      expect(post(chunked: 'b' * limit)).to(eq(['200', limit.to_s]))
      expect(received).to(eq(['a' * limit, 'b' * limit]))
    end

    it 'refuses a larger body, by its size, before the servlet' do
      expect(post(body: 'a' * (limit + 1)).first).to(eq('413'))
      expect(received).to(be_empty)
    end

    it 'refuses a larger body in chunks, when the servlet reads it' do
      expect(post(chunked: 'b' * (limit + 1)).first).to(eq('413'))
      expect(received).to(be_empty)
    end

    it 'refuses a body announced larger than the limit without reading it' do
      request = instance_double(WEBrick::HTTPRequest, unparsed_uri: '/echo', path: '/echo', body: nil)
      # Larger than what is read of a refused request (1 MiB)
      allow(request).to(receive(:[]) { |name| {'content-length' => (2 << 20).to_s}[name] })
      expect { server.service(request, nil) }.to(raise_error(WEBrick::HTTPStatus::RequestEntityTooLarge))
      expect(request).not_to(have_received(:body))
    end
  end

  describe 'access log' do
    it 'hides the secrets of the query: code of a browser login, and by key name' do
      log = Aspera::Log.instance
      saved_logger = log.logger
      output = StringIO.new
      log.instance_variable_set(:@logger, Logger.new(output).extend(Aspera::Log::TraceLevels))
      log.formatter = ->(_s, _d, _p, m) { "#{m}\n" }
      log.level = :debug
      code = SecureRandom.alphanumeric(16)
      token = SecureRandom.alphanumeric(16)
      server = described_class.new(URI('http://127.0.0.1:0'))
      server.mount_proc('/cb') { |_, res| res.body = 'ok' }
      thread = Thread.new { server.start }
      # else a shutdown before the start would not stop the server
      sleep(0.01) until server.status.eql?(:Running)
      expect(Net::HTTP.get(URI("#{server.uri}/cb?code=#{code}&state=s1&access_token=#{token}"))).to(eq('ok'))
      # the access log is written once the response is sent: by the thread of the request, which the server waits for
      server.shutdown
      thread.join
      expect(output.string).to(include('webrick log', 'GET /cb?code=', '&state=s1&access_token='))
      expect(output.string).not_to(include(code))
      expect(output.string).not_to(include(token))
    ensure
      server&.shutdown
      thread&.join
      log.instance_variable_set(:@logger, saved_logger)
    end
  end
end
