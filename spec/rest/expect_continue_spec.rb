# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/rest/open_api'
require 'openssl'
require 'socket'
require 'tempfile'

# Body larger than what the buffers of a connection hold: the client cannot send it if the server does not read it
RSpec.describe(Aspera::Rest::ExpectContinue) do
  size = 20_000_000
  operation = {'method' => 'POST', 'path' => '/media', 'body' => 'raw', 'body_required' => true, 'media_type' => 'application/octet-stream'}
  parameter = {'name' => '', 'in' => 'body', 'file' => true}
  let(:file) { Tempfile.create('media').tap { |io| io.truncate(size) } }
  # Headers of each request received, and number of bytes of its body
  let(:received) { Queue.new }
  let(:tcp) { TCPServer.new('127.0.0.1', 0) }
  let(:server) { tcp }
  let(:client) { Aspera::Rest::Client.new(base_url: "http://127.0.0.1:#{tcp.addr[1]}", session: {read_timeout: 10}) }

  after do
    tcp.close
    # Waited for: JRuby does not exit while a thread runs
    @thread&.kill&.join(10)
    file.close
    File.unlink(file.path)
  end

  # Starts a server
  # @yieldparam connection [IO]     Connection
  # @yieldparam head       [String] Request, without its body
  # @yieldreturn [void] The connection is then closed
  def serve
    # Read here: after the example, `server` in the thread would be a new server, without any client
    listener = server
    @thread = Thread.new do
      loop do
        break if listener.closed?
        connection = listener.accept
        head = connection.gets("\r\n\r\n")
        yield(connection, head)
      rescue SystemCallError, IOError, OpenSSL::SSL::SSLError
        nil
      ensure
        connection&.close
      end
    end
  end

  # Reads the body of a request
  # @return [void]
  def read_body(connection, head) = received.push([head, IO.copy_stream(connection, File::NULL, head[/^content-length: (\d+)/i, 1].to_i)])

  # @return [String] Answer
  def answer(status, body = '{}') = "HTTP/1.1 #{status}\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"

  # Sends the file
  # @return [Array(Object, String)] Data and code of the answer
  define_method(:upload) do
    data, response = Aspera::Rest::OpenApi::Request.new(operation, [[parameter, file.path]]).call(client)
    [data, response.code]
  end

  it 'gives the error of a server that refuses the request before it reads the body, also several times with the same client' do
    serve do |connection, head|
      received.push(head)
      connection.write(answer('401 Unauthorized', '{"message": "wrong key"}'))
      # The connection stays open: the client must not use it again
      connection.read(1)
    end
    2.times { expect(upload).to(eq([{'message' => 'wrong key'}, '401'])) }
    expect(received.pop).to(match(/^expect: 100-continue\r$/i).and(match(/^connection: close\r$/i)))
  end

  it 'sends the body once the server accepts it' do
    serve do |connection, head|
      connection.write("HTTP/1.1 100 Continue\r\n\r\n")
      read_body(connection, head)
      connection.write(answer('200 OK'))
    end
    expect(upload).to(eq([{}, '200']))
    expect(received.pop.last).to(eq(size))
  end

  it 'sends the body after a delay to a server that ignores the header, or that is late' do
    stub_const('Aspera::Rest::ExpectContinue::TIMEOUT', 0.1)
    late = ''
    serve do |connection, head|
      sleep(0.2) unless late.empty?
      connection.write(late)
      read_body(connection, head)
      connection.write(answer('200 OK'))
    end
    expect(upload).to(eq([{}, '200']))
    late = "HTTP/1.1 100 Continue\r\n\r\n"
    expect(upload).to(eq([{}, '200']))
    expect([received.pop.last, received.pop.last]).to(eq([size, size]))
  end

  it 'sends the request again without the header to a server that does not know it' do
    serve do |connection, head|
      next connection.write(answer('417 Expectation Failed')) if head.match?(/^expect:/i)
      read_body(connection, head)
      connection.write(answer('200 OK'))
    end
    expect(upload).to(eq([{}, '200']))
    expect(received.pop.last).to(eq(size))
    expect(received).to(be_empty)
  end

  it 'does not use it for a small file' do
    file.truncate(1000)
    serve do |connection, head|
      read_body(connection, head)
      connection.write(answer('200 OK'))
    end
    expect(upload).to(eq([{}, '200']))
    expect(received.pop.first).not_to(match(/^(expect|connection: close)/i))
  end

  describe 'with TLS 1.3' do
    let(:server) do
      key = OpenSSL::PKey::RSA.new(2048)
      certificate = OpenSSL::X509::Certificate.new
      certificate.version = 2
      certificate.serial = 1
      certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse('/CN=localhost')
      certificate.public_key = key.public_key
      certificate.not_before = Time.now - 60
      certificate.not_after = Time.now + 3600
      certificate.sign(key, 'SHA256')
      context = OpenSSL::SSL::SSLContext.new
      context.add_certificate(certificate, key)
      OpenSSL::SSL::SSLServer.new(tcp, context)
    end
    let(:client) { Aspera::Rest::Client.new(base_url: "https://127.0.0.1:#{tcp.addr[1]}", session: {read_timeout: 10, tls: {insecure: true}}) }

    it 'does not take the session tickets of the server for an answer' do
      stub_const('Aspera::Rest::ExpectContinue::TIMEOUT', 0.1)
      serve do |connection, head|
        read_body(connection, head)
        connection.write(answer('200 OK'))
      end
      expect(upload).to(eq([{}, '200']))
      expect(received.pop.last).to(eq(size))
    end

    it 'gives the error of a server that refuses the request' do
      serve { |connection, _| connection.write(answer('413 Content Too Large', '{"message": "too large"}')) }
      expect(upload).to(eq([{'message' => 'too large'}, '413']))
    end
  end
end
