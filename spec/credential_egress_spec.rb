# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Security levels `medium` and `high`: secrets of the configuration are checked where they leave (REST and OAuth), against the real host of the request.
# See `credential_host_spec.rb` for the checks where they come in.

require_relative '../lib/aspera/cli/test_kit'
require_relative '../lib/aspera/cli/runner'
require 'openssl'
require 'securerandom'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe('Secrets of the configuration at the REST and OAuth exits') do
      include TestKit

      refused = /cannot be sent to .+ at security level/
      client_url = 'https://elsewhere.example.net'
      # Name of a secret => value, made when used
      secrets = Hash.new { |values, name| values[name] = SecureRandom.alphanumeric(24) }
      key = OpenSSL::PKey::RSA.new(2048)
      # Password that is also a common word
      word = 'files'
      basic = ->(url, name) { {'url' => url, 'username' => 'user1', 'password' => secrets[name]} }
      jwt = ->(url, name) { {'url' => url, 'auth' => 'jwt', 'client_id' => 'id1', 'client_secret' => secrets[name], 'username' => 'me@example.com'} }
      presets = {
        'config'     => {'version' => VERSION},
        'node'       => basic.call('https://node.example.com:9092', :node),
        'node2'      => basic.call('https://node2.example.com:9092', :node2),
        'short'      => basic.call('https://short.example.com', :short).merge('password' => word),
        'f5'         => jwt.call('https://f5.example.com/aspera/faspex', :f5).merge('private_key' => key.to_pem),
        'f5locked'   => jwt.call('https://f5.example.com/aspera/faspex', :f5)
          .merge('private_key' => key.to_pem(OpenSSL::Cipher.new('aes-256-cbc'), secrets[:passphrase]), 'passphrase' => secrets[:passphrase]),
        'aoc'        => jwt.call('https://org.ibmaspera.com', :aoc).merge('private_key' => key.to_pem),
        'shares'     => basic.call('https://shares.example.com', :shares),
        'console'    => basic.call('https://console.example.com/aspera/console', :console),
        'orch'       => basic.call('https://orch.example.com/aspera/orchestrator', :orch),
        'alee'       => {'username' => 'entitlement1', 'password' => secrets[:alee]},
        'ats'        => {'ats_key' => 'ats_1', 'ats_secret' => secrets[:ats]},
        'ats_ibm'    => {'ibm_api_key' => secrets[:ats_ibm]},
        'cos'        => {'bucket' => 'b', 'endpoint' => 'https://s3.example.com', 'apikey' => secrets[:cos], 'crn' => "crn:v1:#{SecureRandom.hex(8)}"},
        'cos_region' => {
          'bucket' => 'b', 'region' => 'eu-de',
          'service_credentials' => {'apikey' => secrets[:cos_region], 'resource_instance_id' => "crn:v1:#{SecureRandom.hex(8)}", 'endpoints' => 'https://endpoints.example.com/v2'}
        },
        'mail'       => {
          'smtp' => {
            'server' => 'smtp.example.com', 'from_email' => 'a@example.com', 'auth' => 'xoauth2', 'username' => 'a@example.com',
            'oauth'  => {
              'base_url' => 'https://login.example.com/t', 'grant_method' => 'generic', 'grant_type' => 'client_credentials',
              'auth'     => {'type' => 'basic', 'username' => 'id1', 'password' => secrets[:mail]}
            }
          }
        }
      }.freeze
      own = %w[--username=user1 --password=own]
      levels = %w[medium high]

      before do
        Security.instance.reset
        File.write(config_file, presets.to_yaml)
        http_answers { |request| answer(request.url.to_s) }
      end

      after { Security.instance.reset }

      def config_file = File.join(home, 'config.yaml')

      # Answers of the servers: enough to get a token, and the node of Aspera on Cloud
      def answer(url)
        case url
        when %r{\Ahttps://org\.[^/]+/?\z} then http_response('', status: 302, headers: {'Location' => "#{url.chomp('/')}/auth/oauth2/org/login?x=1"})
        when %r{/login\?x=1} then http_response('', headers: {'Content-Type' => 'text/html'})
        when /token|authorize/ then {'access_token' => SecureRandom.hex(20), 'expires_in' => 3600, 'token_type' => 'Bearer'}
        when %r{/self} then {'id' => '1', 'email' => 'me@example.com', 'default_workspace_id' => '2', 'read_only_home_node_id' => '3', 'read_only_home_file_id' => '4'}
        when %r{/workspaces} then {'id' => '2', 'name' => 'w', 'node_id' => '3', 'home_file_id' => '4', 'home_node_id' => '3'}
        when %r{/nodes} then {'id' => '3', 'url' => 'https://node3.example.org:443', 'access_key' => 'ak', 'name' => 'n'}
        when %r{\Ahttps://endpoints\.} then {'service-endpoints' => {'regional' => {'eu-de' => {'public' => {'eu-de' => 's3.eu-de.example.org'}}}}}
        else {'data' => []}
        end
      end

      # @return [String] Message of the error of the command, empty if none (another error than a refusal can come from the fake answers)
      def message_of(argv, level: 'high')
        Runner.new([*argv, "--security.level=#{level}", '--version-check-days=0', '--progress-bar=no', '--cache-tokens=no', '--ui.interactive=no'], main_folder: home, config_file: config_file).run_with_result
        ''
      rescue StandardError => e
        e.message
      end

      # @return [Array<String>] Hosts that received a request
      def hosts = http_requests.map { |request| URI.parse(request.url.to_s).host }.uniq

      # The checks where the secrets come in are off: the exit is the only one
      def exit_only
        allow(Security.instance).to(receive(:check_credential_host))
        allow(Security.instance).to(receive(:check_credentials_in))
      end

      # Command => host that receives a secret of the configuration
      {
        %w[node -Pnode info]                                                                         => 'node.example.com',
        %w[node -Pnode --url=https://node.example.com:9092 info]                                     => 'node.example.com',
        # the URL of a preset, the secret of another one
        %w[node --url=@preset:node2.url --username=user1 --password=@preset:node.password info]      => 'node2.example.com',
        %w[node -Pnode access_keys create @: id=k secret=@preset:node2.password]                     => 'node.example.com',
        %w[faspex5 -Pf5 packages list]                                                               => 'f5.example.com',
        %w[faspex5 -Pf5locked packages list]                                                         => 'f5.example.com',
        %w[shares -Pshares files browse /]                                                           => 'shares.example.com',
        %w[console -Pconsole transfer current list]                                                  => 'console.example.com',
        %w[orchestrator -Porch workflows list]                                                       => 'orch.example.com',
        %w[config email_test -Pmail --notify.to=x@example.com]                                       => 'login.example.com',
        # derived from the URL of the organization
        %w[aoc -Paoc user profile show]                                                              => 'api.ibmaspera.com',
        # hosts of the products, not in the configuration
        %w[alee -Palee entitlement]                                                                  => 'api.ibmaspera.com',
        %w[ats -Pats access_key list]                                                                => 'ats.aspera.io',
        %w[ats -Pats_ibm api_key instances]                                                          => 'iam.bluemix.net',
        %w[cos -Pcos ls /]                                                                           => 'iam.cloud.ibm.com',
        # the endpoint of the region, given by the service, receives the CRN, which is an identifier
        %w[cos -Pcos_region ls /]                                                                    => 'iam.cloud.ibm.com'
      }.each do |argv, host|
        it "accepts #{argv.join(' ')}" do
          expect(message_of(argv)).not_to(match(refused))
          expect(hosts).to(include(host))
        end
      end

      it 'accepts the own secrets of the client, sent to its URL' do
        expect(message_of(['node', "--url=#{client_url}", '--username=user1', "--password=#{SecureRandom.hex(16)}", 'info'])).not_to(match(refused))
        expect(hosts).to(eq(['elsewhere.example.net']))
      end

      it 'accepts a word of a request that is also a short password of the configuration' do
        expect(message_of(['node', '-Pshort', "--url=#{client_url}", *own, 'browse', '/files'])).not_to(match(refused))
        expect(hosts).to(eq(['elsewhere.example.net']))
      end

      context 'with a secret that the checks of options and arguments do not see' do
        {
          'argument, in the body'        => ['node', "--url=#{client_url}", *own, 'browse', '@preset:node.password'],
          'argument, in the path'        => ['node', "--url=#{client_url}", *own, 'access_keys', 'show', '@preset:node.password'],
          'key that is not a secret'     => ['node', "--url=#{client_url}", *own, 'access_keys', 'create', '@:', 'name=@preset:node.password'],
          'query'                        => ['node', "--url=#{client_url}", *own, 'access_keys', 'list', '--query=@:', 'x=@preset:node.password'],
          'user name'                    => ['node', "--url=#{client_url}", '--username=@preset:node.password', '--password=own', 'info']
        }.each do |name, argv|
          it "refuses it: #{name}" do
            levels.each do |level|
              message = message_of(argv, level: level)
              expect(message).to(include("a secret of the configuration cannot be sent to #{client_url}", "at security level #{level}"))
              expect(message).not_to(include(secrets[:node]))
            end
            expect(hosts).to(be_empty)
          end

          it "sends it at level low: #{name}" do
            expect(message_of(argv, level: 'low')).not_to(match(refused))
            expect(hosts).to(eq(['elsewhere.example.net']))
          end
        end
      end

      # SSH and SMTP: only the host is compared
      context 'with SSH and SMTP, without the checks of options and arguments' do
        # Hosts of the connections
        let(:connected) { [] }

        before do
          # Loaded by the commands when they are used: before they are simulated
          require 'net/smtp'
          require 'net/ssh'
          exit_only
          allow(Net::SSH).to(receive(:start)) { |host, *| connected.push(host); raise Error, 'no connection in test' } # rubocop:disable Style/Semicolon
          allow(Net::SMTP).to(receive(:new)) { |host, *| connected.push(host); raise Error, 'no connection in test' } # rubocop:disable Style/Semicolon
          File.write(File.join(home, 'ssh_key'), key.to_pem)
          server = {'url' => 'https://srv.example.com:33001', 'username' => 'user1'}
          File.write(config_file, presets.merge(
            'srv'     => server.merge('password' => secrets[:srv]),
            'srv_key' => server.merge('ssh_keys' => [File.join(home, 'ssh_key')]),
            'smtp'    => {'smtp' => {'server' => 'smtp.example.com', 'username' => 'a@example.com', 'password' => secrets[:smtp]}, 'notify' => {'to' => 'b@example.com'}}
          ).to_yaml)
        end

        {
          # the scheme of the URL is not the one of the connection
          %w[server -Psrv ls /]        => 'srv.example.com',
          %w[server -Psrv_key ls /]    => 'srv.example.com',
          %w[config email_test -Psmtp] => 'smtp.example.com'
        }.each do |argv, host|
          it "accepts #{argv.join(' ')}" do
            expect(message_of(argv)).not_to(match(refused))
            expect(connected).to(eq([host]))
          end
        end

        {
          'SSH password'       => %w[server -Psrv --url=ssh://elsewhere.example.net ls /],
          'SSH key that signs' => %w[server -Psrv_key --url=ssh://elsewhere.example.net ls /],
          'argument over SSH'  => %w[server --url=ssh://elsewhere.example.net --username=user1 --password=own ls @preset:srv.password],
          'SMTP password'      => %w[config email_test -Psmtp --smtp.server=elsewhere.example.net]
        }.each do |name, argv|
          it "refuses a host of the client: #{name}" do
            expect(message_of(argv)).to(match(refused))
            expect(connected).to(be_empty)
          end
        end
      end

      # `cos --endpoint=<URL>` is not in the list: the endpoint receives a token, obtained with the secret (checked only for the option)
      context 'without the checks of options and arguments' do
        before { exit_only }

        {
          'password'                 => [['node', '-Pnode', "--url=#{client_url}", 'info'], []],
          'password by reference'    => [['node', "--url=#{client_url}", '--username=user1', '--password=@preset:node.password', 'info'], []],
          'other scheme'             => [%w[node -Pnode --url=http://node.example.com:9092 info], []],
          'other port'               => [%w[node -Pnode --url=https://node.example.com:443 info], []],
          'key that signs'           => [['faspex5', '-Pf5', "--url=#{client_url}/aspera/faspex", 'packages', 'list'], []],
          'encrypted key that signs' => [['faspex5', '-Pf5locked', "--url=#{client_url}/aspera/faspex", 'packages', 'list'], []],
          'IAM API key'              => [['cos', '-Pcos', "--identity=#{client_url}", 'ls', '/'], []],
          'secret of the OAuth of smtp' => [['config', 'email_test', '-Pmail', '--notify.to=x@example.com', "--smtp.oauth.base_url=#{client_url}"], []],
          # the domain comes from a URL that is not in the configuration: only the page of the organization is read, without secret
          'organization of Aspera on Cloud' => [%w[aoc -Paoc --url=https://org.example.net user profile show], ['org.example.net']]
        }.each do |name, (argv, contacted)|
          it "refuses a URL of the client: #{name}" do
            expect(message_of(argv)).to(match(refused))
            expect(hosts).to(eq(contacted))
          end
        end
      end
    end
  end
end
