# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Client commands of plugin `transferd` (`info`, `transfers show|cancel`): no daemon and no gem `grpc` required, the client is a fake.

require 'spec_helper'
require_relative '../../../cli/runner'
require_relative '../commands'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'json'
require 'fileutils'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Transferd::Commands) do
      let(:source_root) { File.expand_path('../../../../..', __dir__) }
      # Fake client: records the calls
      let(:fake) do
        Class.new do
          attr_reader :calls

          def initialize
            @calls = []
          end

          def info(params)
            @calls.push([:info, params])
            {'apiVersion' => 'v1', 'info' => {'managementPort' => 55_001}}
          end

          def transfer_status(transfer_id, params)
            @calls.push([:transfer_status, transfer_id, params])
            {'status' => 'running', 'bytes_transferred' => 10}
          end

          def transfer_cancel(transfer_id, params)
            @calls.push([:transfer_cancel, transfer_id, params])
            true
          end
        end.new
      end

      before { described_class.daemon_client = fake }

      after { described_class.daemon_client = nil }

      # @yieldparam home [String] Configuration folder, before the command runs
      # @return [String] standard output of the command line run in this process, with the fake client
      def run_cli(*argv)
        output = nil
        Dir.mktmpdir do |home|
          stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
          yield(home) if block_given?
          output = capture_stdout { Runner.new([*argv, '--format=json', '--version-check-days=0']).run }
        end
        output
      end

      def capture_stdout
        saved = $stdout
        $stdout = StringIO.new
        yield
        return $stdout.string
      ensure
        $stdout = saved
      end

      it 'gives information on the daemon, with the options url, api_key and ca_file' do
        output = run_cli('transferd', 'info', '--url=127.0.0.1:55002', '--api-key=<API_KEY>', '--ca-file=/path/ca.pem')
        expect(JSON.parse(output)).to(include('apiVersion' => 'v1'))
        expect(fake.calls).to(eq([[:info, {'url' => '127.0.0.1:55002', 'api_key' => '<API_KEY>', 'ca_file' => '/path/ca.pem'}]]))
      end

      it 'does not need api_key and ca_file' do
        run_cli('transferd', 'info', '--url=h:1')
        expect(fake.calls).to(eq([[:info, {'url' => 'h:1'}]]))
      end

      it 'shows a transfer' do
        output = run_cli('transferd', 'transfers', 'show', 'tid', '--url=h:1')
        expect(JSON.parse(output)).to(include('status' => 'running'))
        expect(fake.calls).to(eq([[:transfer_status, 'tid', {'url' => 'h:1'}]]))
      end

      it 'cancels a transfer' do
        run_cli('transferd', 'transfers', 'cancel', 'tid', '--url=h:1')
        expect(fake.calls).to(eq([[:transfer_cancel, 'tid', {'url' => 'h:1'}]]))
      end

      it 'uses option transfer when its agent is transferd' do
        run_cli('transferd', 'info', '--transfer=@json:{"agent":"transferd","url":"h:2","api_key":"K","ca_file":"/ca.pem"}')
        expect(fake.calls).to(eq([[:info, {'url' => 'h:2', 'api_key' => 'K', 'ca_file' => '/ca.pem'}]]))
      end

      it 'gives priority to the options of the plugin over option transfer' do
        run_cli('transferd', 'info', '--url=h:1', '--transfer=@json:{"agent":"transferd","url":"h:2","api_key":"K"}')
        expect(fake.calls).to(eq([[:info, {'url' => 'h:1', 'api_key' => 'K'}]]))
      end

      it 'ignores option transfer when its agent is not transferd' do
        expect { run_cli('transferd', 'info', '--transfer=@json:{"agent":"direct","wss":false}') }.to(raise_error(SystemExit))
        expect(fake.calls).to(be_empty)
      end

      describe 'at security level high' do
        before do
          allow(Addrinfo).to(receive(:getaddrinfo).and_call_original)
          # A remote host, resolved without DNS (TEST-NET address, never one of this host)
          allow(Addrinfo).to(receive(:getaddrinfo).with('daemon.example.com', nil, nil, :STREAM).and_return([Addrinfo.tcp('192.0.2.10', 0)]))
        end

        after { Aspera::Cli::Security.instance.reset }

        # A daemon of this host: as for the agent, refused at high, whatever the form of its address
        ['127.0.0.1:55002', ':55002', 'localhost.:55002', '127.0.0.2:55002', '0:55002', '[::1]:55002'].each do |url|
          it "refuses a daemon on the local host: #{url}" do
            expect { run_cli('transferd', 'info', "--url=#{url}", '--security.level=high') }.to(raise_error(SystemExit))
            expect(fake.calls).to(be_empty)
          end
        end

        it 'connects to a remote daemon at the address checked' do
          run_cli('transferd', 'transfers', 'show', 'tid', '--url=daemon.example.com:55002', '--security.level=high')
          expect(fake.calls).to(eq([[:transfer_status, 'tid', {'url' => 'daemon.example.com:55002', 'address' => '192.0.2.10:55002'}]]))
        end

        it 'connects to a remote daemon given by address' do
          run_cli('transferd', 'transfers', 'cancel', 'tid', '--url=192.0.2.10:55002', '--security.level=high')
          expect(fake.calls).to(eq([[:transfer_cancel, 'tid', {'url' => '192.0.2.10:55002'}]]))
        end
      end

      it 'requires the option url' do
        expect { run_cli('transferd', 'info') }.to(raise_error(SystemExit))
        expect(fake.calls).to(be_empty)
      end

      describe 'stop' do
        it 'stops a daemon left running, found by its endpoint, and deletes its folder' do
          pid = nil
          folder = nil
          output = run_cli('transferd', 'stop', '--transfer=@json:{"agent":"transferd","url":":55002","api_key":"K"}') do |home|
            folder = Aspera::Plugins::Transferd::Product.left_running_folder(home, '127.0.0.1:55002')
            FileUtils.mkdir_p(folder)
            # Stands for the daemon started with its configuration file
            pid = ::Process.spawn(RbConfig.ruby, '-e', 'sleep(60)', File.join(folder, 'transferd.conf')).tap { |child| ::Process.detach(child) }
            File.write(File.join(folder, 'transferd.pid'), pid.to_s)
          end
          expect(output).to(include("Daemon stopped (PID #{pid}), its files are deleted"))
          expect { ::Process.kill(0, pid) }.to(raise_error(Errno::ESRCH))
          expect(File).not_to(exist(folder))
        end

        it 'refuses a daemon not started by a transfer left running' do
          expect { run_cli('transferd', 'stop', '--url=127.0.0.1:55003') }.to(raise_error(SystemExit))
        end

        it 'is refused at security level high' do
          ran = false
          allow(Aspera::Plugins::Transferd::Product).to(receive(:stop_left_running)) { ran = true }
          expect { run_cli('transferd', 'stop', '--url=:55002', '--security.level=high') { |home| FileUtils.mkdir_p(Aspera::Plugins::Transferd::Product.left_running_folder(home, ':55002')) } }
            .to(raise_error(SystemExit))
          expect(ran).to(be(false))
        ensure
          # The level set by the command line stays: specs that follow load bundles, refused at level high
          Aspera::Cli::Security.instance.reset
        end
      end

      it 'does not appear under the deprecated config transferd' do
        reg = Plugins::Config.command_registry
        expect(reg.children_of(%i[transferd]).keys).to(contain_exactly(:install, :list, :service))
      end
    end

    RSpec.describe('transferd client without the gem grpc') do
      it 'gives a clear error, only when a client command runs' do
        plugin = Aspera::Plugins::Transferd::Commands.allocate
        allow(plugin).to(receive(:require_relative).with('api').and_raise(LoadError, 'cannot load such file -- grpc'))
        expect { plugin.send(:daemon_client) }.to(raise_error(Cli::Error, /gem install grpc/))
      end

      it 'uses Api when the gem grpc is installed' do
        begin
          require_relative '../api'
        rescue LoadError => e
          skip("optional gem grpc: #{e.message}")
        end
        expect(Aspera::Plugins::Transferd::Commands.allocate.send(:daemon_client)).to(be(Aspera::Plugins::Transferd::Api))
      end

      it 'does not load grpc for the local commands' do
        source_root = File.expand_path('../../../../..', __dir__)
        script = <<~RUBY
          require 'aspera/cli/runner'
          ARGV.replace(%w[transferd service spec --format=json --version-check-days=0])
          at_exit { $stderr.puts("GRPC=\#{defined?(::GRPC).inspect} CLIENT=\#{$LOADED_FEATURES.any? { |f| f.end_with?('aspera/plugins/transferd/api.rb', 'aspera/plugins/transferd/agent.rb') }}") }
          Aspera::Cli::Runner.new(ARGV).run
        RUBY
        Dir.mktmpdir do |home|
          _stdout, stderr, status = Open3.capture3({'ASCLI_HOME' => home}, RbConfig.ruby, "-I#{source_root}/lib", '-e', script)
          expect(status.exitstatus).to(eq(0), stderr)
          expect(stderr).to(include('GRPC=nil CLIENT=false'))
        end
      end
    end
  end
end
