# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Security level of the commands of plugin server: URL scheme `local`, secret in option `ssh_options`.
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
      let(:presets) do
        {
          'config' => {'version' => VERSION},
          'srv'    => {'url' => 'ssh://server.example.com:33001', 'username' => 'user1', 'ssh_options' => {'password' => secret}}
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

      describe 'URL scheme local' do
        it 'is refused at level high' do
          expect { run('high', 'server', 'health', '--url=local:', '--username=user1') }.to(raise_error(BadArgument, /URL scheme local: disabled by security level high/))
        end

        it 'is refused at level medium' do
          expect { run('medium', 'server', 'health', '--url=local:', '--username=user1') }.to(raise_error(BadArgument, /URL scheme local: disabled by security level medium/))
        end
      end

      describe 'option ssh_options' do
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
