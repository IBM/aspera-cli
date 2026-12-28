# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands of plugin transferd that download and run executables, or write system files: level low only.
# Also the folder of a daemon left running, named after the endpoint of the URL given by the client.

require 'spec_helper'
require_relative '../../../cli/runner'
require_relative '../commands'
require_relative '../product'
require 'fileutils'
require 'tmpdir'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Transferd::Commands) do
      let(:home) { Dir.mktmpdir }
      let(:registry) { described_class.command_registry }

      before do
        File.write(File.join(home, 'config.yaml'), {'config' => {'version' => VERSION}}.to_yaml)
        stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
      end

      after do
        Security.instance.reset
        FileUtils.rm_rf(home)
      end

      def run(level, *argv)
        Runner.new([*argv, "--security.level=#{level}", '--version-check-days=0']).run_with_result
      end

      describe 'security attribute' do
        [[:install], [:download], %i[service install], %i[service configure], %i[service uninstall], %i[service use]].each do |path|
          it "of #{path.join(' ')} is low" do
            expect(registry[path].security).to(eq(:low))
          end
        end

        # Run local programs (`transferd version`, `systemctl`) or read local folders
        [%i[service status], %i[service versions]].each do |path|
          it "of #{path.join(' ')} is medium" do
            expect(registry[path].security).to(eq(:medium))
          end
        end

        [[:list], %i[service spec]].each do |path|
          it "of #{path.join(' ')} is none" do
            expect(registry[path].security).to(be_nil)
          end
        end
      end

      describe 'command line at level high' do
        it 'refuses install' do
          expect { run('high', 'transferd', 'install') }.to(raise_error(BadArgument, /command (transferd )?install: disabled by security level high/))
        end

        it 'refuses download' do
          expect { run('high', 'transferd', 'download') }.to(raise_error(BadArgument, /command (transferd )?download: disabled by security level high/))
        end

        %w[install configure uninstall].each do |command|
          it "refuses service #{command}" do
            expect { run('high', 'transferd', 'service', command) }.to(raise_error(BadArgument, /command (service )?#{command}: disabled by security level high/))
          end
        end

        %w[status versions].each do |command|
          it "refuses service #{command}" do
            expect { run('high', 'transferd', 'service', command, '--dry-run=yes') }.to(raise_error(BadArgument, /command (service )?#{command}: disabled by security level high/))
          end
        end

        it 'refuses service use' do
          expect { run('high', 'transferd', 'service', 'use', '1.0.0') }.to(raise_error(BadArgument, /command (service )?use: disabled by security level high/))
        end

        it 'refuses the deprecated config ascp install' do
          expect { run('high', 'config', 'ascp', 'install') }.to(raise_error(BadArgument, /command (ascp )?install: disabled by security level high/))
        end
      end

      # The authority that the certificate of the daemon is checked with is a file of the operator (as `tls.trusted_certs`)
      describe 'certificate authority of the daemon (ca_file)' do
        let(:fake) do
          Class.new do
            attr_reader :calls

            def initialize
              @calls = []
            end

            def info(params)
              @calls.push(params)
              {'apiVersion' => 'v1'}
            end
          end.new
        end
        # Address of documentation (RFC 5737): not a local one
        let(:daemon_url) { '192.0.2.1:55002' }

        before { described_class.daemon_client = fake }

        after { described_class.daemon_client = nil }

        %w[medium high].each do |level|
          it "is refused at level #{level} in option ca_file given by the client" do
            expect { run(level, 'transferd', 'info', "--url=#{daemon_url}", '--ca-file=/path/ca.pem') }
              .to(raise_error(BadArgument, /option ca_file: disabled by security level #{level}/))
            expect(fake.calls).to(be_empty)
          end

          it "is refused at level #{level} in option transfer given by the client" do
            expect { run(level, 'transferd', 'info', %Q(--transfer=@json:{"agent":"transferd","url":"#{daemon_url}","ca_file":"/path/ca.pem"})) }
              .to(raise_error(BadArgument, /option transfer\.ca_file: disabled by security level #{level}/))
            expect(fake.calls).to(be_empty)
          end
        end

        it 'is used at level high when read from the configuration' do
          File.write(File.join(home, 'config.yaml'), {
            'config' => {'version' => VERSION},
            'daemon' => {'url' => daemon_url, 'ca_file' => '/path/ca.pem'}
          }.to_yaml)
          run('high', 'transferd', 'info', '--preset=daemon')
          expect(fake.calls).to(eq([{'url' => daemon_url, 'ca_file' => '/path/ca.pem'}]))
        end

        it 'is used at level low when given by the client' do
          run('low', 'transferd', 'info', "--url=#{daemon_url}", '--ca-file=/path/ca.pem')
          expect(fake.calls).to(eq([{'url' => daemon_url, 'ca_file' => '/path/ca.pem'}]))
        end
      end

      # `service status` tells if the unit file exists in `service.unit_dir`, and reads it
      describe 'service status at level medium, folder of the unit file (service.unit_dir)' do
        let(:root) { Dir.mktmpdir }
        let(:sdk) { File.join(root, 'sdk') }
        let(:allowed) { File.join(root, 'allowed') }
        let(:unit) { %(Environment="TRANSFERD_PORT=55010"\n) }
        let(:host) do
          Aspera::Plugins::Transferd::Service::Host.new(
            root: root, runner: ->(*_cmd) { ['inactive', true] }, listening: ->(_address, _port) { false },
            os: Environment::OS_LINUX, euid: 0, systemctl: true
          )
        end

        before do
          [sdk, allowed, File.join(root, 'other')].each { |folder| FileUtils.mkdir_p(folder) }
          File.write(File.join(allowed, 'aspera-transferd.service'), unit)
          File.write(File.join(root, 'other', 'aspera-transferd.service'), unit)
          allow(Aspera::Plugins::Transferd::Service::Host).to(receive(:new).and_return(host))
          # Option `sdk.folder` is not available to a client at this level: the one of the operator
          allow(Aspera::Plugins::Xfer::AscpActions).to(receive(:sdk_value).and_call_original)
          allow(Aspera::Plugins::Xfer::AscpActions).to(receive(:sdk_value).with(anything, 'folder').and_return(sdk))
        end

        after { FileUtils.rm_rf(root) }

        # @param unit_dir [String, nil] Folder of the unit file, below the root of the test host, `nil`: the default one
        # @return [Hash] Result of `transferd service status`
        def status(unit_dir)
          config = unit_dir.nil? ? [] : [%Q(@json:{"service":{"unit_dir":"#{unit_dir}"}})]
          Runner.new(['transferd', 'service', 'status', *config, %Q(--security=@json:{"level":"medium","allowed_paths":["#{allowed}"]}), '--version-check-days=0']).run_with_result.data
        end

        it 'reads the unit file of the default folder' do
          expect(status(nil)).to(include('installed' => false, 'environment' => {}))
        end

        it 'reads the unit file of a folder of allowed_paths' do
          expect(status('/allowed')).to(include('installed' => true, 'environment' => {'TRANSFERD_PORT' => '55010'}, 'port' => 55_010))
        end

        it 'tells that the service is not installed in a folder of allowed_paths' do
          FileUtils.rm_f(File.join(allowed, 'aspera-transferd.service'))
          expect(status('/allowed')).to(include('installed' => false))
        end

        # The same answer for both: the existence of a file out of allowed_paths is not told
        %w[/other /missing].each do |unit_dir|
          it "refuses the folder #{unit_dir}, out of allowed_paths" do
            expect { status(unit_dir) }.to(raise_error(BadArgument, /\Aservice\.unit_dir: no such file in security\.allowed_paths: .*#{unit_dir}\z/))
          end
        end

        it 'refuses a unit file that is a link to a file out of allowed_paths' do
          FileUtils.rm_f(File.join(allowed, 'aspera-transferd.service'))
          begin
            File.symlink(File.join(root, 'other', 'aspera-transferd.service'), File.join(allowed, 'aspera-transferd.service'))
          rescue NotImplementedError, SystemCallError
            skip('no symbolic link on this system')
          end
          expect { status('/allowed') }.to(raise_error(BadArgument, /\Aservice\.unit_dir: no such file in security\.allowed_paths/))
        end
      end
    end
  end

  module Plugins
    module Transferd
      RSpec.describe(Product) do
        describe '.left_running_folder' do
          let(:config_dir) { File.join(Dir.tmpdir, 'ascli_config') }

          it 'is a folder under the configuration folder' do
            folder = described_class.left_running_folder(config_dir, '127.0.0.1:55002')
            expect(Environment.inside_folder?(folder, config_dir)).to(be(true))
            expect(File.basename(folder)).to(eq('127.0.0.1-55002'))
          end

          it 'accepts a port only' do
            expect(File.basename(described_class.left_running_folder(config_dir, ':55002'))).to(eq('127.0.0.1-55002'))
          end

          ['../..', '..', '.', '../x', 'a/b', '', 'a\\b'].each do |url|
            it "refuses the endpoint #{url.inspect}" do
              expect { described_class.left_running_folder(config_dir, url) }.to(raise_error(ParameterError, /Invalid file name/))
            end
          end
        end
      end
    end
  end
end
