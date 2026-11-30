# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require 'aspera/ssh'
require 'logger'

# Logger given to Net::SSH
RSpec.describe(Aspera::Ssh) do
  let(:logger) { described_class.new('host.example.com', 'xfer', {}).instance_variable_get(:@ssh_options)[:logger] }
  let(:public_key_error) { "could not load public key file `/h/.ssh/id_ed25519-cert.pub': Net::SSH::Exception (not valid)" }

  before { allow(Aspera::Log.log).to(receive(:add)) }

  it 'logs an unreadable public key file as a warning' do
    logger.add(Logger::ERROR, nil, 'net.ssh') { public_key_error }
    expect(Aspera::Log.log).to(have_received(:add).with(Logger::WARN, public_key_error, 'net.ssh'))
  end

  it 'keeps other errors as errors' do
    logger.add(Logger::ERROR, nil, 'net.ssh') { 'could not connect to ssh-agent' }
    expect(Aspera::Log.log).to(have_received(:add).with(Logger::ERROR, 'could not connect to ssh-agent', 'net.ssh'))
  end

  it 'does not change a logger given by the user' do
    given = Logger.new(nil)
    expect(described_class.new('host.example.com', 'xfer', logger: given).instance_variable_get(:@ssh_options)[:logger]).to(be(given))
  end
end
