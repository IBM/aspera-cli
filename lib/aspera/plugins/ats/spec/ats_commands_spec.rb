# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands of plugin ats: the requests sent to ATS and IBM Cloud, which are answered by the examples.
# cspell:ignore trustpolicy

require 'spec_helper'
require 'aspera/cli/test_kit'
require 'securerandom'
require 'uri'
require_relative '../commands'

RSpec.describe(Aspera::Plugins::Ats::Commands) do
  include Aspera::Cli::TestKit

  # A plugin of the gem: no plugin folder to add
  def plugin_folders = []

  let(:ats) { 'https://ats.aspera.io' }
  # Generated: the specs hold no secret
  let(:ats_secret) { SecureRandom.hex(8) }
  let(:api_key) { SecureRandom.hex(8) }
  let(:iam_token) { SecureRandom.hex(8) }
  # Public list of servers, by cloud
  let(:servers) do
    {
      'AWS'       => [
        {'id' => 'aws-eu-west-1-ts-sl', 'cloud' => 'AWS', 'region' => 'eu-west-1', 'transfer_setup_url' => 'https://ats-aws.aspera.io:443'}
      ],
      'SOFTLAYER' => [
        {'id' => 'sl-ams-ts', 'cloud' => 'SOFTLAYER', 'region' => 'ams', 'transfer_setup_url' => 'https://ats-sl.aspera.io:443'},
        {'id' => 'sl-ams-s3', 'cloud' => 'SOFTLAYER', 'region' => 'ams', 'transfer_setup_url' => 'https://ats-sl-s3.aspera.io:443', 's3_authentication_endpoint' => 'https://s3.ams.example.com'}
      ]
    }
  end

  # @return [Array<String>] Method and URL of the requests, those of the public list of servers excluded
  def sent = http_requests.reject { |request| request.url.include?('/pub/v1/servers/') }.map { |request| "#{request.operation} #{request.url.delete_prefix(ats).sub(/\?.*/, '')}" }

  # @return [Aspera::Cli::Result] Result of command `ats <args>`
  def ats_command(*args) = ascli('ats', *args, '--ats-key=ats_key1', "--ats-secret=#{ats_secret}")

  # The public servers, and `answer` for the other requests
  def answer_with(&answer)
    http_answers do |request|
      cloud = request.path[%r{\A/pub/v1/servers/([A-Z]+)\z}, 1]
      next servers.fetch(cloud, []) unless cloud.nil?
      next http_response({'access_token' => iam_token, 'token_type' => 'Bearer', 'expires_in' => 3600}) if request.path.end_with?('/identity/token')
      answer&.call(request)
    end
  end

  describe 'cluster (public)' do
    before { answer_with }

    it 'lists the cloud providers without request' do
      expect(ascli('ats', 'cluster', 'clouds').data).to(include({'id' => :aws, 'name' => 'Amazon Web Services'}))
      expect(http_requests).to(be_empty)
    end

    it 'lists the servers of all clouds, without authentication' do
      expect(ascli('ats', 'cluster', 'list').data.map { |server| server['id'] }).to(eq(%w[aws-eu-west-1-ts-sl sl-ams-ts sl-ams-s3]))
      expect(http_requests.map(&:url)).to(include("#{ats}/pub/v1/servers/AWS", "#{ats}/pub/v1/servers/SOFTLAYER"))
      expect(http_requests.flat_map { |request| request.headers.keys }).not_to(include('authorization'))
    end

    it 'shows a server by its identifier' do
      expect(ascli('ats', 'cluster', 'show', 'sl-ams-ts').data['region']).to(eq('ams'))
    end

    it 'refuses an unknown identifier' do
      expect { ascli('ats', 'cluster', 'show', 'nowhere') }.to(raise_error(Aspera::Cli::BadIdentifier, /nowhere/))
    end

    it 'shows the server of a cloud and region' do
      answer_with { |request| {'id' => 'x'} if request.path.end_with?('/servers/AWS/eu-west-1') }
      expect(ascli('ats', 'cluster', 'show', '--cloud=aws', '--region=eu-west-1').data).to(eq({'id' => 'x'}))
    end

    it 'needs a server identifier, or cloud and region' do
      expect { ascli('ats', 'cluster', 'show') }.to(raise_error(Aspera::Cli::MissingArgument, /server_id/))
    end
  end

  describe 'access_key' do
    it 'lists with the ATS key, all on one page' do
      answer_with { {'data' => [{'id' => 'ak1'}]} }
      result = ats_command('access_key', 'list')
      expect(result.data).to(eq([{'id' => 'ak1'}]))
      expect(sent).to(eq(['GET /pub/v1/access_keys']))
      expect(http_requests.first.query).to(eq({'offset' => '0', 'max_results' => '1000'}))
      expect(http_requests.first.headers['authorization']).to(eq("Basic #{["ats_key1:#{ats_secret}"].pack('m0')}"))
    end

    it 'returns an empty list' do
      answer_with { {'data' => []} }
      expect(ats_command('access_key', 'list').data).to(eq([]))
    end

    it 'shows and deletes an access key' do
      answer_with { |request| request.operation.eql?('DELETE') ? http_response(nil, status: 204) : {'id' => 'ak1'} }
      expect(ats_command('access_key', 'show', 'ak1').data).to(eq({'id' => 'ak1'}))
      expect(ats_command('access_key', 'delete', 'ak1').data).to(eq('deleted ak1'))
      expect(sent).to(eq(['GET /pub/v1/access_keys/ak1', 'DELETE /pub/v1/access_keys/ak1']))
    end

    it 'modifies an access key' do
      answer_with { {} }
      expect(ats_command('access_key', 'modify', 'ak1', '@json:{"name":"new"}').data).to(eq('modified'))
      expect(sent).to(eq(['PUT /pub/v1/access_keys/ak1']))
      expect(http_requests.first.json).to(eq({'name' => 'new', 'id' => 'ak1'}))
    end

    {401 => /401|Unauthorized/, 404 => /404|Not Found/}.each do |status, message|
      it "fails on status #{status}" do
        answer_with { http_response({'error' => {'user_message' => 'refused'}}, status: status) }
        expect { ats_command('access_key', 'show', 'ak1') }.to(raise_error(Aspera::Rest::CallError, message))
      end
    end

    it 'creates an access key on the server of the cloud and region' do
      answer_with { |request| request.path.end_with?('/servers/AWS/eu-west-1') ? {'id' => 'ts1'} : {'id' => 'ak1'} }
      expect(ats_command('access_key', 'create', '@json:{"name":"n"}', '--cloud=aws', '--region=eu-west-1').data).to(eq({'id' => 'ak1'}))
      expect(sent.last).to(eq('POST /pub/v1/access_keys'))
      expect(http_requests.last.json).to(eq({'name' => 'n', 'transfer_server_id' => 'ts1'}))
    end

    it 'creates an access key on IBM Cloud storage on the server with an S3 endpoint' do
      answer_with { |request| request.path.end_with?('/servers/SOFTLAYER/ams') ? {'id' => 'sl-ams-ts', 'cloud' => 'SOFTLAYER', 'region' => 'ams'} : {'id' => 'ak1'} }
      ats_command('access_key', 'create', '@json:{"storage":{"type":"ibm-s3","bucket":"b"}}', '--cloud=softlayer', '--region=ams')
      expect(http_requests.last.json).to(eq({'transfer_server_id' => 'sl-ams-s3', 'storage' => {'type' => 'ibm-s3', 'bucket' => 'b', 'endpoint' => 'https://s3.ams.example.com'}}))
    end

    it 'takes the S3 endpoint of the server given by its identifier' do
      answer_with { {'id' => 'ak1'} }
      ats_command('access_key', 'create', '@json:{"transfer_server_id":"sl-ams-s3","storage":{"type":"ibm-s3"}}')
      expect(http_requests.last.json.dig('storage', 'endpoint')).to(eq('https://s3.ams.example.com'))
    end

    it 'refuses an unknown transfer server, without creating the key' do
      answer_with
      expect { ats_command('access_key', 'create', '@json:{"transfer_server_id":"none","storage":{"type":"ibm-s3"}}') }.to(raise_error(/no such transfer server id: none/))
      expect(sent).to(be_empty)
    end

    it 'shows the cluster of an access key, authenticated with it' do
      answer_with { {'id' => 'server'} }
      expect(ats_command('access_key', 'cluster', 'ak1', "--secret=#{ats_secret}").data).to(eq({'id' => 'server'}))
      expect(sent).to(eq(['GET /pub/v1/servers']))
      expect(http_requests.first.headers['authorization']).to(eq("Basic #{["ak1:#{ats_secret}"].pack('m0')}"))
    end

    it 'runs a node command on the server of an access key, authenticated with it' do
      answer_with do |request|
        case request.path
        when '/pub/v1/access_keys/ak1' then {'transfer_server_id' => 'sl-ams-ts', 'root_file_id' => '1'}
        when '/files/1' then {'id' => '1', 'type' => 'folder', 'name' => '/'}
        when '/files/1/files' then [{'id' => '2', 'name' => 'a.txt', 'type' => 'file'}]
        end
      end
      expect(ats_command('access_key', 'node', 'ak1', 'ls', '/', "--secret=#{ats_secret}").data.map { |item| item['name'] }).to(eq(['a.txt']))
      node_requests = http_requests.select { |request| URI(request.url).host.eql?('ats-sl.aspera.io') }
      expect(node_requests.map(&:path)).to(eq(%w[/files/1 /files/1/files]))
      expect(node_requests.map { |request| request.headers['authorization'] }.uniq).to(eq(["Basic #{["ak1:#{ats_secret}"].pack('m0')}"]))
    end
  end

  describe 'AWS trust policy' do
    it 'is read for a region' do
      answer_with { {'Version' => 'x'} }
      expect(ats_command('aws_trust_policy', '--region=eu-west-1').data).to(eq({'Version' => 'x'}))
      expect(sent).to(eq(['GET /pub/v1/aws/trustpolicy']))
      expect(http_requests.first.query).to(eq({'region' => 'eu-west-1'}))
    end
  end

  describe 'api_key (IBM Cloud)' do
    let(:instances) { {'data' => %w[instance-1 instance-2], 'remaining' => 0} }

    # @return [Aspera::Cli::Result] Result of command `ats api_key <args>`
    def api_key_command(*args) = ascli('ats', 'api_key', *args, "--ibm-api-key=#{api_key}", '--cache-tokens=no')

    before do
      answer_with do |request|
        case request.path
        when '/v2/instances' then instances
        when '/v2/api_keys' then request.operation.eql?('POST') ? {'id' => 'ats_new'} : {'data' => %w[ats_1 ats_2]}
        when '/v2/api_keys/ats_1' then request.operation.eql?('DELETE') ? http_response(nil, status: 204) : {'id' => 'ats_1'}
        end
      end
    end

    # @return [Array<Aspera::Cli::TestKit::Request>] Requests to the ATS API v2
    def v2_requests = http_requests.select { |request| request.path.start_with?('/v2/') }

    it 'lists the instances, with a token of IBM Cloud for the API key' do
      expect(api_key_command('instances').data).to(eq(%w[instance-1 instance-2]))
      token_request = http_requests.find { |request| request.path.end_with?('/identity/token') }
      expect(token_request.url).to(eq('https://iam.bluemix.net/identity/token'))
      expect(URI.decode_www_form(token_request.body).to_h).to(include('apikey' => api_key, 'grant_type' => 'urn:ibm:params:oauth:grant-type:apikey', 'response_type' => 'cloud_iam'))
      expect(v2_requests.first.headers['authorization']).to(eq("Bearer #{iam_token}"))
    end

    it 'uses the first instance by default' do
      expect(api_key_command('list').data).to(eq(%w[ats_1 ats_2]))
      expect(v2_requests.last.headers['x-ats-service-instance-id']).to(eq('instance-1'))
    end

    it 'uses the instance given' do
      api_key_command('create', '--instance=instance-2')
      expect(v2_requests.map { |request| "#{request.operation} #{request.path}" }).to(eq(['POST /v2/api_keys']))
      expect(v2_requests.first.headers['x-ats-service-instance-id']).to(eq('instance-2'))
    end

    it 'shows and deletes an API key' do
      expect(api_key_command('show', 'ats_1', '--instance=i').data).to(eq({'id' => 'ats_1'}))
      expect(api_key_command('delete', 'ats_1', '--instance=i').data).to(eq('deleted ats_1'))
      expect(v2_requests.map { |request| "#{request.operation} #{request.path}" }).to(eq(['GET /v2/api_keys/ats_1', 'DELETE /v2/api_keys/ats_1']))
    end

    it 'says that there is no instance' do
      instances['data'] = []
      expect { api_key_command('list') }.to(raise_error(Aspera::Cli::Error, /No ATS instance/))
      expect(v2_requests.map(&:path)).to(eq(['/v2/instances']))
    end
  end
end
