# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Option `secret` (secret of an access key) is sent to the URL of the access key, which may come from a server (e.g. the URL of a node returned by
# Aspera on Cloud, that a client can change), not to option `url`: at levels `medium` and `high`, a secret of the configuration goes only to a URL of the configuration.

require_relative '../lib/aspera/cli/secret_finder'
require_relative '../lib/aspera/cli/preset_manager'
require_relative '../lib/aspera/cli/security'
require_relative '../lib/aspera/cli/option/value'
require_relative '../lib/aspera/plugins/aoc/api'
require 'securerandom'
require 'base64'
require 'tmpdir'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe(SecretFinder) do
      subject(:finder) { described_class.new(options, presets) }

      let(:secret) { SecureRandom.hex(16) }
      let(:org_url) { 'https://org.example.com' }
      let(:node_url) { 'https://node.example.com' }
      let(:client_url) { 'https://elsewhere.example.com' }
      # Source and value of option `secret`, and of option `url`
      let(:secret_source) { :preset }
      let(:secret_value) { secret }
      let(:url_value) { org_url }
      let(:url_source) { :preset }
      let(:presets) { instance_double(PresetManager) }
      let(:options) do
        secret_option = instance_double(Option::Value, source: secret_source)
        url_option = instance_double(Option::Value, source: url_source, value: url_value)
        double('options').tap do |o|
          allow(o).to(receive(:option_def).with(:secret).and_return(secret_option))
          allow(o).to(receive(:option_def).with(:url).and_return(url_option))
          allow(o).to(receive(:get_option).with(:secret).and_return(secret_value))
          allow(o).to(receive(:option_declared?).with(:url).and_return(true))
        end
      end
      let(:refused) { /option secret \(access key ak1 at #{client_url}\): a secret of the configuration cannot be sent to a URL that is not in the configuration at security level high: set option secret to PRESET/ }

      # The configuration of the server: the secret and the URLs of its presets
      before { Security.instance.add_configured({'url' => org_url, 'secret' => secret, 'node' => {'url' => node_url}}) }

      after { Security.instance.reset }

      def at(level) = Security.instance.options = {'level' => level}

      it 'returns the secret for any URL at level low' do
        expect(finder.lookup(url: client_url, username: 'ak1')).to(eq(secret))
      end

      it 'refuses, at levels medium and high, a secret of the configuration for a URL that is not in the configuration' do
        at('medium')
        expect { finder.lookup(url: client_url, username: 'ak1') }.to(raise_error(BadArgument, /security level medium/))
        at('high')
        expect { finder.lookup(url: client_url, username: 'ak1') }.to(raise_error(BadArgument, refused))
      end

      it 'returns a secret of the configuration for a URL of the configuration' do
        at('high')
        expect(finder.lookup(url: node_url, username: 'ak1')).to(eq(secret))
      end

      it 'returns a secret of the configuration for a URL fixed by the code' do
        at('high')
        expect(finder.lookup(url: client_url, username: 'ak1', url_source: :code)).to(eq(secret))
      end

      context 'with a URL given by the client' do
        let(:url_value) { "#{client_url}/" }
        let(:url_source) { :cmdline }

        it 'refuses a secret of the configuration for option url given by the client, also normalized' do
          at('high')
          expect { finder.lookup(url: client_url, username: 'ak1') }.to(raise_error(BadArgument, refused))
        end
      end

      context 'with option url set in the environment' do
        let(:url_value) { "#{client_url}/" }
        let(:url_source) { :env }

        it 'returns a secret of the configuration for option url of the operator, normalized as the base URL of an API' do
          at('high')
          expect(finder.lookup(url: client_url, username: 'ak1')).to(eq(secret))
        end
      end

      context 'with the secret of the client' do
        let(:secret_value) { SecureRandom.hex(16) }
        let(:secret_source) { :cmdline }

        it 'returns it for any URL' do
          at('high')
          expect(finder.lookup(url: client_url, username: 'ak1')).to(eq(secret_value))
        end
      end

      context 'with value PRESET' do
        let(:secret_value) { SecretFinder::PRESET_MAGIC }

        it 'returns the password of the preset with the URL and the access key' do
          at('high')
          allow(presets).to(receive(:lookup_preset_name).with(url: client_url, username: 'ak1').and_return('node1'))
          allow(presets).to(receive(:read_key).with('node1', 'password').and_return(secret))
          expect(finder.lookup(url: client_url, username: 'ak1')).to(eq(secret))
        end

        it 'returns nil when no preset has them' do
          allow(presets).to(receive(:lookup_preset_name).and_return(nil))
          expect(finder.lookup(url: client_url, username: 'ak1')).to(be_nil)
        end

        context 'with a preset of the configuration file' do
          let(:presets) { PresetManager.new(config_file: File.join(@dir, 'config.yaml')) }
          let(:preset_secret) { SecureRandom.hex(16) }

          around do |example|
            Dir.mktmpdir do |dir|
              @dir = dir
              File.write(File.join(dir, 'config.yaml'), {
                'config' => {'version' => '1'},
                'node1'  => {
                  'url'      => "#{client_url}/",
                  'username' => 'ak1',
                  'password' => "@base64:#{Base64.strict_encode64(preset_secret)}",
                  'ts'       => {'remote_host' => 'transfer.elsewhere.example.com'}
                }
              }.to_yaml)
              example.run
            end
          end

          it 'evaluates the password as the preset read by name, and declares it and the hosts of the preset as read from the configuration' do
            expect(finder.lookup(url: client_url, username: 'ak1')).to(eq(preset_secret))
            expect(Security.instance.configured?(preset_secret)).to(be(true))
            at('high')
            finder.check_sent_to(secret: preset_secret, host: 'transfer.elsewhere.example.com', what: 'what', hint: 'hint')
            expect { finder.check_sent_to(secret: preset_secret, host: 'other.example.com', what: 'what', hint: 'hint') }.to(raise_error(BadArgument))
          end
        end
      end

      describe '#check_sent_to' do
        let(:host) { 'transfer.elsewhere.example.com' }
        let(:refused_host) { /what: a secret of the configuration cannot be sent to a URL that is not in the configuration at security level high: hint/ }

        it 'refuses at level high a secret of the configuration for a host that is not in the configuration' do
          at('high')
          expect { finder.check_sent_to(secret: secret, host: host, what: 'what', hint: 'hint') }.to(raise_error(BadArgument, refused_host))
        end

        it 'accepts a host of the configuration, and any host at level low' do
          finder.check_sent_to(secret: secret, host: host, what: 'what', hint: 'hint')
          at('high')
          Security.instance.add_configured({'ts' => {'remote_host' => host}})
          finder.check_sent_to(secret: secret, host: host, what: 'what', hint: 'hint')
        end

        it 'accepts a secret of the client' do
          at('high')
          finder.check_sent_to(secret: SecureRandom.hex(16), host: host, what: 'what', hint: 'hint')
        end
      end

      describe 'Aspera::Plugins::Aoc::Api#node_api_from' do
        # AoC API: the URL of the node is the one that AoC returns, e.g. changed by a client with `aoc admin node modify`
        let(:node_info) { {'url' => client_url, 'access_key' => 'ak1'} }
        let(:aoc) do
          api = Aspera::Plugins::Aoc::Api.allocate
          api.instance_variable_set(:@auth_params, {type: :oauth2, grant_method: :jwt, params: {scope: 'user:all'}})
          api.instance_variable_set(:@secret_finder, finder)
          allow(api).to(receive(:read).with('nodes/n1').and_return(node_info))
          allow(api).to(receive(:add_ts_tags))
          api
        end

        it 'does not send a secret of the configuration to the URL of a node that is not in the configuration' do
          at('high')
          expect { aoc.node_api_from(node_id: 'n1', scope: Aspera::Plugins::Node::Api::Scope::ADMIN) }.to(raise_error(BadArgument, refused))
        end

        it 'sends it at level low' do
          expect(aoc.node_api_from(node_id: 'n1', scope: Aspera::Plugins::Node::Api::Scope::ADMIN).auth_params).to(include(type: :basic, username: 'ak1', password: secret))
        end

        # The token of the transfers (Basic: access key and secret) goes to the transfer endpoint of the node, given by AoC
        context 'with a transfer endpoint' do
          let(:transfer_host) { 'transfer.elsewhere.example.com' }
          let(:node_info) { {'url' => node_url, 'access_key' => 'ak1', 'name' => 'node1', 'transfer_url' => transfer_host} }
          let(:refused_endpoint) do
            /token of the transfers of node node1 \(Basic authentication with access key ak1\) to #{transfer_host}: a secret of the configuration cannot be sent .* security level high: set ts.remote_host=#{transfer_host} in the preset of the node/
          end

          # @return [Hash] Transfer spec of a node of AoC
          def transfer_spec
            node = aoc.node_api_from(node_id: 'n1', scope: Aspera::Plugins::Node::Api::Scope::ADMIN)
            allow(node).to(receive(:read).with('info').and_return({}))
            node.transfer_spec_gen4('f1', Aspera::Transfer::Spec::DIRECTION_SEND)
          end

          it 'does not send a secret of the configuration to a transfer endpoint that is not in the configuration' do
            at('high')
            expect { transfer_spec }.to(raise_error(BadArgument, refused_endpoint))
          end

          it 'sends it to a transfer endpoint of the configuration, and to any at level low' do
            expect(transfer_spec).to(include('remote_host' => transfer_host, 'token' => Aspera::Rest.basic_authorization('ak1', secret)))
            at('high')
            Security.instance.add_configured({'ts' => {'remote_host' => transfer_host}})
            expect(transfer_spec['remote_host']).to(eq(transfer_host))
          end

          context 'with the host of the node' do
            let(:transfer_host) { 'NODE.example.com' }

            it 'sends it' do
              at('high')
              expect(transfer_spec['remote_host']).to(eq(transfer_host))
            end
          end

          it 'does not check a bearer token' do
            at('high')
            expect(aoc.check_token_receiver(node_info: node_info, secret: nil, receiver: transfer_host, hint: 'hint')).to(be_nil)
          end
        end
      end
    end
  end
end
