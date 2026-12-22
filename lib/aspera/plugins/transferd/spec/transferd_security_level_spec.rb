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
        [[:install], %i[service install], %i[service configure], %i[service uninstall], %i[service use]].each do |path|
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
