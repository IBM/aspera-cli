# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests for TransferAgent#start: the restrictions on written files (option `security`, `writable_paths`) and on read files (`allowed_paths`)
# apply to the destination folder and to the sources of the user only when the transfer agent works on the local system.
# The agent_instance is doubled; no real transfer is started.

require_relative '../../../hash_ext'
require_relative '../../../persistency_folder'
require_relative '../../../cli/error'
require_relative '../../../cli/security'
require_relative '../transfer_agent'
require_relative '../../../agent/base'
require_relative '../../node/agent'
require 'bundler/setup'
require 'tmpdir'
# Message of the error when the agent transferd cannot be loaded (optional gem grpc not installed), else nil
TRANSFERD_AGENT_UNAVAILABLE =
  begin
    require_relative '../../transferd/agent'
    nil
  rescue Aspera::BundleRegistry::Unavailable => e
    e.message
  end

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Xfer::TransferAgent) do
      let(:tmpdir) { Dir.mktmpdir('transfer_agent_destination_spec') }
      let(:security) { Security.instance }
      # Transfer spec given to the agent
      let(:started) { [] }

      after do
        security.reset
        FileUtils.rm_rf(tmpdir)
      end

      # @param local     [Boolean]     Value of `local_files?` of the agent
      # @param to_folder [String]      Destination folder (option `to_folder`)
      # @param sources   [Array<Hash>] Paths of the user
      # @param ts        [Hash]        Option `ts`
      # @return [TransferAgent] with a doubled agent, in asynchronous mode (no wait for completion)
      def transfer_agent(local:, to_folder:, sources: [{'source' => '/src/file.txt'}], ts: {})
        ta = described_class.allocate
        ta.instance_variable_set(:@user_transfer_spec, ts)
        ta.instance_variable_set(:@transfer_paths, sources)
        ta.instance_variable_set(:@notification_cb, nil)
        ta.instance_variable_set(:@httpgw_url_lambda, nil)
        options = double('Options', option_declared?: false)
        allow(options).to(receive(:get_option).and_return(nil))
        allow(options).to(receive(:get_option).with(:to_folder).and_return(to_folder))
        allow(options).to(receive(:get_option).with(:transfer_info).and_return({}))
        allow(options).to(receive(:get_option).with(:transfer).and_return({'agent' => 'httpgw', 'asynchronous' => true}))
        ta.instance_variable_set(:@context, double('Context', persistency: Aspera::PersistencyFolder.new(tmpdir), main_folder: tmpdir, options: options))
        agent = double('Agent', local_files?: local, last_job_id: 'job', in_process?: true, transfer_id: 'job', async_params: {})
        allow(agent).to(receive(:start_transfer)) { |spec, **| started.push(spec) }
        # The agent is a double: its name is the one of the option
        allow(Aspera::Agent::Factory.instance).to(receive(:agent_name).with(agent).and_return(:httpgw))
        ta.agent_instance = agent
        ta
      end

      # @return [Hash] Transfer spec that receives files
      def receive_spec
        {'direction' => 'receive', 'remote_host' => 'host.example.com', 'remote_user' => 'xfer', 'paths' => [{'source' => '/file.txt'}]}
      end

      # @return [Hash] Transfer spec that sends files
      def send_spec
        {'direction' => 'send', 'remote_host' => 'host.example.com', 'remote_user' => 'xfer'}
      end

      it 'tells that agents work on the local system, except agent node and a remote daemon of transferd' do
        expect(Agent::Base.allocate.local_files?).to(be(true))
        expect(Aspera::Plugins::Node::Agent.allocate.local_files?).to(be(false))
        skip(TRANSFERD_AGENT_UNAVAILABLE) unless TRANSFERD_AGENT_UNAVAILABLE.nil?
        transferd = Aspera::Plugins::Transferd::Agent.allocate
        transferd.instance_variable_set(:@local, false)
        expect(transferd.local_files?).to(be(false))
        transferd.instance_variable_set(:@local, true)
        expect(transferd.local_files?).to(be(true))
      end

      it 'sends any local file at level low' do
        transfer_agent(local: true, to_folder: nil).start(send_spec, direction: 'send')
        expect(started.first['paths']).to(eq([{'source' => '/src/file.txt'}]))
      end

      context 'with security level medium' do
        let(:allowed) { File.join(tmpdir, 'allowed') }
        let(:file) { File.join(allowed, 'file.txt') }

        before do
          FileUtils.mkdir_p(allowed)
          File.write(file, 'x')
          File.write(File.join(tmpdir, 'other.txt'), 'x')
          security.options = {'level' => 'medium', 'allowed_paths' => [allowed]}
        end

        it 'refuses a local source that is not in allowed paths' do
          sources = [{'source' => file}, {'source' => File.join(tmpdir, 'other.txt')}]
          expect { transfer_agent(local: true, to_folder: nil, sources: sources).start(send_spec, direction: 'send') }.to(raise_error(BadArgument, /no such file in security.allowed_paths/))
          expect(started).to(be_empty)
        end

        it 'refuses a link in allowed paths to a file outside' do
          File.symlink(File.join(tmpdir, 'other.txt'), File.join(allowed, 'link.txt'))
          expect { transfer_agent(local: true, to_folder: nil, sources: [{'source' => File.join(allowed, 'link.txt')}]).start(send_spec, direction: 'send') }
            .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
        end

        it 'sends a source in allowed paths, path unchanged, and a faux file' do
          sources = [{'source' => file, 'destination' => 'renamed.txt'}, {'source' => 'faux:///big.bin?10m'}]
          transfer_agent(local: true, to_folder: nil, sources: sources).start(send_spec, direction: 'send')
          expect(started.first['paths']).to(eq(sources))
        end

        it 'checks a source relative to source_root of option ts' do
          transfer_agent(local: true, to_folder: nil, sources: [{'source' => 'file.txt'}], ts: {'source_root' => allowed}).start(send_spec, direction: 'send')
          expect(started.first['paths']).to(eq([{'source' => 'file.txt'}]))
          expect { transfer_agent(local: true, to_folder: nil, sources: [{'source' => 'other.txt'}], ts: {'source_root' => tmpdir}).start(send_spec, direction: 'send') }
            .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
        end

        it 'does not check the sources on a remote system, nor the paths set by the command' do
          outside = [{'source' => File.join(tmpdir, 'other.txt')}]
          transfer_agent(local: false, to_folder: nil, sources: outside).start(send_spec, direction: 'send')
          transfer_agent(local: true, to_folder: nil).start(send_spec, direction: 'send', paths: outside)
          expect(started.map { |spec| spec['paths'] }).to(eq([outside, outside]))
        end
      end

      it 'gives the destination as is at level low' do
        transfer_agent(local: true, to_folder: 'relative/folder').start(receive_spec, direction: 'receive')
        expect(started.first['destination_root']).to(eq('relative/folder'))
      end

      context 'with security level high' do
        before { security.lock('in test', default: :high) }

        it 'refuses a local destination that is not in writable paths' do
          expect { transfer_agent(local: true, to_folder: tmpdir).start(receive_spec, direction: 'receive') }.to(raise_error(BadArgument, /writing is refused by security level high/))
          expect(started).to(be_empty)
        end

        it 'accepts a local destination in writable paths, and gives its real path' do
          security.reset
          security.options = {'level' => 'high', 'writable_paths' => [tmpdir]}
          transfer_agent(local: true, to_folder: File.join(tmpdir, 'new')).start(receive_spec, direction: 'receive')
          expect(started.first['destination_root']).to(eq(File.join(File.realpath(tmpdir), 'new')))
        end

        it 'does not check a destination on a remote system' do
          transfer_agent(local: false, to_folder: '/Upload').start(receive_spec, direction: 'receive')
          expect(started.first['destination_root']).to(eq('/Upload'))
        end
      end
    end
  end
end
