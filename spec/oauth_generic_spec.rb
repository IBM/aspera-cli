# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/rest'
require_relative '../lib/aspera/oauth/client/generic'
require_relative 'oauth_token_endpoint_helper'
require 'securerandom'
require 'base64'

RSpec.describe(Aspera::OAuth::Generic) do
  include_context('with a local OAuth token endpoint')

  let(:scope) { 'https://outlook.office365.com/.default' }
  let(:client_secret) { SecureRandom.alphanumeric(16) }

  # @param client_id [String] Client ID, given with HTTP Basic
  # @param creator_params [Hash] Other parameters of the creator
  # @return [Aspera::OAuth::Generic] Token creator with the `client_credentials` grant
  def client_credentials(client_id, **creator_params)
    described_class.new(
      grant_type: 'client_credentials',
      base_url:   token_endpoint_url,
      auth:       {type: :basic, username: client_id, password: client_secret},
      params:     {scope: scope},
      **creator_params
    )
  end

  it 'sends grant type and scope in the body, and the client with HTTP Basic' do
    client_credentials('client_a').token
    expect(token_requests.size).to(eq(1))
    expect(token_requests.first[:body]).to(eq('grant_type' => 'client_credentials', 'scope' => scope))
    expect(token_requests.first[:authorization]).to(eq("Basic #{Base64.strict_encode64("client_a:#{client_secret}")}"))
  end

  it 'sends the client and its secret in the body, without HTTP Basic' do
    client_credentials('client_a', auth: {type: :none}, params: {client_id: 'client_a', client_secret: client_secret, scope: scope}).token
    expect(token_requests.map { |request| request.slice(:authorization, :body) }).to(eq([{
      authorization: nil,
      body:          {'grant_type' => 'client_credentials', 'client_id' => 'client_a', 'client_secret' => client_secret, 'scope' => scope}
    }]))
  end

  # RFC 6749 2.3: a client uses one method of authentication only in a request
  it 'does not send the secret in the body with HTTP Basic' do
    client_credentials('client_a', params: {client_id: 'client_a', client_secret: client_secret}).token
    expect(token_requests.first[:authorization]).to(start_with('Basic '))
    expect(token_requests.first[:body]).to(eq('grant_type' => 'client_credentials', 'client_id' => 'client_a'))
  end

  it 'uses an absolute URL of the token endpoint as is, also with a slash at its end' do
    client_credentials('client_a', path_token: "#{token_endpoint_url}/token/").token
    expect(token_requests.first[:path]).to(eq('/oauth2/token/'))
  end

  describe 'token refused' do
    # @return [Aspera::Rest::Client] API that needs a token
    def api(path_token)
      Aspera::Rest::Client.new(
        base_url: token_endpoint_url,
        auth:     {type: :oauth2, grant_method: :generic, grant_type: 'client_credentials', base_url: token_endpoint_url, path_token: path_token, params: {client_id: 'client_a'}}
      )
    end

    it 'is an error of the token, not of the API, with the response of the token endpoint' do
      expect { api('refused').read('data') }.to(raise_error(Aspera::OAuth::TokenError) do |error|
        expect(error).to(be_a(Aspera::Rest::CallError))
        expect(error.message).to(include('invalid_client', "POST #{token_endpoint_url}/refused: 400 Bad Request"))
        expect([error.response.code, error.data]).to(eq(['400', {'error' => 'invalid_client'}]))
      end)
    end

    it 'tells it when the answer is not JSON, or has no token' do
      expect { api('page?a=b').read('data') }.to(raise_error(Aspera::OAuth::TokenError, "not JSON in the response\n#{token_endpoint_url}/page"))
      creator = client_credentials('client_a', token_field: 'other')
      expect { creator.token }.to(raise_error(Aspera::OAuth::TokenError, "no field other in the response (fields: access_token, token_type, expires_in)\n#{token_endpoint_url}/token"))
    end

    it 'is not used for an error of the API' do
      expect { api('token').read('refused') }.to(raise_error(an_instance_of(Aspera::Rest::CallError)))
    end
  end

  it 'has a token for each client of HTTP Basic' do
    client_credentials('client_a').token
    client_credentials('client_b').token
    client_credentials('client_a').token
    expect(token_requests.size).to(eq(2))
    expect(token_store.data.size).to(eq(2))
  end

  it 'has a token for each value of cache_ids of the caller' do
    client_credentials('client_a', cache_ids: ['sender_a']).token
    client_credentials('client_a', cache_ids: ['sender_b']).token
    client_credentials('client_a', cache_ids: ['sender_a']).token
    expect(token_requests.size).to(eq(2))
    expect(token_store.data.size).to(eq(2))
  end

  # What identifies the token is saved with it, and shown by `config tokens list`
  it 'has a token for each API key of a grant without client, saved with a digest of the key, not the key' do
    cache_ids = Array.new(2) { SecureRandom.alphanumeric(20) }.to_h do |apikey|
      creator = described_class.new(base_url: 'https://iam.cloud.ibm.com/identity', grant_type: 'urn:ibm:params:oauth:grant-type:apikey', response_type: 'cloud_iam', apikey: apikey)
      [apikey, creator.instance_variable_get(:@cached_for)]
    end
    cache_ids.each do |apikey, cached_for|
      expect(cached_for).to(eq(url: 'https://iam.cloud.ibm.com/identity', grant: :generic, ids: ['apikey', Aspera::OAuth::Base.id_digest(apikey), 'cloud_iam']))
    end
    expect(cache_ids.values.uniq.length).to(eq(2))
  end
end
