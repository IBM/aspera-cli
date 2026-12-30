# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/rest/client'
require_relative '../../lib/aspera/rest/network_error'
require 'socket'

RSpec.describe(Aspera::Rest::NetworkError) do
  # @return [Exception] Error of a GET
  def error_of(url)
    Aspera::Rest::Client.new(base_url: url, session: {open_timeout: 5, read_timeout: 5}).read('x')
  rescue *described_class::ALL => e
    e
  end

  # Server that reads the request, or not, then closes the connection
  # @yieldparam client [TCPSocket] Connection
  # @return [Integer] Port
  def with_server
    server = TCPServer.new('127.0.0.1', 0)
    thread = Thread.new do
      loop do
        client = server.accept
        yield(client)
        client.close
      end
    rescue IOError, SystemCallError
      nil
    end
    @closing = -> { server.close && thread.join(5) }
    server.addr[1]
  end

  after { @closing&.call }

  it 'tells that a request was not sent when the connection is refused' do
    port = TCPServer.open('127.0.0.1', 0) { |server| server.addr[1] }
    error = error_of("http://127.0.0.1:#{port}")
    expect(error).to(be_a(Errno::ECONNREFUSED))
    expect(described_class.maybe_sent?(error)).to(be(false))
  end

  # The class of the error depends on the system and on the Ruby engine: `SSLError` or `ECONNRESET`
  {
    'is not TLS'                    => ->(client) { client.write("not TLS\r\n") },
    'closes the connection'         => ->(_client) {},
    'closes after the first message' => ->(client) { client.readpartial(2000) }
  }.each do |title, answer|
    it "tells that a request was not sent when the TLS session is not opened: the server #{title}" do
      port = with_server(&answer)
      error = error_of("https://127.0.0.1:#{port}")
      expect(error).to(be_a(OpenSSL::SSL::SSLError).or(be_a(SystemCallError)))
      expect(described_class.maybe_sent?(error)).to(be(false))
    end
  end

  it 'tells that a request may have been executed when there is no answer' do
    port = with_server { |client| client.readpartial(1000) }
    expect(described_class.maybe_sent?(error_of("http://127.0.0.1:#{port}"))).to(be(true))
    expect(described_class.maybe_sent?(Net::ReadTimeout.new)).to(be(true))
  end

  it 'has the errors of the connection in those of a call' do
    expect(described_class::CONNECTION).to(all(satisfy { |type| described_class::ALL.any? { |parent| type <= parent } }))
  end
end
