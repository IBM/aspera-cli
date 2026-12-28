# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# cspell:ignore d’accès spécifié valide cifi
# Execution of a command over SSH: `capture` (outputs and exit status, whatever the status) and `execute` (standard output, error if the status is not 0),
# with a fake session of `Net::SSH`.

require_relative '../lib/aspera/ssh'
require 'net/ssh'
require 'securerandom'

RSpec.describe(Aspera::Ssh) do
  # Exit status of the command, as read by the client from the request `exit-status`
  exit_status = Struct.new(:read_long)

  # Fake channel: executes the command by giving the outputs and the exit status of the example
  let(:channel) do
    answer = self.answer
    Class.new do
      attr_reader :command, :input

      define_method(:on_data) { |&block| @on_data = block }
      define_method(:on_extended_data) { |&block| @on_extended_data = block }
      define_method(:on_request) { |_name, &block| @on_exit = block }
      define_method(:send_data) { |data| @input = data }
      define_method(:exec) do |command, &block|
        @command = command
        block.call(self, answer[:executed])
        @on_data.call(self, answer[:stdout])
        @on_extended_data.call(self, 1, answer[:stderr])
        @on_exit.call(self, exit_status.new(answer[:status]))
      end
    end.new
  end

  let(:session) { instance_double(Net::SSH::Connection::Session, loop: nil) }
  let(:ssh) { described_class.new('host.example.com', 'xfer', {}) }
  let(:answer) { {executed: true, stdout: "out\n", stderr: '', status: 0} }

  before do
    allow(session).to(receive(:open_channel)) { |&block| block.call(channel) }
    allow(Net::SSH).to(receive(:start).with('host.example.com', 'xfer', hash_including(use_agent: false))).and_yield(session)
  end

  describe 'callback before anything is sent' do
    it 'gets the real host, the credentials, the key that signs, and what is sent' do
      require 'tempfile'
      key_file = Tempfile.new('key').tap { |file| file.write("key text\n") }.tap(&:close)
      sent = nil
      Aspera::Rest::Parameters.instance.egress_cb = ->(**parts) { sent = parts }
      password = SecureRandom.hex(8)
      described_class.new('host.example.com', 'xfer', {password: password, keys: [key_file.path, '/no/such/file'], key_data: ['other key'], host_name: 'real.example.com'}).capture('ls', input: 'text')
      expect(sent).to(eq(host: 'real.example.com', auth: {username: 'xfer', password: password, private_key: ['key text', 'other key']}, body: %w[ls text]))
    end

    it 'prevents the connection if it raises an exception' do
      Aspera::Rest::Parameters.instance.egress_cb = ->(**) { raise 'refused' }
      expect { ssh.capture('ls') }.to(raise_error('refused'))
      expect(Net::SSH).not_to(have_received(:start))
    end
  end

  describe '#capture' do
    context 'with a command that fails' do
      let(:answer) { {executed: true, stdout: "partial\n", stderr: "denied\n", status: 3} }

      it 'gives the standard output, the error output and the exit status, without error' do
        expect(ssh.capture('ls /x')).to(eq(["partial\n", "denied\n", 3]))
        expect(channel.command).to(eq('ls /x'))
      end
    end

    context 'with Windows-1252 stderr from a Windows host' do
      let(:answer) { {executed: true, stdout: '', stderr: "Le chemin d\x92acc\xE8s sp\xE9cifi\xE9 n\x92est pas valide.\n".b, status: 1} }

      it 'converts stderr to valid UTF-8' do
        _, error, = ssh.capture('dir')
        expect(error).to(eq("Le chemin d’accès spécifié n’est pas valide.\n"))
        expect(error).to(be_valid_encoding)
      end
    end

    it 'sends the input of the command' do
      expect(ssh.capture('cat', input: 'data')).to(eq(["out\n", '', 0]))
      expect(channel.input).to(eq('data'))
    end

    context 'with a command that cannot be executed' do
      let(:answer) { {executed: false} }

      it 'raises an error' do
        expect { ssh.capture('ls') }.to(raise_error(Aspera::Ssh::Error, 'could not execute command: ls'))
      end
    end
  end

  describe '#execute' do
    it 'gives the standard output of a command that succeeds' do
      expect(ssh.execute('ls')).to(eq("out\n"))
    end

    context 'with a command that fails' do
      let(:answer) { {executed: true, stdout: '', stderr: "denied\n", status: 3} }

      it 'raises an error with the exit status and the error output' do
        expect { ssh.execute('ls /x') }.to(raise_error(Aspera::Ssh::Error, 'ls /x: exit 3, denied'))
      end
    end
  end
end
