# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'oauth_token_endpoint_helper'
require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/oauth/client/generic'
require_relative '../lib/aspera/oauth/client/json_credentials'
require_relative '../lib/aspera/oauth/client/jwt'
require_relative '../lib/aspera/oauth/client/url_json'
require_relative '../lib/aspera/persistency_memory'
require_relative '../lib/aspera/rest'
require 'bundler/setup'
require 'securerandom'
require 'tmpdir'

RSpec.describe('Cache of tokens in memory') do
  include_context 'with a local OAuth token endpoint'

  let(:token_store) { Aspera::PersistencyMemory.new }

  # @return [Array<String>] Token of each creator, all of the same grant method
  def tokens(grant_method, *variants)
    variants.map { |variant| Aspera::OAuth::Factory.instance.create(grant_method: grant_method, base_url: token_endpoint_url, params: {client_id: 'client'}, **variant).token }
  end

  it 'gives the same token to the clients with the same credential' do
    key = OpenSSL::PKey::RSA.new(2048)
    parameters = {private_key_obj: key, payload: {sub: 'user'}}
    expect(tokens(:jwt, parameters, parameters.merge(private_key_obj: OpenSSL::PKey::RSA.new(key.to_pem))).uniq.length).to(eq(1))
    expect(token_requests.length).to(eq(1))
  end

  # The same user or link, with another credential: maybe a wrong one, which must be checked by the server
  {
    jwt:              ->(secret) { {private_key_obj: OpenSSL::PKey::RSA.new(2048), payload: {sub: 'user'}, headers: {kid: secret}} },
    generic:          ->(secret) { {grant_type: 'client_credentials', params: {client_id: 'client', client_secret: secret}} },
    json_credentials: ->(secret) { {json: {username: 'user', password: secret}} },
    url_json:         ->(secret) { {url: {}, json: {url_token: 'link', password: secret}} }
  }.each do |grant_method, parameters|
    it "does not give the token to a client with another credential: #{grant_method}" do
      expect(tokens(grant_method, parameters.call('secret-one'), parameters.call('secret-two')).uniq.length).to(eq(2))
    end
  end

  it 'does not have the credentials in its identifiers' do
    tokens(:generic, {grant_type: 'client_credentials', params: {client_id: 'client', client_secret: 'secret-one'}})
    expect(Aspera::OAuth::Factory.instance.persisted_tokens.map { |token| token[:id] }.join).not_to(include('secret-one'))
  end

  # Identifier of the cache: name of the cache file, shown by `config tokens list` and in logs
  it 'has a digest of the token of a public link in the identifier of the cache, not the token' do
    link_tokens = Array.new(2) { SecureRandom.alphanumeric(20) }
    cache_ids = link_tokens.map do |link_token|
      Aspera::OAuth::Factory.instance.create(grant_method: :url_json, base_url: token_endpoint_url, url: {}, json: {url_token: link_token}).instance_variable_get(:@token_cache_id)
    end
    expect(cache_ids).to(all(match(/_url_json_[0-9a-f]{24}\z/)))
    expect(cache_ids.uniq.length).to(eq(2))
    expect(cache_ids.join).not_to(match(/#{link_tokens.map(&:downcase).join('|')}/))
  end

  it 'keeps the identifier of the cache of credentials given as JSON' do
    apikey = SecureRandom.alphanumeric(20)
    cache_id = Aspera::OAuth::Factory.instance.create(grant_method: :json_credentials, base_url: token_endpoint_url, json: {apikey: apikey}).instance_variable_get(:@token_cache_id)
    expect(cache_id).to(end_with("_json_credentials_#{OpenSSL::Digest::SHA256.hexdigest(apikey)[0, 24]}"))
  end

  describe 'option cache_tokens' do
    # @return [Object] Cache of tokens used by a command
    def cache_of(folder, value)
      Aspera::Cli::Runner.new(['config', 'echo', 'x', "--home=#{folder}", "--cache-tokens=#{value}", '--version-check-days=0']).run_with_result
      Aspera::OAuth::Factory.instance.persist_mgr
    end

    it 'with no: is in memory for each command, also after a command with yes' do
      Dir.mktmpdir do |folder|
        expect(cache_of(folder, 'yes')).to(be_a(Aspera::PersistencyFolder))
        first = cache_of(folder, 'no')
        expect(first).to(be_a(Aspera::PersistencyMemory))
        expect(cache_of(folder, 'no')).not_to(be(first))
      end
    end
  end
end
