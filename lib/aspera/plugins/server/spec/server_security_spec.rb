# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Security level of the commands of plugin server: URL scheme `local`, secret in deprecated option `ssh_options`, keys of option `ssh`,
# key paths of option `ssh_keys`, credentials of the operator used by `Net::SSH` (default keys, `~/.ssh/config`, agent).
# Full command line with a configuration file in a temporary home: no server is contacted.

require 'spec_helper'
require_relative '../../../cli/runner'
require_relative '../commands'
require 'securerandom'
require 'fileutils'
require 'tmpdir'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Server::Commands) do
      let(:secret) { SecureRandom.hex(16) }
      let(:home) { Dir.mktmpdir }
      let(:key_file) { File.join(home, 'key_file').tap { |path| File.write(path, 'not a key') } }
      let(:presets) do
        {
          'config'  => {'version' => VERSION},
          'srv'     => {'url' => 'ssh://server.example.com:33001', 'username' => 'user1', 'ssh_options' => {'password' => secret}},
          'srv_key' => {'url' => 'ssh://server.example.com:33001', 'username' => 'user1', 'ssh_keys' => [key_file], 'ssh' => {'use_agent' => true}},
          'srv_old' => {'url' => 'ssh://server.example.com:33001', 'username' => 'user1', 'ssh_options' => {'keys' => [key_file], 'key_data' => ['not a key']}}
        }
      end

      before do
        File.write(File.join(home, 'config.yaml'), presets.to_yaml)
        stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
      end

      after do
        Security.instance.reset
        FileUtils.rm_rf(home)
      end

      # @param level [String] Security level
      # @return [Result] result of the command line
      def run(level, *argv)
        Runner.new([*argv, "--security.level=#{level}", '--version-check-days=0']).run_with_result
      end

      # @return [String] message of the error of the command line, empty if none
      def error_message(*argv)
        run(*argv)
        ''
      rescue StandardError => e
        e.message
      end

      describe 'URL scheme https with a token' do
        it 'transfers with Web Socket, with the user of option username, else the one of access keys' do
          url = ['server', 'download', '/file', '--url=https://server.example.com:9443', '--ts.token=<TOKEN>', '--dry-run=yes']
          expected = {'remote_host' => 'server.example.com', 'wss_enabled' => true, 'wss_port' => 9443}
          expect(run('low', *url).data).to(include(expected.merge('remote_user' => 'xfer')))
          expect(run('low', *url, '--username=user1').data).to(include(expected.merge('remote_user' => 'user1')))
          expect(run('low', *url, '--ts.remote_user=user2').data).to(include(expected.merge('remote_user' => 'user2')))
        end
      end

      describe 'URL scheme local' do
        it 'is refused at level high' do
          expect { run('high', 'server', 'health', '--url=local:', '--username=user1') }.to(raise_error(BadArgument, /URL scheme local: disabled by security level high/))
        end

        it 'is refused at level medium' do
          expect { run('medium', 'server', 'health', '--url=local:', '--username=user1') }.to(raise_error(BadArgument, /URL scheme local: disabled by security level medium/))
        end
      end

      # Options given to Net::SSH by a command, without connection
      # @return [Hash] options of `Net::SSH.start`
      def net_ssh_options(*argv)
        captured = nil
        allow(Aspera::Ssh).to(receive(:new)) do |_host, _user, ssh_options|
          captured = ssh_options
          raise Aspera::Ssh::Error, 'no connection in test'
        end
        message = error_message(*argv, 'ls', '/')
        raise message if captured.nil?
        captured
      end

      describe 'option ssh' do
        it 'accepts a key of the schema at level high' do
          expect(net_ssh_options('high', 'server', '--url=ssh://server.example.com:33001', '--username=user1', '--password=x', '--ssh.timeout=5'))
            .to(include(timeout: 5))
        end

        %w[medium high].each do |level|
          it "refuses a key not in the schema at level #{level}" do
            expect { run(level, 'server', 'ls', '/', '--url=ssh://server.example.com:33001', '--username=user1', '--password=x', '--ssh.proxy=x') }
              .to(raise_error(BadArgument, /option ssh.proxy: disabled by security level #{level}/))
          end

          it "refuses key use_agent at level #{level}" do
            expect { run(level, 'server', 'ls', '/', '--url=ssh://server.example.com:33001', '--username=user1', '--password=x', '--ssh.use_agent=yes') }
              .to(raise_error(BadArgument, /option ssh.use_agent: disabled by security level #{level}/))
          end
        end

        it 'refuses key password at level low' do
          expect { run('low', 'server', 'ls', '/', '--url=ssh://server.example.com:33001', '--username=user1', '--ssh.password=x') }
            .to(raise_error(BadArgument, 'option ssh: key password: use option password'))
        end
      end

      describe 'credentials of the operator' do
        it 'are not used with a URL of the client at level high' do
          expect(net_ssh_options('high', 'server', '--url=ssh://server.example.com:33001', '--username=user1', '--password=x'))
            .to(include(config: false, use_agent: false, keys: []))
        end

        it 'drop keys of deprecated option ssh_options of a preset with a URL of the client at level high' do
          opts = net_ssh_options('high', 'server', '--preset=srv_old', '--url=ssh://other.example.com:33001', '--password=x')
          expect(opts).to(include(keys: [], config: false, use_agent: false))
          expect(opts).not_to(have_key(:key_data))
        end

        it 'are used at level low' do
          expect(net_ssh_options('low', 'server', '--url=ssh://server.example.com:33001', '--username=user1', '--password=x').keys)
            .not_to(include(:config, :keys))
        end

        it 'are used with the URL of a preset at level high' do
          opts = net_ssh_options('high', 'server', '--preset=srv_key')
          expect(opts).to(include(use_agent: true, keys: [File.expand_path(key_file)]))
          expect(opts).not_to(have_key(:config))
        end
      end

      describe 'option ssh_keys' do
        it 'refuses a key path of the client at level high' do
          expect { run('high', 'server', 'ls', '/', '--url=ssh://server.example.com:33001', '--username=user1', "--ssh-keys=@list:,#{key_file}") }
            .to(raise_error(BadArgument, /reading files is disabled by security level high/))
        end

        it 'refuses a key path of the client outside of allowed_paths at level medium' do
          expect { run('medium', 'server', 'ls', '/', '--url=ssh://server.example.com:33001', '--username=user1', "--ssh-keys=@list:,#{key_file}") }
            .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
        end

        it 'accepts a key path of the client in allowed_paths at level medium' do
          opts = net_ssh_options('medium', 'server', '--url=ssh://server.example.com:33001', '--username=user1', "--ssh-keys=@list:,#{key_file}", "--security.allowed_paths=@list:,#{home}")
          expect(opts).to(include(keys: [File.realpath(key_file)], config: false, use_agent: false))
        end

        it 'accepts a key path of the configuration with the URL of the preset at level high' do
          expect(net_ssh_options('high', 'server', '--preset=srv_key')).to(include(keys: [File.expand_path(key_file)]))
        end

        it 'refuses a key path of the configuration with another URL at level high' do
          expect { run('high', 'server', 'ls', '/', '--preset=srv_key', '--url=ssh://elsewhere.example.com:33001') }
            .to(raise_error(BadArgument, /option ssh_keys: a secret of the configuration cannot be sent to a URL that is not in the configuration at security level high/))
        end
      end

      describe 'deprecated option ssh_options' do
        it 'sends the secret of a preset to the URL of the preset' do
          # the SSH connection fails (no server): the error is not the refusal of the secret
          expect(error_message('high', 'server', 'health', '--preset=srv')).not_to(match(/a secret of the configuration cannot be sent/))
        end

        it 'refuses the secret of a preset with another URL at level high' do
          expect { run('high', 'server', 'health', '--preset=srv', '--url=ssh://elsewhere.example.com:33001') }
            .to(raise_error(BadArgument, /option ssh_options: password: a secret of the configuration cannot be sent to a URL that is not in the configuration at security level high/))
        end
      end
    end
  end
end
