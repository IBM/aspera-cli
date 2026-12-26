# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Direct::Agent: management commands read from file `send_<PID>` of the configuration folder.
# `ascp` is not started.

require_relative '../agent'
require 'bundler/setup'
require 'tmpdir'

RSpec.describe(Aspera::Plugins::Direct::Agent) do
  let(:folder) { Dir.mktmpdir }
  let(:agent) { described_class.new(config_dir: folder) }
  let(:command_file) { File.join(folder, "send_#{::Process.pid}") }
  let(:sent) { [] }
  let(:warnings) { [] }
  let(:posix) { !Aspera::Environment.instance.os.eql?(Aspera::Environment::OS_WINDOWS) }

  before do
    allow(agent).to(receive(:send_command)) { |data| sent.push(data) }
    allow(Aspera::Log.log).to(receive(:warn)) { |message = nil, &block| warnings.push(block ? block.call : message) }
  end

  after { FileUtils.rm_rf(folder) }

  def process = agent.send(:process_command_file)

  # @param mode [Integer] Permissions of the file
  def write_command(mode: 0o600)
    File.write(command_file, '{"type":"RATE","rate":300000}')
    File.chmod(mode, command_file)
  end

  it 'sends the command once, and deletes the file' do
    write_command
    2.times { process }
    expect(sent).to(eq([{'type' => 'RATE', 'rate' => 300_000}]))
    expect(File.exist?(command_file)).to(be(false))
  end

  it 'accepts the default permissions of systems where each user has its own group' do
    write_command(mode: 0o664)
    process
    expect(sent.length).to(eq(1))
  end

  it 'deletes a file that is not JSON, without error' do
    File.write(command_file, 'RATE')
    allow(Aspera::Log.log).to(receive(:error))
    process
    expect(sent).to(be_empty)
    expect(File.exist?(command_file)).to(be(false))
  end

  it 'ignores a file that any user can write, with a single warning' do
    skip('no POSIX mode') unless posix
    write_command(mode: 0o666)
    2.times { process }
    expect(sent).to(be_empty)
    expect(warnings).to(contain_exactly(/ignored.*writable by any user/))
  end

  it 'ignores the file of another user' do
    skip('no POSIX owner') unless posix
    write_command
    owner = File.stat(command_file).uid
    allow(::Process).to(receive(:uid).and_return(owner + 1))
    process
    expect(sent).to(be_empty)
    expect(warnings).to(contain_exactly(/ignored.*owned by another user/))
  end

  it 'sends the command once when several sessions see the file' do
    write_command
    agent
    Array.new(8) { Thread.new { process } }.each(&:join)
    expect(sent.length).to(eq(1))
  end

  it 'does not read the current folder without configuration folder' do
    agent = described_class.new
    allow(agent).to(receive(:send_command)) { |data| sent.push(data) }
    Dir.chdir(folder) do
      write_command
      agent.send(:process_command_file)
    end
    expect(sent).to(be_empty)
    expect(File.exist?(command_file)).to(be(true))
  end
end
