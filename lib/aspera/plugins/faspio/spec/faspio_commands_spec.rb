# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands of plugin faspio: the requests sent to the faspio Gateway, which are answered by the examples.

require 'spec_helper'
require 'aspera/cli/test_kit'
require 'openssl'
require 'securerandom'
require 'uri'
require_relative '../commands'

RSpec.describe(Aspera::Plugins::Faspio::Commands) do
  include Aspera::Cli::TestKit

  # A plugin of the gem: no plugin folder to add
  def plugin_folders = []

  let(:url) { 'https://faspio.example.com' }
  # Generated: the specs hold no secret
  let(:password) { SecureRandom.hex(8) }
  let(:bridges) { [{'id' => '1', 'name' => 'first'}, {'id' => '2', 'name' => 'second'}] }

  # @return [Aspera::Cli::Result] Result of command `faspio <args>`
  def faspio(*args, auth: %w[--auth=basic --username=my_user])
    auth += ["--password=#{password}"] if auth.include?('--auth=basic')
    ascli('faspio', *args, "--url=#{url}", *auth)
  end

  def answer(body, status: 200, headers: {})
    http_answers { http_response(body, status: status, headers: headers) }
  end

  def sent = http_requests.map { |request| "#{request.operation} #{request.path}" }

  describe 'bridges' do
    it 'are listed with the Basic authentication' do
      answer(bridges)
      expect(faspio('bridges', 'list').data).to(eq(bridges))
      expect(sent).to(eq(['GET /bridges']))
      expect(http_requests.first.headers['authorization']).to(eq("Basic #{["my_user:#{password}"].pack('m0')}"))
    end

    it 'return an empty list' do
      answer([])
      expect(faspio('bridges', 'list').data).to(eq([]))
    end

    it 'are listed without authentication' do
      answer(bridges)
      faspio('bridges', 'list', auth: %w[--auth=none])
      expect(http_requests.first.headers).not_to(have_key('authorization'))
    end

    it 'need option auth' do
      expect { faspio('bridges', 'list', auth: []) }.to(raise_error(Aspera::Cli::Error, /auth/))
      expect(http_requests).to(be_empty)
    end

    it 'are shown by identifier' do
      answer(bridges.first)
      expect(faspio('bridges', 'show', '1').data).to(eq(bridges.first))
      expect(sent).to(eq(['GET /bridges/1']))
    end

    it 'are shown by name' do
      http_answers { |request| request.path.eql?('/bridges') ? bridges : bridges.last }
      expect(faspio('bridges', 'show', '%name:second').data).to(eq(bridges.last))
      expect(sent).to(eq(['GET /bridges', 'GET /bridges/2']))
    end

    it 'fails on a name that does not exist' do
      answer(bridges)
      expect { faspio('bridges', 'show', '%name:third') }.to(raise_error(StandardError, /third/))
      expect(sent).to(eq(['GET /bridges']))
    end

    it 'are created with the value given' do
      answer({'id' => '3', 'name' => 'third'}, status: 201)
      expect(faspio('bridges', 'create', '@json:{"name":"third"}').data).to(include('id' => '3'))
      expect(sent).to(eq(['POST /bridges']))
      expect(http_requests.first.json).to(eq({'name' => 'third'}))
    end

    it 'are deleted' do
      http_answers { http_response(nil, status: 204) }
      faspio('bridges', 'delete', '2')
      expect(sent).to(eq(['DELETE /bridges/2']))
    end

    {401 => /401|Unauthorized/, 404 => /404|Not Found/}.each do |status, message|
      it "fails on status #{status}" do
        answer({'error' => {'user_message' => 'refused'}}, status: status)
        expect { faspio('bridges', 'show', '1') }.to(raise_error(Aspera::Rest::CallError, message))
      end
    end

    it 'gets a token with a JWT signed with the private key' do
      key = OpenSSL::PKey::RSA.new(2048)
      token = SecureRandom.hex(8)
      http_answers { |request| request.path.eql?('/auth/token') ? {'access_token' => token, 'token_type' => 'Bearer'} : bridges }
      expect(faspio('bridges', 'list', auth: ['--auth=jwt', '--client-id=my_client', "--private-key=#{key.to_pem}", '--cache-tokens=no']).data).to(eq(bridges))
      expect(sent).to(eq(['POST /auth/token', 'GET /bridges']))
      token_request = http_requests.first
      parameters = URI.decode_www_form(token_request.url.split('?', 2).last).to_h
      expect(parameters).to(include('client_id' => 'my_client', 'grant_type' => 'urn:ietf:params:oauth:grant-type:jwt-bearer'))
      header, payload, signature = parameters.fetch('assertion').split('.')
      expect(JSON.parse(payload.unpack1('m'))).to(include('iss' => 'my_client', 'sub' => 'my_client'))
      expect(JSON.parse(header.unpack1('m'))).to(include('alg' => 'RS256', 'typ' => 'JWT'))
      decoded_signature = "#{signature.tr('-_', '+/')}#{'=' * (-signature.length % 4)}".unpack1('m')
      expect(key.public_key.verify('SHA256', decoded_signature, "#{header}.#{payload}")).to(be(true))
      expect(http_requests.last.headers['authorization']).to(eq("Bearer #{token}"))
    end
  end

  describe 'health' do
    it 'is ok when ping answers an empty object' do
      answer({})
      expect(faspio('health').data.map { |item| item['status'] }).to(eq(['ok']))
      expect(sent).to(eq(['GET /ping']))
    end

    it 'is critical on another answer' do
      answer({'state' => 'starting'})
      expect(faspio('health').data).to(contain_exactly(include('status' => 'critical', 'message' => 'not expected answer')))
    end

    it 'is critical on an error' do
      answer('down', status: 503)
      expect(faspio('health').data.map { |item| item['status'] }).to(eq(['critical']))
    end
  end

  describe 'metrics' do
    it 'are the text of the gateway' do
      answer("faspio_bridges 2\n", headers: {'content-type' => 'text/plain'})
      expect(faspio('metrics').data).to(eq("faspio_bridges 2\n"))
      expect(sent).to(eq(['GET /metrics']))
      expect(http_requests.first.headers['accept']).to(eq('text/plain'))
    end
  end

  describe 'detection of the server' do
    it 'reads the version in header Server' do
      answer({}, headers: {'Server' => 'faspio-gateway/1.3.0'})
      expect(described_class.detect(url)).to(eq({version: '1.3.0', url: url}))
      expect(sent).to(eq(['GET /ping']))
    end

    [
      [{}, {'Server' => 'nginx/1.0'}],
      [{}, {}],
      [{'other' => 1}, {'Server' => 'faspio-gateway/1.3.0'}]
    ].each do |body, headers|
      it "finds nothing on the answer #{body} with headers #{headers}" do
        answer(body, headers: headers)
        expect(described_class.detect(url)).to(be_nil)
      end
    end
  end
end
