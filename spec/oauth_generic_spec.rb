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

  # The cache id is the name of the cache file, shown by `config tokens list` and in logs
  it 'has a digest of the API key in the cache id of a grant without client, not the key' do
    cache_ids = Array.new(2) { SecureRandom.alphanumeric(20) }.to_h do |apikey|
      creator = described_class.new(base_url: 'https://iam.cloud.ibm.com/identity', grant_type: 'urn:ibm:params:oauth:grant-type:apikey', response_type: 'cloud_iam', apikey: apikey)
      [apikey, creator.instance_variable_get(:@token_cache_id)]
    end
    cache_ids.each do |apikey, cache_id|
      expect(cache_id).to(match(/\Atoken_iam_cloud_ibm_com_generic_apikey_[0-9a-f]{24}_cloud_iam\z/))
      expect(cache_id).not_to(include(apikey.downcase))
    end
    expect(cache_ids.values.uniq.length).to(eq(2))
  end
end
