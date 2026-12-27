# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Xfer::TransferAgent option handling: `ts`, `transfer` and `transfer_info`.

require_relative '../../../cli/parser'
require_relative '../../../cli/context'
require_relative '../transfer_agent'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Xfer::TransferAgent) do
      # @return [Hash] keywords of `start`: direction of the command, and its local files
      def start_args = {direction: 'send', paths: [{'source' => 'file'}]}

      # @return [TransferAgent] transfer agent with options from the given command line and preset
      # @param configured [Boolean] `true`: the preset is read from the configuration (the operator's), else given by the client
      def build_transfer_agent(argv, preset: nil, configured: false)
        context = Context.new
        context.options = Parser.new('test', argv)
        # Declared by the config plugin
        context.options.declare(:notify, schema: Aspera::Schema::Registry::NOTIFY_OPTIONS)
        # Declared by the runner
        context.options.declare(:dry_run, description: 'Dry run', allowed: Option::Type::BOOLEAN, default: false)
        context.options.add_option_preset(preset, 'test', configured: configured) unless preset.nil?
        # Needed by `agent_instance`, which sets the agent's trusted certificates from the HTTP configuration
        context.http_config = instance_double('Aspera::Cli::Http', trusted_cert_locations: [])
        described_class.new(context)
      end

      describe 'option ts' do
        it 'has defaults' do
          expect(build_transfer_agent([]).user_transfer_spec).to(eq({'create_dir' => true, 'resume_policy' => 'sparse_csum'}))
        end

        it 'overrides defaults and adds parameters' do
          ta = build_transfer_agent(['--ts.resume_policy=none', '--ts.target_rate_kbps=1000'])
          expect(ta.user_transfer_spec).to(eq({'create_dir' => true, 'resume_policy' => 'none', 'target_rate_kbps' => 1000}))
        end

        it 'merges preset and command line' do
          ta = build_transfer_agent(['--ts.target_rate_kbps=1000'], preset: {ts: {'cookie' => 'x', 'target_rate_kbps' => 10}})
          expect(ta.user_transfer_spec).to(include('create_dir' => true, 'cookie' => 'x', 'target_rate_kbps' => 1000))
        end
      end

      describe 'option transfer' do
        it 'is empty by default' do
          expect(build_transfer_agent([]).transfer_options).to(eq({}))
        end

        it 'accepts agent type as String, with parameters' do
          expect(build_transfer_agent(['--transfer=node', '--transfer.url=https://u']).transfer_options).to(eq({'agent' => 'node', 'url' => 'https://u'}))
        end

        it 'accepts agent type as String after parameters' do
          expect(build_transfer_agent(['--transfer.url=https://u', '--transfer=node']).transfer_options).to(eq({'url' => 'https://u', 'agent' => 'node'}))
        end

        it 'merges dotted parameters into a Hash value' do
          ta = build_transfer_agent(['--transfer=@json:{"agent":"node","url":"https://x"}', '--transfer.url=https://y'])
          expect(ta.transfer_options).to(eq({'agent' => 'node', 'url' => 'https://y'}))
        end

        it 'overrides deprecated transfer_info' do
          ta = build_transfer_agent(['--transfer-info.url=https://i', '--transfer-info.username=a', '--transfer.url=https://u'])
          expect(ta.transfer_options).to(eq({'url' => 'https://u', 'username' => 'a'}))
        end
      end

      describe '#sync_agent_options' do
        # base options are built from a fuller context; isolate the forwarding logic added for sync
        def sync_options(argv)
          ta = build_transfer_agent(argv)
          allow(ta).to(receive(:base_agent_options).and_return(progress_default: true))
          ta.sync_agent_options
        end

        it 'forwards the parameters of the default (direct) agent' do
          expect(sync_options(['--transfer=@json:{"quiet":false,"spawn_timeout_sec":5}']))
            .to(eq(quiet: false, spawn_timeout_sec: 5, trusted_certs: [], progress_default: true))
        end

        it 'forwards the parameters of the explicit direct agent' do
          expect(sync_options(['--transfer=@json:{"agent":"direct","quiet":false}']))
            .to(eq(quiet: false, trusted_certs: [], progress_default: true))
        end

        it 'ignores the parameters of another agent (sync always uses direct)' do
          # `url` of node is not forwarded to the direct agent, only the base options and trusted_certs
          expect(sync_options(['--transfer=node', '--transfer.url=https://u']))
            .to(eq(trusted_certs: [], progress_default: true))
        end

        it 'gives base options even without any parameter' do
          expect(sync_options([])).to(eq(trusted_certs: [], progress_default: true))
        end
      end

      describe 'option dry_run' do
        let(:transfer_spec) { {'remote_host' => 'localhost', 'direction' => 'send', 'remote_password' => '<PASSWORD>'} }

        it 'does not start the transfer: the final transfer spec is the result' do
          ta = build_transfer_agent(['--dry-run=yes', '--ts.target_rate_kbps=1000', '--to-folder=/folder'])
          expect(ta).not_to(receive(:agent_instance))
          result = ta.start(transfer_spec, **start_args)
          expect(result).to(be_a(Transfer::Result::DryRun))
          expect(result.transfer_spec).to(include('remote_host' => 'localhost', 'target_rate_kbps' => 1000, 'destination_root' => '/folder', 'paths' => [{'source' => 'file'}]))
          expect(Secret::Hider.instance.hidden_copy(result.transfer_spec)['remote_password']).not_to(eq('<PASSWORD>'))
        end

        it 'ignores ssh_args and keys that are not parameters from the server, keeps those of option ts' do
          server_spec = transfer_spec.merge('ssh_args' => ['-oProxyCommand=date'], 'extra_opts' => [{'key' => '-v'}])
          expect(build_transfer_agent(['--dry-run=yes']).start(server_spec.dup, **start_args).transfer_spec.keys).not_to(include('ssh_args', 'extra_opts'))
          expect(build_transfer_agent(['--dry-run=yes', '--ts.ssh_args=@json:["-v"]']).start(server_spec.dup, **start_args).transfer_spec).to(include('ssh_args' => ['-v']))
        end

        it 'ignores the parameters of the server that act on the local host in the direction of the command, keeps those of option ts' do
          local = {'remove_after_transfer' => true, 'move_after_transfer' => '/archive', 'source_root' => '/home', 'proxy' => 'dnat://proxy:9091', 'delete_before_transfer' => true}
          result = build_transfer_agent(['--dry-run=yes', 'file']).start(transfer_spec.merge(local), direction: 'send').transfer_spec
          expect(result.keys).not_to(include('remove_after_transfer', 'move_after_transfer', 'source_root', 'proxy'))
          # deletes local files of the destination only for a download
          expect(result).to(include('delete_before_transfer' => true))
          result = build_transfer_agent(['--dry-run=yes', '--ts.remove_after_transfer=yes', '--ts.proxy=dnat://user:9091', 'file']).start(transfer_spec.merge(local), direction: 'send').transfer_spec
          expect(result).to(include('remove_after_transfer' => true, 'proxy' => 'dnat://user:9091'))
        end

        it 'refuses a direction of the server or of option ts that is not the one of the command' do
          expect { build_transfer_agent(['--dry-run=yes', 'file']).start(transfer_spec.dup, direction: 'receive') }
            .to(raise_error(Cli::Error, /Transfer spec of the server: direction is send, the command is receive/))
          expect { build_transfer_agent(['--dry-run=yes', '--ts.direction=receive', 'file']).start(transfer_spec.dup, direction: 'send') }
            .to(raise_error(Cli::BadArgument, /Option ts: direction is receive, the command is send/))
          expect(build_transfer_agent(['--dry-run=yes', 'file']).start(transfer_spec.except('direction'), direction: 'send').transfer_spec).to(include('direction' => 'send'))
        end

        it 'sends the files of the user, not the paths of the server' do
          server_spec = transfer_spec.merge('paths' => [{'source' => '/etc/hosts'}])
          expect(build_transfer_agent(['--dry-run=yes', 'file']).start(server_spec, direction: 'send').transfer_spec['paths']).to(eq([{'source' => 'file'}]))
        end

        it 'receives the files of the server' do
          server_spec = transfer_spec.merge('direction' => 'receive', 'paths' => [{'source' => '/package/file'}])
          ta = build_transfer_agent(['--dry-run=yes'])
          allow(ta).to(receive(:agent_instance).and_return(double('Agent', local_files?: false)))
          expect(ta.start(server_spec, direction: 'receive').transfer_spec['paths']).to(eq([{'source' => '/package/file'}]))
        end

        it 'refuses a command that changes something before the transfer' do
          expect { build_transfer_agent(['--dry-run=yes']).assert_no_dry_run }.to(raise_error(Cli::BadArgument, /dry_run is not supported/))
          expect { build_transfer_agent([]).assert_no_dry_run }.not_to(raise_error)
        end
      end

      # Security level `high` (MCP default): a transfer agent that runs on the local host is refused, and raw program arguments are refused.
      describe 'security level high' do
        before { Security.instance.options = {'level' => 'high'} }
        after  { Security.instance.reset }

        it 'refuses a transfer agent that runs on the local host (explicit direct)' do
          expect { build_transfer_agent(['--transfer=direct']).agent_instance }.to(raise_error(Cli::BadArgument, /transfer agent direct: runs on the local host/))
        end

        it 'refuses the default agent (direct), which runs on the local host' do
          expect { build_transfer_agent([]).agent_instance }.to(raise_error(Cli::BadArgument, /runs on the local host/))
        end

        it 'refuses trusted_certs of the client: the trust of the server is the one of the operator' do
          expect { build_transfer_agent(['--transfer=@json:{"trusted_certs":["/certs/ca.pem"]}']).transfer_options }.to(raise_error(BadArgument, /trusted_certs: disabled by security level high/))
        end

        it 'refuses raw ascp_args (they can start a local program)' do
          expect { build_transfer_agent(['--transfer=@json:{"ascp_args":["-L."]}']).transfer_options }.to(raise_error(BadArgument, /ascp_args: disabled by security level high/))
        end

        it 'refuses ssh_args in the transfer spec (they can start a local program)' do
          expect { build_transfer_agent(['--ts=@json:{"ssh_args":["-x"]}']).user_transfer_spec }.to(raise_error(BadArgument, /ssh_args: disabled by security level high/))
        end

        it 'refuses a key of the transfer spec that is not a parameter (e.g. extra_opts of transferd, a remote agent at this level)' do
          expect { build_transfer_agent(['--ts=@json:{"extra_opts":[{"key":"-v"}]}']) }.to(raise_error(BadArgument, /ts.extra_opts: disabled by security level high/))
        end
      end

      # Security level `medium`: in option `ts`, a key that is not a parameter of the schema is given as is to the agent
      # (e.g. `extra_opts` or the transfer spec v2 of `transferd`: any `ascp` option, e.g. `--ssh-arg`), and some parameters use the identity or files of the operator.
      describe 'option ts at security level medium' do
        before { Security.instance.options = {'level' => 'medium'} }
        after  { Security.instance.reset }

        {
          'extra_opts'           => '[{"key":"--ssh-arg","value":"-v"}]',
          'session_initiation'   => '{"ssh":{"ssh_args":["-v"]}}',
          'use_system_ssh'       => 'true',
          'ssh_private_key_path' => '"id_rsa"',
          'wss_cert_auth_path'   => '"ca.pem"'
        }.each do |key, json|
          it "refuses #{key}" do
            expect { build_transfer_agent(["--ts=@json:{\"#{key}\":#{json}}"]) }.to(raise_error(BadArgument, /option ts.#{key}: disabled by security level medium/))
          end
        end

        it 'refuses a key that is not a parameter, given by dot notation or in a preset given as a Hash' do
          expect { build_transfer_agent(['--ts.extra_opts=@json:[{"key":"-v"}]']) }.to(raise_error(BadArgument, /option ts.extra_opts: disabled/))
          expect { build_transfer_agent([], preset: {ts: {'extra_opts' => [{'key' => '-v'}]}}) }.to(raise_error(BadArgument, /option ts.extra_opts: disabled/))
        end

        it 'accepts the other parameters of the schema, the removal of a key, and a preset of the configuration' do
          expect(build_transfer_agent(['--ts.target_rate_kbps=1000', '--ts.remote_user=x']).user_transfer_spec).to(include('target_rate_kbps' => 1000, 'remote_user' => 'x'))
          expect(build_transfer_agent(['--ts=@json:{"extra_opts":null}']).user_transfer_spec).to(include('extra_opts' => nil))
          expect(build_transfer_agent([], preset: {ts: {'extra_opts' => [{'key' => '-v'}], 'use_system_ssh' => true}}, configured: true).user_transfer_spec)
            .to(include('extra_opts' => [{'key' => '-v'}], 'use_system_ssh' => true))
        end
      end

      describe 'option ts at security level low' do
        it 'accepts any key' do
          expect(build_transfer_agent(['--ts=@json:{"extra_opts":[{"key":"-v"}],"use_system_ssh":true,"ssh_private_key_path":"id_rsa"}']).user_transfer_spec)
            .to(include('extra_opts' => [{'key' => '-v'}], 'use_system_ssh' => true, 'ssh_private_key_path' => 'id_rsa'))
        end
      end

      # The agent of option `transfer` receives the final transfer spec, with the secrets of the command (e.g. token of the application)
      # Each option is checked when it is set: only the merged value has both the secret and the URL
      describe 'secret and URL of the agent in different options (transfer and transfer_info)' do
        let(:security) { Security.instance }
        let(:password) { SecureRandom.hex(16) }
        let(:node_url) { 'https://node.example.com' }
        let(:client_url) { 'https://elsewhere.example.com' }

        after { security.reset }

        # @return [Hash] value of option `transfer`, merged from the secret and URL of the configuration in `transfer_info`, and this URL in `transfer`
        def merged(url)
          build_transfer_agent(["--transfer.url=#{url}"], preset: {transfer_info: {'url' => node_url, 'password' => password}}, configured: true).transfer_options
        end

        %w[medium high].each do |level|
          it "refuses the secret of the configuration with a URL of the client at level #{level}" do
            security.options = {'level' => level}
            expect { merged(client_url) }
              .to(raise_error(BadArgument, /option transfer: password: a secret of the configuration cannot be sent to a URL that is not in the configuration/))
          end
        end

        it 'accepts it with the URL of the configuration' do
          security.options = {'level' => 'high'}
          expect(merged(node_url)).to(eq({'url' => node_url, 'password' => password}))
        end

        it 'accepts a secret of the client with its URL' do
          security.options = {'level' => 'high'}
          agent = build_transfer_agent(["--transfer-info.password=#{password}", "--transfer.url=#{client_url}"])
          expect(agent.transfer_options).to(eq({'url' => client_url, 'password' => password}))
        end

        it 'does not check at level low' do
          expect(merged(client_url)).to(eq({'url' => client_url, 'password' => password}))
        end
      end

      describe 'agent URL at security level high' do
        let(:agent) { double('Agent', local_files?: false, start_transfer: nil, wait_for_completion: Transfer::Result.success) }
        let(:transfer_spec) { {'remote_host' => 'server.example.com', 'direction' => 'send', 'token' => "Bearer #{SecureRandom.hex(8)}"} }

        before do
          Security.instance.options = {'level' => 'high'}
          allow(Aspera::Agent::Factory.instance).to(receive(:create).and_return(agent))
        end

        after { Security.instance.reset }

        # @return [TransferAgent] with agent `node` at the given URL (the client's own credentials for the node)
        def node_transfer_agent(url, *argv)
          ta = build_transfer_agent(['--transfer=node', "--transfer.url=#{url}", '--transfer.username=user', "--transfer.password=#{SecureRandom.hex(8)}", *argv])
          allow(ta).to(receive(:base_agent_options).and_return({}))
          ta
        end

        it 'refuses to send the secrets of the command to an agent URL that is not in the configuration' do
          expect { node_transfer_agent('https://node.example.com').start(transfer_spec, **start_args) }
            .to(raise_error(BadArgument, /option transfer: url: the secrets of the transfer \(token\) cannot be sent to an agent that is not in the configuration/))
          expect(agent).not_to(have_received(:start_transfer))
        end

        it 'sends them to an agent URL of the configuration' do
          Security.instance.add_configured('https://node.example.com')
          expect(node_transfer_agent('https://node.example.com').start(transfer_spec, **start_args)).to(be_a(Transfer::Result::Success))
          expect(agent).to(have_received(:start_transfer))
        end

        it 'sends the secrets of the client, and a transfer spec without secrets' do
          expect { node_transfer_agent('https://node.example.com', "--ts.token=Bearer #{SecureRandom.hex(8)}").start(transfer_spec, **start_args) }.not_to(raise_error)
          expect { node_transfer_agent('https://node.example.com').start(transfer_spec.except('token'), **start_args) }.not_to(raise_error)
        end

        # Local application (connect, desktop), or HTTP Gateway
        it 'declares the address found by the agent, unless it comes from a URL of the client' do
          api_url = 'http://127.0.0.1:33024'
          allow(agent).to(receive(:api_url).and_return(api_url))
          secret = Security.instance.add_configured(SecureRandom.hex(16), key: 'password')
          send = -> { Security.instance.check_egress(url: api_url, body: {'token' => secret}) }
          node_transfer_agent('https://node.example.com').agent_instance
          expect(&send).to(raise_error(BadArgument))
          ta = build_transfer_agent(['--transfer=desktop'])
          allow(ta).to(receive(:base_agent_options).and_return({}))
          Security.instance.options = {'level' => 'medium'}
          ta.agent_instance
          expect(&send).not_to(raise_error)
        end

        it 'does not check an agent set by the command (server given by the application), nor a dry run' do
          ta = node_transfer_agent('https://node.example.com')
          ta.agent_instance = agent
          expect { ta.start(transfer_spec.dup, **start_args) }.not_to(raise_error)
          expect(node_transfer_agent('https://node.example.com', '--dry-run=yes').start(transfer_spec, **start_args)).to(be_a(Transfer::Result::DryRun))
        end
      end

      # The email of option `notify.to` is sent out of the process: it shows the transfer spec without its secrets
      describe 'notification by email' do
        let(:password) { SecureRandom.hex(8) }
        let(:token) { "Bearer #{SecureRandom.hex(8)}" }
        let(:key) { "-----BEGIN RSA PRIVATE KEY-----\n#{SecureRandom.hex(16)}\n-----END RSA PRIVATE KEY-----" }
        let(:transfer_spec) do
          {'remote_host' => 'server.example.com', 'direction' => 'send', 'remote_password' => password, 'token' => token, 'ssh_private_key' => key}
        end
        let(:agent) { double('Agent', local_files?: false, start_transfer: nil, wait_for_completion: Transfer::Result.success) }
        let(:values) { [] }

        it 'does not contain the secrets of the transfer spec, but the other parameters' do
          ta = build_transfer_agent(['--notify.to=recipient@example.com'])
          mailer = instance_double(Mailer)
          allow(mailer).to(receive(:send_email_template)) { |**args| values.push(args[:values]) }
          ta.instance_variable_get(:@context).mailer = mailer
          ta.agent_instance = agent
          ta.start(transfer_spec, **start_args)
          expect(values.size).to(eq(1))
          body = values.first[:ts].to_yaml
          expect(body).to(include('server.example.com'))
          [password, token, key].each { |secret| expect(body).not_to(include(secret)) }
          # The transfer spec given to the agent is not changed
          expect(agent).to(have_received(:start_transfer).with(include('remote_password' => password, 'token' => token), any_args))
        end
      end

      describe '#paths_argument' do
        it 'describes the files of a command that sends or receives, read from option sources' do
          ta = build_transfer_agent([])
          expect(ta.paths_argument(:send)).to(have_attributes(name: :source_file, mandatory: false, multiple: true, description: 'Source file(s) to upload (default --sources=@args; see also --src-type, --to-folder)'))
          expect(ta.paths_argument(:receive).description).to(eq('Remote path(s) to download (default --sources=@args; see also --to-folder)'))
          expect { ta.paths_argument(:other) }.to(raise_error(InternalError, /other/))
        end
      end

      describe 'runtime of transfers' do
        around do |example|
          referer = Ascp::Installation.instance.referer_url
          file_list_folder = Transfer::Parameters.instance_variable_get(:@file_list_folder)
          example.run
        ensure
          Ascp::Installation.instance.referer_url = referer
          Transfer::Parameters.instance_variable_set(:@file_list_folder, file_list_folder)
        end

        it 'is set when the service is created: referer of the downloads of the SDK, file lists in the configuration folder' do
          Dir.mktmpdir do |folder|
            context = Context.new
            context.options = Parser.new('test', [])
            context.options.declare(:notify, schema: Aspera::Schema::Registry::NOTIFY_OPTIONS)
            context.main_folder = folder
            described_class.new(context)
            expect(Ascp::Installation.instance.referer_url).to(eq("#{Info::GEM_URL}/versions/#{VERSION}"))
            expect(Transfer::Parameters.file_list_folder).to(eq(File.join(folder, 'filelists')))
            expect(File.directory?(File.join(folder, 'filelists'))).to(be(true))
          end
        end

        it 'keeps the default folder of file lists without configuration folder' do
          Transfer::Parameters.instance_variable_set(:@file_list_folder, '/default')
          build_transfer_agent([])
          expect(Transfer::Parameters.file_list_folder).to(eq('/default'))
        end
      end
    end
  end
end
