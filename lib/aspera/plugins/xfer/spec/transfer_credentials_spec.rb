# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Xfer::Commands::TransferCredentials: secrets of a transfer spec, and options `ts` and `transfer` of a client.

require_relative '../commands/transfer_credentials'
require 'securerandom'

module Aspera
  module Plugins
    module Xfer
      RSpec.describe(Commands::TransferCredentials) do
        let(:security) { Cli::Security.instance }

        after { security.reset }

        # Option `ts` merged into the transfer spec of a command
        describe '.check_transfer_host' do
          let(:application_spec) { {'remote_host' => 'server.example.com', 'remote_password' => SecureRandom.hex(16)} }

          def check(user_spec, level: 'high', spec: application_spec)
            security.options = {'level' => level}
            described_class.check_transfer_host(spec.merge(user_spec), user_spec, application_host: spec['remote_host'])
          end

          it 'refuses another host for the credentials of the command, at level medium and high' do
            %w[medium high].each do |level|
              expect { check({'remote_host' => 'elsewhere.example.com'}, level: level) }
                .to(raise_error(Cli::BadArgument, /option ts: remote_host: the credentials of the transfer \(remote_password\) cannot be sent to a host that is not in the configuration at security level #{level}/))
            end
            expect { check({'remote_host' => 'elsewhere.example.com'}, spec: {'remote_host' => 'server.example.com', 'token' => 'Bearer x'}) }.to(raise_error(Cli::BadArgument, /\(token\)/))
          end

          it 'allows the host of the command, a host of the configuration, the credentials of the client, a transfer spec without credentials, and level low' do
            expect { check({'remote_host' => 'server.example.com'}) }.not_to(raise_error)
            expect { check({}) }.not_to(raise_error)
            expect { check({'remote_host' => 'elsewhere.example.com', 'remote_password' => SecureRandom.hex(16)}) }.not_to(raise_error)
            expect { check({'remote_host' => 'elsewhere.example.com'}, spec: {'remote_host' => 'server.example.com'}) }.not_to(raise_error)
            expect { check({'remote_host' => 'elsewhere.example.com'}, level: 'low') }.not_to(raise_error)
            security.add_configured('elsewhere.example.com')
            expect { check({'remote_host' => 'elsewhere.example.com'}) }.not_to(raise_error)
          end

          it 'refuses another host for a key file of the configuration: the key would authenticate to a host of the client' do
            key_path = '/keys/id_ed25519'
            security.add_configured(key_path)
            user_spec = {'remote_host' => 'elsewhere.example.com', 'ssh_private_key_path' => key_path}
            expect { check(user_spec, level: 'medium', spec: {'remote_host' => 'server.example.com'}) }
              .to(raise_error(Cli::BadArgument, /option ts: remote_host: the credentials of the transfer \(ssh_private_key_path\) cannot be sent/))
            security.add_configured('elsewhere.example.com')
            expect { check(user_spec, level: 'medium', spec: {'remote_host' => 'server.example.com'}) }.not_to(raise_error)
          end

          # A proxy of the client could intercept the credentials
          {
            'proxy'               => ['dnats://elsewhere.example.com:9092', 'dnats://elsewhere.example.com:9092'],
            'fasp_proxy'          => [{'address' => 'elsewhere.example.com', 'port' => 9092, 'username' => 'user1'}, 'elsewhere.example.com'],
            'http_fallback_proxy' => [{'url' => 'elsewhere.example.com:3128', 'username' => 'user1'}, 'elsewhere.example.com:3128'],
            'remote_hosts'        => [%w[server.example.com elsewhere.example.com], 'elsewhere.example.com']
          }.each do |name, (value, address)|
            it "refuses #{name} of the client for the credentials of the command, unless it is in the configuration" do
              expect { check({name => value}) }.to(raise_error(Cli::BadArgument, /option ts: #{name}: the credentials of the transfer \(remote_password\) cannot be sent/))
              expect { check({name => value}, level: 'low') }.not_to(raise_error)
              expect { check({name => value, 'remote_password' => SecureRandom.hex(16)}) }.not_to(raise_error)
              expect { check({name => nil}) }.not_to(raise_error)
              security.add_configured(address)
              expect { check({name => value}) }.not_to(raise_error)
            end
          end
        end

        # Last check: the values of the configuration, under any name
        describe '.check_egress' do
          let(:secret) { security.add_configured(SecureRandom.hex(16), key: 'password') }
          let(:levels) { %w[medium high] }

          def check(transfer_spec, level: 'high', application_host: nil)
            security.options = {'level' => level}
            described_class.check_egress({'remote_host' => 'elsewhere.example.com', **transfer_spec}, application_host: application_host)
          end

          it 'refuses a secret of the configuration in any parameter, for a host that is not in the configuration' do
            {'remote_password' => secret, 'token' => "Basic #{["user:#{secret}"].pack('m0')}", 'cookie' => secret, 'tags' => {'a' => [secret]}, 'paths' => [{'source' => "/#{secret}"}]}.each do |name, value|
              levels.each { |level| expect { check({name => value}, level: level) }.to(raise_error(Cli::BadArgument, /ts\.#{name}.*cannot be sent to elsewhere.example.com/)) }
              expect { check({name => value}, level: 'low') }.not_to(raise_error)
            end
          end

          it 'accepts the host of the application, a host of the configuration, and the secrets of the client' do
            expect { check({'token' => secret}, application_host: 'elsewhere.example.com') }.not_to(raise_error)
            expect { check({'token' => SecureRandom.hex(16)}) }.not_to(raise_error)
            security.add_configured('ssh://elsewhere.example.com:33001')
            expect { check({'token' => secret}) }.not_to(raise_error)
          end

          it 'accepts a secret used by the agent only' do
            expect { check({'content_protection_password' => secret, 'password' => secret}) }.not_to(raise_error)
          end

          it 'refuses a proxy that is not in the configuration, for the secrets of the transfer and of the proxy' do
            app = {application_host: 'elsewhere.example.com'}
            expect { check({'token' => secret, 'proxy' => 'dnats://proxy.example.com:9092'}, **app) }.to(raise_error(Cli::BadArgument, %r{ts\.token.*cannot be sent to dnats://proxy.example.com:9092}))
            expect { check({'http_fallback_proxy' => {'url' => 'proxy.example.com:3128', 'password' => secret}}, **app) }.to(raise_error(Cli::BadArgument, /ts\.http_fallback_proxy\.password/))
            expect { check({'fasp_proxy' => {'host' => 'proxy.example.com', 'pass' => secret}}, **app) }.to(raise_error(Cli::BadArgument, /ts\.fasp_proxy\.pass/))
            security.add_configured({'proxy' => 'dnats://proxy.example.com:9092', 'http_fallback_proxy' => {'url' => 'proxy.example.com:3128'}, 'fasp_proxy' => {'host' => 'proxy.example.com'}})
            expect { check({'token' => secret, 'proxy' => 'dnats://proxy.example.com:9092', 'http_fallback_proxy' => {'url' => 'proxy.example.com:3128', 'password' => secret}}, **app) }.not_to(raise_error)
            expect { check({'fasp_proxy' => {'host' => 'proxy.example.com', 'pass' => secret}}, **app) }.not_to(raise_error)
          end
        end

        describe '.check_agent_url' do
          let(:application_spec) { {'remote_host' => 'server.example.com', 'token' => "Bearer #{SecureRandom.hex(8)}"} }

          def check(user_spec, level: 'high', spec: application_spec, agent_url: 'https://agent.example.com')
            security.options = {'level' => level}
            described_class.check_agent_url(spec.merge(user_spec), user_spec, agent_url: agent_url)
          end

          it 'refuses an agent URL of the client for the secrets of the command, at level medium and high' do
            %w[medium high].each do |level|
              expect { check({}, level: level) }
                .to(raise_error(Cli::BadArgument, /option transfer: url: the secrets of the transfer \(token\) cannot be sent to an agent that is not in the configuration at security level #{level}/))
            end
            expect { check({}, spec: {'remote_host' => 'server.example.com', 'remote_password' => SecureRandom.hex(8), 'ssh_private_key' => SecureRandom.hex(8)}) }
              .to(raise_error(Cli::BadArgument, /\(remote_password, ssh_private_key\)/))
          end

          it 'refuses an agent URL of the client for the secrets of the configuration in option ts' do
            proxy_password = security.add_configured(SecureRandom.hex(8))
            expect { check({'http_fallback_proxy' => {'url' => 'http://proxy.example.com', 'password' => proxy_password}}, spec: {}) }
              .to(raise_error(Cli::BadArgument, /\(http_fallback_proxy\.password\)/))
            expect { check({'content_protection_password' => security.add_configured(SecureRandom.hex(8))}, spec: {}) }.to(raise_error(Cli::BadArgument, /\(content_protection_password\)/))
          end

          it 'allows an agent URL of the configuration, the secrets of the client, a transfer spec without secrets, no agent URL, and level low' do
            expect { check({}, level: 'low') }.not_to(raise_error)
            expect { check({}, agent_url: nil) }.not_to(raise_error)
            expect { check({}, spec: {'remote_host' => 'server.example.com', 'cookie' => 'aspera.app'}) }.not_to(raise_error)
            expect { check({'token' => "Bearer #{SecureRandom.hex(8)}"}) }.not_to(raise_error)
            expect { check({'http_fallback_proxy' => {'url' => 'http://proxy.example.com', 'password' => SecureRandom.hex(8)}}, spec: {}) }.not_to(raise_error)
            security.add_configured('https://agent.example.com')
            expect { check({}) }.not_to(raise_error)
          end
        end
      end
    end
  end
end
