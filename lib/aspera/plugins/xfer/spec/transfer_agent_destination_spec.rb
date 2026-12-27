# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests for TransferAgent#start: the restrictions on written files (option `security`, `writable_paths`) and on read files (`allowed_paths`)
# apply to the destination folder and to the sources of the user only when the transfer agent works on the local system.
# The agent_instance is doubled; no real transfer is started.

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

      context 'with security level medium and writable paths' do
        let(:allowed) { File.join(tmpdir, 'allowed') }
        let(:writable) { File.join(tmpdir, 'writable') }
        let(:outside) { File.join(tmpdir, 'outside') }
        # Transfer spec of a server that receives files, without paths: those of the user are used
        let(:download_spec) { receive_spec.except('paths') }

        before do
          [allowed, writable, outside].each { |folder| FileUtils.mkdir_p(File.join(folder, 'sub')) }
          [allowed, writable, outside].each { |folder| File.write(File.join(folder, 'sub', 'file.txt'), 'x') }
          security.options = {'level' => 'medium', 'allowed_paths' => [allowed, writable], 'writable_paths' => [writable]}
        end

        it 'refuses the destination of a pair that leads outside of writable paths' do
          [File.join('..', 'outside', 'new.txt'), File.join(outside, 'new.txt')].each do |destination|
            pairs = [{'source' => '/file.txt', 'destination' => destination}]
            expect { transfer_agent(local: true, to_folder: writable, sources: pairs).start(download_spec, direction: 'receive') }
              .to(raise_error(BadArgument, /paths: destination: .*not in security.writable_paths/))
            # Same for the pairs given by the server
            expect { transfer_agent(local: true, to_folder: writable).start(download_spec.merge('paths' => pairs), direction: 'receive') }
              .to(raise_error(BadArgument, /paths: destination: .*not in security.writable_paths/))
          end
          expect(started).to(be_empty)
        end

        it 'refuses the destination of a pair through a link that leads outside of writable paths' do
          File.symlink(outside, File.join(writable, 'link'))
          pairs = [{'source' => '/file.txt', 'destination' => File.join('link', 'new.txt')}]
          expect { transfer_agent(local: true, to_folder: writable, sources: pairs).start(download_spec, direction: 'receive') }
            .to(raise_error(BadArgument, /paths: destination: .*not in security.writable_paths/))
        end

        it 'accepts the destination of a pair in writable paths, unchanged, and does not check it on a remote system' do
          pairs = [{'source' => '/file.txt', 'destination' => File.join('sub', 'new.txt')}]
          transfer_agent(local: true, to_folder: writable, sources: pairs).start(download_spec, direction: 'receive')
          outside_pairs = [{'source' => '/file.txt', 'destination' => File.join('..', 'new.txt')}]
          transfer_agent(local: false, to_folder: '/Upload', sources: outside_pairs).start(download_spec, direction: 'receive')
          expect(started.map { |spec| spec['paths'] }).to(eq([pairs, outside_pairs]))
        end

        it 'refuses a download that creates the links of the server on the local system' do
          %w[copy copy+force].each do |policy|
            expect { transfer_agent(local: true, to_folder: writable, ts: {'symlink_policy' => policy}).start(receive_spec, direction: 'receive') }
              .to(raise_error(BadArgument, /ts: symlink_policy: #{Regexp.escape(policy)}.*disabled by security level medium/))
          end
          transfer_agent(local: true, to_folder: writable, ts: {'symlink_policy' => 'follow'}).start(receive_spec, direction: 'receive')
          transfer_agent(local: false, to_folder: '/Upload', ts: {'symlink_policy' => 'copy'}).start(receive_spec, direction: 'receive')
          expect(started.length).to(eq(2))
        end

        # Parameters of an upload that remove or move the sources
        {
          'remove_after_transfer'         => true,
          'delete_source'                 => true,
          'remove_empty_directories'      => true,
          'remove_empty_source_dir'       => true,
          'remove_empty_source_directory' => true,
          'remove_skipped'                => true,
          'move_after_transfer'           => :writable
        }.each do |name, value|
          it "refuses #{name} for a source that is not in writable paths" do
            ts = {name => value.eql?(:writable) ? writable : value}
            expect { transfer_agent(local: true, to_folder: nil, sources: [{'source' => File.join(allowed, 'sub', 'file.txt')}], ts: ts).start(send_spec, direction: 'send') }
              .to(raise_error(BadArgument, /ts: #{name}: .*not in security.writable_paths/))
            expect(started).to(be_empty)
            transfer_agent(local: true, to_folder: nil, sources: [{'source' => File.join(writable, 'sub', 'file.txt')}], ts: ts).start(send_spec, direction: 'send')
            expect(started.length).to(eq(1))
          end
        end

        it 'refuses to move the sources to a folder that is not in writable paths, also for the paths set by the command' do
          ts = {'move_after_transfer' => outside}
          expect { transfer_agent(local: true, to_folder: nil, sources: [{'source' => File.join(writable, 'sub', 'file.txt')}], ts: ts).start(send_spec, direction: 'send') }
            .to(raise_error(BadArgument, /ts: move_after_transfer: .*not in security.writable_paths/))
          expect { transfer_agent(local: true, to_folder: nil, ts: ts).start(send_spec, direction: 'send', paths: [{'source' => 'faux:///file?1k'}]) }
            .to(raise_error(BadArgument, /ts: move_after_transfer: .*not in security.writable_paths/))
        end

        it 'does not check the removal of sources that are not set, on a remote system, nor at level low' do
          sources = [{'source' => File.join(allowed, 'sub', 'file.txt')}]
          transfer_agent(local: true, to_folder: nil, sources: sources, ts: {'remove_after_transfer' => false}).start(send_spec, direction: 'send')
          transfer_agent(local: false, to_folder: nil, sources: sources, ts: {'remove_after_transfer' => true}).start(send_spec, direction: 'send')
          security.reset
          transfer_agent(local: true, to_folder: nil, sources: sources, ts: {'remove_after_transfer' => true}).start(send_spec, direction: 'send')
          expect(started.length).to(eq(3))
        end

        it 'refuses a folder source with a link that leads outside of allowed paths, unless links are not followed' do
          File.symlink(File.join(outside, 'sub'), File.join(allowed, 'sub', 'link'))
          sources = [{'source' => allowed}]
          expect { transfer_agent(local: true, to_folder: nil, sources: sources).start(send_spec, direction: 'send') }
            .to(raise_error(BadArgument, /source: .*link.*no such file in security.allowed_paths/))
          expect { transfer_agent(local: true, to_folder: nil, sources: sources, ts: {'symlink_policy' => 'follow'}).start(send_spec, direction: 'send') }
            .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
          %w[copy copy+force skip].each do |policy|
            transfer_agent(local: true, to_folder: nil, sources: sources, ts: {'symlink_policy' => policy}).start(send_spec, direction: 'send')
          end
          expect(started.length).to(eq(3))
        end

        it 'follows a link of a folder source inside allowed paths, also to a folder that has a link outside' do
          FileUtils.mkdir_p(File.join(writable, 'deep'))
          File.symlink(File.join(writable, 'deep'), File.join(allowed, 'sub', 'inside'))
          File.symlink(allowed, File.join(writable, 'deep', 'loop'))
          transfer_agent(local: true, to_folder: nil, sources: [{'source' => allowed}]).start(send_spec, direction: 'send')
          expect(started.length).to(eq(1))
          File.symlink(File.join(outside, 'sub', 'file.txt'), File.join(writable, 'deep', 'out.txt'))
          expect { transfer_agent(local: true, to_folder: nil, sources: [{'source' => allowed}]).start(send_spec, direction: 'send') }
            .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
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
