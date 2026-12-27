# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests for the steps of `TransferAgent#start`: destination by kind of server, paths, final form of the transfer spec, order of the checks,
# and independence of several transfers started with the same service.
# The agent is doubled: no real transfer is started.

require_relative '../../../cli/parser'
require_relative '../../../cli/context'
require_relative '../../../cli/security'
require_relative '../transfer_agent'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Xfer::TransferAgent) do
      # Transfer specs given to the agent
      let(:started) { [] }
      let(:agent) do
        double('Agent', local_files?: false, wait_for_completion: Transfer::Result.success).tap do |instance|
          allow(instance).to(receive(:start_transfer)) { |spec, **| started.push(spec) }
        end
      end
      let(:security) { Security.instance }

      after { security.reset }

      # @param argv [Array<String>] Command line
      # @return [TransferAgent] Service with real options, whose agent is created from option `transfer`
      def new_service(*argv)
        context = Context.new
        context.options = Parser.new('test', argv)
        # Declared by the config plugin
        context.options.declare(:notify, schema: Aspera::Schema::Registry::NOTIFY_OPTIONS)
        # Declared by the runner
        context.options.declare(:dry_run, description: 'Dry run', allowed: Option::Type::BOOLEAN, default: false)
        context.http_config = instance_double('Aspera::Cli::Http', trusted_cert_locations: [])
        described_class.new(context).tap { |ta| allow(ta).to(receive(:base_agent_options).and_return({})) }
      end

      # @return [TransferAgent] Service with the doubled agent
      def service(*argv) = new_service(*argv).tap { |ta| ta.agent_instance = agent }

      # @return [Hash] Transfer spec of a server without token (e.g. plugin `server`)
      def plain(direction, **params) = {'direction' => direction, 'remote_host' => 'host.example.com', 'remote_user' => 'xfer'}.merge(params.transform_keys(&:to_s))

      # @return [Hash] Transfer spec with a token, given by `upload_setup` or `download_setup`
      def gen3(direction, **) = plain(direction, token: '<TOKEN>', destination_root: '/server', **)

      # @return [Hash] Transfer spec of an access key
      def gen4(direction, **) = plain(direction, token: '<TOKEN>', tags: {'aspera' => {'node' => {'access_key' => '<ACCESS_KEY>', 'file_id' => '12'}}}, **)

      # @return [Hash] Transfer spec given to the agent
      def final_spec(service, transfer_spec, **)
        service.start(transfer_spec, direction: transfer_spec['direction'], **)
        started.last
      end

      describe 'destination' do
        it 'is the folder of the user for an upload without token, default: /' do
          expect(final_spec(service('file'), plain('send'))['destination_root']).to(eq('/'))
          expect(final_spec(service('--to-folder=/dest', 'file'), plain('send'))['destination_root']).to(eq('/dest'))
        end

        it 'is the one of the server for an upload with a token: the folder of the user is in the request to the server' do
          expect(final_spec(service('--to-folder=/dest', '--ts.destination_root=/ts', 'file'), gen3('send'))['destination_root']).to(eq('/server'))
        end

        it 'is the one of option ts only for an upload to an access key, unless it gives an identifier' do
          expect(final_spec(service('--to-folder=/dest', 'file'), gen4('send'))).not_to(have_key('destination_root'))
          expect(final_spec(service('--ts.destination_root=/ts', 'file'), gen4('send'))['destination_root']).to(eq('/ts'))
          result = final_spec(service('--ts.destination_root=/ts', '--ts.destination_root_id=34', 'file'), gen4('send'))
          expect(result).to(include('destination_root_id' => '34'))
          expect(result).not_to(have_key('destination_root'))
        end

        it 'is the folder of the user for a download, default: current folder, whatever the server' do
          [plain('receive', paths: []), gen3('receive', paths: []), gen4('receive', paths: [])].each do |transfer_spec|
            expect(final_spec(service, transfer_spec.dup)['destination_root']).to(eq('.'))
            expect(final_spec(service('--to-folder=/dest'), transfer_spec.dup)['destination_root']).to(eq('/dest'))
            # Option ts has priority
            expect(final_spec(service('--to-folder=/dest', '--ts.destination_root=/ts'), transfer_spec.dup)['destination_root']).to(eq('/ts'))
          end
        end
      end

      describe 'paths' do
        it 'are those of the command, else of the server for a download, else of the user' do
          command = [{'source' => 'command'}]
          server = [{'source' => 'server'}]
          user = [{'source' => 'user'}]
          %w[send receive].each { |direction| expect(final_spec(service('user'), plain(direction, paths: server), paths: command)['paths']).to(eq(command)) }
          expect(final_spec(service('user'), plain('receive', paths: server))['paths']).to(eq(server))
          expect(final_spec(service('user'), plain('receive'))['paths']).to(eq(user))
          expect(final_spec(service('user'), plain('send', paths: server))['paths']).to(eq(user))
        end

        it 'are absent if the list of files is an argument of ascp' do
          ta = service('--sources=@ts', '--transfer=@json:{"agent":"direct","ascp_args":["--file-list","list.txt"]}')
          expect(final_spec(ta, plain('send', paths: [{'source' => 'server'}]))).not_to(have_key('paths'))
        end
      end

      describe 'final transfer spec' do
        it 'has the values of option ts, in the form expected by the agents, without those that it removes' do
          allow(Log.log).to(receive(:warn))
          ta = service('--ts=@json:{"target_rate":"10M","exclude_newer_than":-30,"remove_empty_source_dir":true,"sshfp":null,"tags":{"mine":1,"other":{"a":null}}}', 'file')
          result = final_spec(ta, gen4('send', sshfp: 'fp', target_rate_kbps: 5, tags: {'other' => {'a' => 1, 'b' => 2}}))
          expect(result).to(include('target_rate_kbps' => 10_000, 'exclude_newer_than' => '-30', 'remove_empty_source_directory' => true, 'create_dir' => true))
          expect(result.keys).not_to(include('sshfp', 'target_rate', 'remove_empty_source_dir'))
          expect(result['tags']).to(eq({'mine' => 1, 'other' => {'b' => 2}}))
        end

        it 'has the password of a protected content, asked to the user if not given' do
          ta = service('file')
          password = SecureRandom.hex(8)
          expect(ta.instance_variable_get(:@context).options).to(receive(:prompt_user_input).once.with('content protection password', sensitive: true).and_return(password))
          expect(final_spec(ta, plain('receive', content_protection: 'decrypt'))['content_protection_password']).to(eq(password))
          given = service("--ts.content_protection_password=#{password}", 'file')
          expect(final_spec(given, plain('receive', content_protection: 'decrypt'))['content_protection_password']).to(eq(password))
        end
      end

      it 'refuses a transfer spec without address of the server' do
        expect { service('file').start(plain('send', remote_host: 'N/A'), direction: 'send') }.to(raise_error(RuntimeError, %r{Wrong remote host: N/A}))
      end

      # A command that receives several packages starts a transfer for each one
      describe 'several transfers of the same service' do
        # Option ts with nested values, that agents complete (e.g. identifier of the transfer in the tags), and a value to remove
        let(:option_ts) { '--ts=@json:{"cookie":"mine","tags":{"aspera":{"mine":"1"},"other":{"a":null}}}' }
        let(:servers) do
          {
            plain: plain('send'),
            gen3:  gen3('send'),
            gen4:  gen4('send'),
            from:  plain('receive', paths: [{'source' => 'server'}]),
            files: plain('receive', tags: {'other' => {'a' => 1, 'b' => 2}})
          }
        end

        # The agent changes the transfer spec that it receives, also the nested values
        before do
          allow(agent).to(receive(:start_transfer)) do |spec, **|
            started.push(Marshal.load(Marshal.dump(spec)))
            spec['tags']['aspera']['xfer_id'] = SecureRandom.uuid
            spec['paths'].each { |path| path['source'] = "/changed/#{path['source']}" }
            spec['http_fallback'] = 'force'
          end
        end

        [[], ['--ts.destination_root=/ts'], ['--to-folder=/dest'], ['--ts.destination_root=/ts', '--ts.destination_root_id=34'], ['--sources=@ts', '--ts.paths=@json:[{"source":"ts"}]']].each do |argv|
          it "gives to each one the transfer spec that it has alone, with options: #{argv.join(' ')}" do
            copy = ->(name) { Marshal.load(Marshal.dump(servers[name])) }
            alone = servers.keys.to_h { |name| [name, final_spec(service(option_ts, *argv, 'file'), copy.call(name))] }
            servers.keys.product(servers.keys) do |names|
              ta = service(option_ts, *argv, 'file')
              names.each { |name| expect(final_spec(ta, copy.call(name))).to(eq(alone[name]), names.join(', then ')) }
            end
          end
        end

        it 'changes neither option ts, nor the transfer spec of the command, nor its paths' do
          ta = service(option_ts, '--ts.destination_root=/ts', '--ts.destination_root_id=34', '--ts.ssh_port=22', 'file')
          paths = [{'source' => 'command'}]
          values = -> { Marshal.load(Marshal.dump([ta.user_transfer_spec, servers, paths])) }
          initial = values.call
          servers.each_value do |spec|
            final_spec(ta, spec)
            final_spec(ta, spec, paths: paths)
          end
          expect(started.length).to(eq(2 * servers.length))
          expect(values.call).to(eq(initial))
        end

        it 'follows a destination set by the command before each transfer' do
          ta = service(option_ts, '--to-folder=/dest')
          folders = %w[/dest/p1 /dest/p2].map do |folder|
            ta.user_transfer_spec['destination_root'] = folder
            final_spec(ta, plain('receive', paths: []))['destination_root']
          end
          expect(folders).to(eq(%w[/dest/p1 /dest/p2]))
        end
      end

      it 'reads the parameters of the agent once for a transfer' do
        ta = service('file')
        expect(ta).to(receive(:transfer_options).once.and_call_original)
        ta.start(plain('send'), direction: 'send')
      end

      # A check that comes after the creation of the agent, or after the start, does not protect what the agent did
      describe 'order of the checks' do
        let(:credentials) { Aspera::Plugins::Xfer::Commands::TransferCredentials }
        let(:events) { [] }
        let(:folder) { Dir.mktmpdir('transfer_agent_start_spec') }
        let(:file) { File.join(folder, 'file.txt').tap { |path| File.write(path, 'x') } }

        before do
          security.options = {'level' => 'medium', 'allowed_paths' => [folder], 'writable_paths' => [folder]}
          %i[check_transfer_host check_agent_url check_egress].each { |name| record(credentials, name) }
          %i[readable_path writable_path].each { |name| record(security, name) }
          allow(agent).to(receive(:local_files?).and_return(true))
          allow(agent).to(receive(:start_transfer)) { events.push(:start_transfer) }
          allow(Aspera::Agent::Factory.instance).to(receive(:create)) { events.push(:create_agent) && agent }
        end

        after { FileUtils.rm_rf(folder) }

        # Record the calls of a method, which is called
        def record(object, name)
          allow(object).to(receive(name).and_wrap_original) do |method, *args, **kwargs|
            events.push(name)
            method.call(*args, **kwargs)
          end
        end

        it 'checks the host, creates the agent, checks its URL and the local files, then what is sent, before the start' do
          new_service(file).start(plain('send'), direction: 'send')
          expect(events).to(eq(%i[check_transfer_host create_agent check_agent_url readable_path check_egress start_transfer]))
        end

        it 'checks the written folder of a download before the start' do
          new_service("--to-folder=#{folder}", 'file').start(plain('receive'), direction: 'receive')
          expect(events).to(eq(%i[check_transfer_host create_agent check_agent_url writable_path check_egress start_transfer]))
        end

        it 'does not create the agent if the host is refused' do
          ta = new_service('--ts.remote_host=other.example.com', file)
          expect { ta.start(plain('send', token: SecureRandom.hex(8)), direction: 'send') }.to(raise_error(BadArgument, /option ts: remote_host/))
          expect(events).to(eq(%i[check_transfer_host]))
        end

        it 'does not start the transfer if a local file is refused' do
          expect { new_service('/other/file').start(plain('send'), direction: 'send') }.to(raise_error(BadArgument, /no such file/))
          expect(events).to(eq(%i[check_transfer_host create_agent check_agent_url readable_path]))
        end

        it 'does not create the agent in a dry run of an upload, creates it for a download to check the written folder' do
          expect(new_service('--dry-run=yes', file).start(plain('send'), direction: 'send')).to(be_a(Transfer::Result::DryRun))
          expect(events).to(eq(%i[check_transfer_host]))
          events.clear
          expect(new_service('--dry-run=yes', "--to-folder=#{folder}", 'file').start(plain('receive'), direction: 'receive')).to(be_a(Transfer::Result::DryRun))
          expect(events).to(eq(%i[check_transfer_host create_agent writable_path]))
        end
      end
    end
  end
end
