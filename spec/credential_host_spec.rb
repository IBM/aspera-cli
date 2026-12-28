# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Security levels `medium` and `high` (MCP server): a secret of the configuration is sent only to a URL of the configuration, and the configuration is read-only.
# Full command line with a configuration file in a temporary home: no server, the REST call is stubbed.

require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/plugins/direct/agent'
require_relative '../lib/aspera/plugins/node/commands'
require_relative '../lib/aspera/plugins/server/commands'
require_relative '../lib/aspera/plugins/orchestrator/commands'
require_relative '../lib/aspera/plugins/cos/commands'
require_relative '../lib/aspera/plugins/transferd/commands'
require_relative '../lib/aspera/plugins/preview/commands'
require 'base64'
require 'json'
require 'securerandom'
require 'fileutils'
require 'tmpdir'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe(Security) do
      # Message of a credential refused
      refused = /option password: a secret of the configuration cannot be sent to a URL that is not in the configuration at security level high/
      let(:secret) { SecureRandom.hex(16) }
      let(:server_url) { 'https://server.example.com' }
      let(:client_url) { 'https://elsewhere.example.com' }
      # Configuration file of the server: the presets of the operator
      let(:presets) do
        {
          'config'   => {'version' => VERSION},
          'myserver' => {'url' => server_url, 'username' => 'user1', 'password' => secret},
          'srv'      => {'url' => 'ssh://server.example.com:33001', 'username' => 'user1', 'password' => secret},
          'mynode'   => {'agent' => 'node', 'url' => 'https://node.example.com', 'username' => 'ak1', 'password' => SecureRandom.hex(16)},
          'orch'     => {'url' => 'https://orch.example.com/aspera/orchestrator', 'username' => 'user1', 'apikey' => secret},
          'mycos'    => {'bucket' => 'bucket1', 'endpoint' => 'https://s3.example.com', 'apikey' => secret, 'crn' => SecureRandom.hex(16)},
          'daemon'   => {'url' => '127.0.0.1:55002', 'api_key' => secret},
          'mysmtp'   => {'smtp' => {'server' => 'smtp.example.com', 'username' => 'user1@example.com', 'password' => secret}, 'notify' => {'to' => 'user2@example.com'}},
          'cossvc'   => {
            'bucket'              => 'bucket1',
            'region'              => 'eu-de',
            'service_credentials' => {'apikey' => secret, 'resource_instance_id' => SecureRandom.hex(16), 'endpoints' => 'https://endpoints.example.com'}
          }
        }
      end

      # Main folder, with the configuration file of the server
      let(:home) { Dir.mktmpdir }
      let(:config_file) { File.join(home, 'config.yaml') }

      before do
        File.write(config_file, presets.to_yaml)
        stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
        # URL of the REST calls, instead of a call
        allow_any_instance_of(Rest::Client).to(receive(:call) { |client, **| raise Error, "called: #{client.base_url}" })
      end

      after do
        described_class.instance.reset
        FileUtils.rm_rf(home)
      end

      # @return [Result] result of the command line at level high
      def run(*argv)
        Runner.new([*argv, '--security.level=high', '--version-check-days=0']).run_with_result
      end

      it 'sends the secret of a preset to its URL' do
        expect { run('node', 'browse', '/', '--preset=myserver') }.to(raise_error(Error, "called: #{server_url}"))
      end

      it 'sends the secret of a preset to the same URL given on the command line' do
        expect { run('node', 'browse', '/', '--preset=myserver', "--url=#{server_url}") }.to(raise_error(Error, "called: #{server_url}"))
      end

      it 'sends the own secret of the client anywhere' do
        expect { run('node', 'browse', '/', "--url=#{client_url}", '--username=user1', "--password=#{SecureRandom.hex(16)}") }.to(raise_error(Error, "called: #{client_url}"))
      end

      it 'refuses the secret of a preset with another URL' do
        expect { run('node', 'browse', '/', '--preset=myserver', "--url=#{client_url}") }.to(raise_error(BadArgument, refused))
      end

      it 'refuses the secret of a preset referenced by @preset:, with another URL' do
        expect { run('node', 'browse', '/', "--url=#{client_url}", '--username=user1', '--password=@preset:myserver.password') }.to(raise_error(BadArgument, refused))
      end

      it 'refuses the secret of a preset referenced in a preset given by the client' do
        client_preset = JSON.generate({'url' => client_url, 'username' => 'user1', 'password' => '@preset:myserver.password'})
        expect { run('node', 'browse', '/', "--preset=@json:#{client_preset}") }.to(raise_error(BadArgument, refused))
      end

      # Upload with agent `node` (a remote agent, as required at level high), without transfer
      def upload(*argv)
        file = File.join(home, 'file.txt')
        File.write(file, 'content')
        run('server', 'upload', file, '--to-folder=/', '--preset=srv', *argv)
      end

      it 'refuses option ts that sends the credentials of the command to another host' do
        expect { upload('--ts=@json:{"remote_host":"elsewhere.example.com"}', '--transfer=@preset:mynode', '--dry-run=yes') }
          .to(raise_error(BadArgument, /option ts: remote_host: the credentials of the transfer \(remote_password\) cannot be sent to a host that is not in the configuration/))
      end

      it 'accepts option ts with the host of the command' do
        expect { upload('--ts=@json:{"remote_host":"server.example.com"}', '--transfer=@preset:mynode', '--dry-run=yes') }.not_to(raise_error)
      end

      it 'refuses a proxy of option ts for the credentials of the command' do
        expect { upload('--ts.proxy=dnats://elsewhere.example.com:9092', '--transfer=@preset:mynode', '--dry-run=yes') }
          .to(raise_error(BadArgument, /option ts: proxy: the credentials of the transfer \(remote_password\) cannot be sent to a host that is not in the configuration/))
      end

      # The host of the transfer is the one of the URL of the client
      it 'refuses a secret of the configuration in option ts for a server of the client' do
        file = File.join(home, 'file.txt')
        File.write(file, 'content')
        expect do
          run('server', 'upload', file, '--to-folder=/', "--url=ssh://#{URI.parse(client_url).host}", '--username=user1', "--password=#{SecureRandom.hex(16)}",
            '--ts.cookie=@preset:srv.password', '--transfer=@preset:mynode')
        end.to(raise_error(BadArgument, /ts.cookie: a secret of the configuration cannot be sent to elsewhere.example.com/))
      end

      # Local `async`, not started here: level medium at most
      context 'with a sync' do
        let(:started) { [] }

        before do
          allow(Aspera::Ascp::ManagedProcess).to(receive(:new)) do |exec_spec, **|
            started.push(exec_spec)
            instance_double(Aspera::Ascp::ManagedProcess, run: nil)
          end
        end

        # The local folder is read, and the database of the session is written in it
        # @return [Result] Result of a sync with the server of a preset
        def sync(*argv)
          security = {level: 'medium', allowed_paths: [home], writable_paths: [home]}
          Runner.new(['server', 'sync', 'push', home, *argv, '--to-folder=/', '--preset=srv', "--security=@json:#{security.to_json}", '--version-check-days=0']).run_with_result
        end

        it 'sends the password of a preset to its server' do
          sync
          expect(started.size).to(eq(1))
          expect(started.first.env.values).to(include(secret))
          # The parameters of a sync are not kept for the next one of the process
          sync
          expect(started.size).to(eq(2))
        end

        # The links of the server are not created in the local folder: same rule in both formats of the parameters of async
        it 'does not let a pull create symbolic links, whatever the format of the parameters' do
          executed = []
          allow(Aspera::Ascp::Installation.instance).to(receive(:path).and_call_original)
          allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(:async).and_return('async'))
          allow(Aspera::Environment).to(receive(:secure_execute)) { |*args, **| executed.push(args) }
          security = {level: 'medium', allowed_paths: [home], writable_paths: [home]}
          pull = lambda do |sync_info|
            Runner.new(['server', 'sync', 'pull', '/remote', "@json:#{sync_info.to_json}", "--to-folder=#{home}", '--preset=srv', "--security=@json:#{security.to_json}", '--version-check-days=0']).run_with_result
          end
          pull.call({sessions: [{name: 'x'}]})
          expect(executed.size).to(eq(1))
          expect(executed.first.each_cons(2)).to(include(%w[--symbolic-links skip]))
          pull.call({name: 'x'})
          expect(started.size).to(eq(1))
          expect(JSON.parse(Base64.strict_decode64(started.first.args.first.delete_prefix('--conf64=')))).to(include('symbolic_links' => 'skip'))
          expect { pull.call({sessions: [{name: 'x', symbolic_links: 'copy'}]}) }.to(raise_error(BadArgument, /sync_info: symbolic_links: copy.*disabled by security level medium/))
        end

        it 'refuses another host or a proxy, in the parameters of async or in option ts' do
          credentials = /the credentials of the transfer \(remote_password\) cannot be sent to a host that is not in the configuration/
          expect { sync('@json:{"remote":{"host":"elsewhere.example.com"}}') }.to(raise_error(BadArgument, credentials))
          expect { sync('@json:{"sessions":[{"host":"elsewhere.example.com"}]}') }.to(raise_error(BadArgument, credentials))
          expect { sync('@json:{"remote":{"proxy":{"host":"elsewhere.example.com","protocol":"dnats"}}}') }.to(raise_error(BadArgument, credentials))
          expect { sync('--ts.remote_host=elsewhere.example.com') }.to(raise_error(BadArgument, credentials))
          expect(started).to(be_empty)
        end
      end

      it 'refuses the secret of agent node of a preset with another URL' do
        expect { upload('--transfer=@preset:mynode', "--transfer.url=#{client_url}") }.to(raise_error(BadArgument, /option transfer: password: a secret of the configuration cannot be sent/))
      end

      it 'sends the secret of agent node of a preset to its URL' do
        expect { upload('--transfer=@preset:mynode') }.to(raise_error(Error, 'called: https://node.example.com'))
      end

      # Secret options other than `password`: by name, with the options of the URLs that receive them
      context 'with an API key' do
        # @return [Regexp] Message of a secret option refused
        def refused_option(name)
          /option #{Regexp.escape(name)}: a secret of the configuration cannot be sent to a URL that is not in the configuration at security level high/
        end

        it 'sends the API key of a preset to its URL' do
          expect { run('orchestrator', 'info', '--preset=orch') }.to(raise_error(Error, 'called: https://orch.example.com/aspera/orchestrator'))
        end

        it 'refuses the API key of a preset with another URL' do
          expect { run('orchestrator', 'info', '--preset=orch', "--url=#{client_url}") }.to(raise_error(BadArgument, refused_option('apikey')))
        end

        it 'sends the API key of cos to the default authentication URL and the storage endpoint of the preset' do
          expect { run('cos', 'node', 'info', '--preset=mycos') }.to(raise_error(Error, 'called: https://s3.example.com'))
        end

        it 'refuses the API key of cos with another authentication URL or storage endpoint' do
          expect { run('cos', 'node', 'info', '--preset=mycos', "--identity=#{client_url}") }.to(raise_error(BadArgument, refused_option('apikey (sent to option identity)')))
          expect { run('cos', 'node', 'info', '--preset=mycos', "--endpoint=#{client_url}") }.to(raise_error(BadArgument, refused_option('apikey (sent to option endpoint)')))
        end

        it 'refuses the API key of a transferd daemon with another URL, given by option or in option transfer' do
          expect { run('transferd', 'info', '--preset=daemon', '--url=127.0.0.2:55002') }.to(raise_error(BadArgument, refused_option('api_key')))
          expect { run('transferd', 'info', '--transfer=@json:{"agent":"transferd","url":"127.0.0.2:55002"}', '--api-key=@preset:daemon.api_key') }
            .to(raise_error(BadArgument, /transferd daemon: api_key: a secret of the configuration cannot be sent/))
        end
      end

      # Option of type `Hash` whose host key is not `url` (`x-sent-to` of its schema): a client keeps the secret of the preset and changes only the host
      context 'with a secret in a Hash option' do
        before do
          require 'net/smtp'
          allow(Net::SMTP).to(receive(:new)) { |host, _port| raise Error, "called: #{host}" }
        end

        it 'sends the SMTP password of a preset to its server' do
          expect { run('config', 'email_test', '--preset=mysmtp') }.to(raise_error(Error, 'called: smtp.example.com'))
        end

        it 'refuses the SMTP password of a preset with another server' do
          expect { run('config', 'email_test', '--preset=mysmtp', '--smtp.server=127.0.0.1', '--smtp.tls=no') }
            .to(raise_error(BadArgument, /option smtp: password: a secret of the configuration cannot be sent/))
        end

        it 'sends the API key of the service credentials of cos to its endpoints' do
          expect { run('cos', 'node', 'info', '--preset=cossvc') }.to(raise_error(Error, 'called: https://endpoints.example.com'))
        end

        it 'refuses the API key of the service credentials of cos with other endpoints or authentication URL' do
          expect { run('cos', 'node', 'info', '--preset=cossvc', "--service-credentials.endpoints=#{client_url}") }
            .to(raise_error(BadArgument, /option service_credentials: apikey: a secret of the configuration cannot be sent/))
          expect { run('cos', 'node', 'info', '--preset=cossvc', "--identity=#{client_url}") }
            .to(raise_error(BadArgument, /option service_credentials: apikey: a secret of the configuration cannot be sent/))
        end
      end

      # No local file outside of allowed folders, no local process, at level high
      context 'with a command of local effect' do
        it 'refuses an identifier of the cache of tokens that is a path' do
          File.write(File.join(home, 'outside.txt'), '{"note":"x"}')
          expect { run('config', 'tokens', 'show', '../outside') }.to(raise_error(ParameterError, /Invalid file name \(path traversal\?\)/))
          expect { run('config', 'tokens', 'show', 'unknown_id') }.to(raise_error(Error, /Unknown identifier/))
        end

        it 'refuses commands that run a local program, delete local files or stop the server' do
          expect { run('config', 'open') }.to(raise_error(BadArgument, /command (config )?open: disabled by security level high/))
          expect { run('config', 'tokens', 'flush') }.to(raise_error(BadArgument, /command tokens flush: disabled by security level high/))
          expect { run('config', 'test', 'throw', 'Interrupt', 'stop') }.to(raise_error(BadArgument, /command (test )?throw: disabled by security level high/))
          %w[scan events trevents check].each do |command|
            expect { run('preview', command, '--preset=myserver') }.to(raise_error(BadArgument, /command (preview )?#{command}: disabled by security level high/), command)
          end
        end
      end

      it 'does not change the configuration' do
        expect { run('config', 'preset', 'set', 'myserver', 'url', client_url) }.to(raise_error(BadArgument, /command preset set: disabled by security level high/))
        expect { run('config', 'preset', 'delete', 'myserver') }.to(raise_error(BadArgument, /command preset delete: disabled by security level high/))
        expect { run('config', 'vault', 'create', '@json:{"label":"x","password":"y"}') }.to(raise_error(BadArgument, /command vault create: disabled by security level high/))
        expect(YAML.load_file(config_file)).to(eq(presets))
      end

      it 'still reads the configuration' do
        expect(run('config', 'preset', 'show', 'myserver').data).to(include('url' => server_url))
      end

      # The configuration is read-only: its presets are the ones of the operator, also for an option available at level low only
      context 'with an option of level low in the configuration' do
        let(:presets) do
          super().merge(
            'default'     => {'config' => 'cli_default'},
            'cli_default' => {'tls' => {'ignore' => [server_url]}},
            'lab'         => {'url' => server_url, 'username' => 'user1', 'password' => secret, 'tls' => {'insecure' => true}}
          )
        end

        it 'accepts it in the default preset' do
          expect { run('node', 'browse', '/', '--preset=myserver') }.to(raise_error(Error, "called: #{server_url}"))
        end

        it 'accepts it in a preset given by name' do
          expect { run('node', 'browse', '/', '--preset=lab') }.to(raise_error(Error, "called: #{server_url}"))
        end

        it 'refuses it in a preset given as a Hash' do
          client_preset = JSON.generate({'url' => server_url, 'tls' => {'insecure' => true}})
          expect { run('node', 'browse', '/', "--preset=@json:#{client_preset}") }.to(raise_error(BadArgument, /option tls.insecure: disabled by security level high/))
        end

        it 'refuses it on the command line' do
          expect { run('node', 'browse', '/', '--preset=myserver', '--tls.insecure=yes') }.to(raise_error(BadArgument, /option tls.insecure: disabled by security level high/))
        end

        it 'refuses the deprecated option on the command line' do
          expect { run('node', 'browse', '/', '--preset=myserver', '--insecure=yes') }.to(raise_error(BadArgument, /option insecure: disabled by security level high/))
        end
      end

      it 'refuses to save a configuration changed by a command' do
        manager = PresetManager.new(config_file: config_file)
        manager.set_key('myserver', 'url', client_url)
        described_class.instance.options = {'level' => 'high'}
        expect { manager.save_if_needed }.to(raise_error(BadArgument, /saving the configuration file: disabled by security level high/))
        described_class.instance.options = {'level' => 'low'}
        expect(manager.save_if_needed).to(be(true))
      end
    end
  end
end
