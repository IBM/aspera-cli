# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require 'socket'
require_relative '../commands'

# Detection of an SSH server: banner read with a timeout, connection always closed
RSpec.describe(Aspera::Plugins::Server::Commands) do
  let(:tcp_server) { TCPServer.new('127.0.0.1', 0) }
  let(:port) { tcp_server.addr[1] }

  after { tcp_server.close }

  # Accept one connection, run the block with it
  def serve
    Thread.new do
      client = tcp_server.accept
      yield(client)
    end
  end

  it 'detects the version from the SSH banner and closes the connection' do
    thread = serve do |client|
      client.gets
      client.puts('SSH-2.0-OpenSSH_9.0')
      # EOF read when the detection closes its socket
      client.read
    end
    result = described_class.detect("ssh://127.0.0.1:#{port}")
    expect(result).to(eq(version: 'OpenSSH_9.0', url: "ssh://127.0.0.1:#{port}"))
    expect(thread.join(5)).not_to(be_nil)
  end

  it 'fails when the server does not answer, within the timeout' do
    stub_const('Aspera::Plugins::Server::Commands::DETECT_TIMEOUT_SEC', 0.3)
    thread = serve(&:read)
    started = Time.now
    expect { described_class.detect("ssh://127.0.0.1:#{port}") }.to(raise_error(Timeout::Error, /no SSH banner/))
    expect(Time.now - started).to(be < 3)
    # connection closed by the detection
    expect(thread.join(5)).not_to(be_nil)
  end
end
