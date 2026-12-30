# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/rest'
require_relative '../lib/aspera/oauth/client/generic'
require_relative '../lib/aspera/line_logger'
require_relative '../lib/aspera/persistency_folder'
require 'securerandom'
require 'tmpdir'
require 'fileutils'
require 'base64'
require 'json'
require 'time'
require 'webrick'
require 'stringio'

RSpec.describe(Aspera::OAuth::Base) do
  # In-memory token cache
  let(:store) do
    Class.new do
      attr_reader :data

      def initialize; @data = {}; end
      def get(id); @data[id]; end
      def put(id, value); @data[id] = value; end
      def delete(id); @data.delete(id); end
      def garbage_collect(_category, _max_age = nil); []; end
    end.new
  end

  let(:oauth) { Aspera::OAuth::Generic.new(grant_type: 'client_credentials', base_url: 'https://example.com/oauth2') }

  # Values of tokens are generated, none in source
  def jwt(ttl_sec)
    ['{"alg":"none"}', {'exp' => Time.now.to_i + ttl_sec}.to_json, 'sig'].map { |i| Base64.urlsafe_encode64(i, padding: false) }.join('.')
  end

  let(:valid_token) { jwt(3600) }
  let(:expiring_token) { jwt(10) }
  let(:new_token) { jwt(3600) }
  let(:refresh_token) { SecureRandom.alphanumeric(12) }

  # @param token_data [Hash] Token to put in cache
  def cache(token_data)
    store.put(oauth.instance_variable_get(:@token_cache_id), JSON.generate(token_data))
  end

  # @return [Hash, nil] Token in cache
  def cached
    value = store.get(oauth.instance_variable_get(:@token_cache_id))
    value && JSON.parse(value)
  end

  # @param code [String] HTTP code
  # @return [Aspera::Rest::CallError] Error with an answer of the server
  def call_error(message, code)
    Aspera::Rest::CallError.new(messages: [message], response: instance_double(Net::HTTPResponse, code: code))
  end

  # Answers of the OAuth server, by grant type: Hash, or Exception to raise
  # Grant type of each token creation call is recorded in `@grants`
  # @param answers [Hash{String => Object}]
  def server(answers)
    @grants = []
    allow(oauth.api).to(receive(:create)) do |_path, body, **|
      @grants.push(body[:grant_type])
      answer = answers.fetch(body[:grant_type])
      raise answer if answer.is_a?(Exception)
      instance_double(Net::HTTPResponse, body: JSON.generate(answer))
    end
  end

  around do |example|
    factory = Aspera::OAuth::Factory.instance
    previous = factory.instance_variable_get(:@persist)
    factory.persist_mgr = store
    example.run
  ensure
    factory.instance_variable_set(:@persist, previous)
  end

  describe '#forget_token' do
    it 'deletes the cached token with its refresh token: the next token is generated' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      expect(oauth.forget_token).to(be_nil)
      expect(cached).to(be_nil)
      server('client_credentials' => {'access_token' => new_token})
      expect(oauth.token).to(eq(new_token))
      expect(@grants).to(eq(%w[client_credentials]))
    end

    it 'does nothing without cached token' do
      expect(oauth.forget_token).to(be_nil)
      expect(cached).to(be_nil)
    end
  end

  describe '#token' do
    it 'generates and caches a token if none in cache' do
      server('client_credentials' => {'access_token' => new_token})
      expect(oauth.token).to(eq(new_token))
      expect(cached).to(include('access_token' => new_token))
    end

    it 'uses the cached token if it does not expire soon' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      server({})
      expect(oauth.token).to(eq(valid_token))
      expect(@grants).to(be_empty)
    end

    it 'refreshes the cached token if it expires soon' do
      cache('access_token' => expiring_token, 'refresh_token' => refresh_token)
      server('refresh_token' => {'access_token' => new_token})
      expect(oauth.token).to(eq(new_token))
      expect(oauth.api).to(have_received(:create).with('token', include(grant_type: 'refresh_token', refresh_token: refresh_token), any_args))
      expect(cached).to(include('access_token' => new_token))
    end

    it 'stores when the token was obtained, and the expiration of an opaque token' do
      server('client_credentials' => {'access_token' => refresh_token, 'expires_in' => 86_400})
      oauth.token
      expect(Time.parse(cached['obtained_at'])).to(be_within(5).of(Time.now))
      expect(Time.parse(cached['expires_at'])).to(be_within(5).of(Time.now + 86_400))
    end

    it 'stores the expiration of the refresh token, if the server gives it' do
      server('client_credentials' => {'access_token' => new_token, 'refresh_token' => refresh_token, 'refresh_expires_in' => 1800})
      oauth.token
      expect(Time.parse(cached['refresh_expires_at'])).to(be_within(5).of(Time.now + 1800))
    end

    it 'stores no expiration of the refresh token for a lifetime of 0 (no expiration)' do
      server('client_credentials' => {'access_token' => new_token, 'refresh_token' => refresh_token, 'refresh_expires_in' => 0})
      oauth.token
      expect(cached).not_to(have_key('refresh_expires_at'))
    end

    it 'refreshes a cached opaque token if it expires soon' do
      cache('access_token' => SecureRandom.alphanumeric(12), 'refresh_token' => refresh_token, 'expires_at' => (Time.now + 10).utc.iso8601)
      server('refresh_token' => {'access_token' => new_token})
      expect(oauth.token).to(eq(new_token))
      expect(@grants).to(eq(['refresh_token']))
    end

    context 'with token_refresh_max_age' do
      around do |example|
        parameters = Aspera::OAuth::Factory.instance.parameters
        parameters[:token_refresh_max_age] = 3600
        example.run
      ensure
        parameters[:token_refresh_max_age] = 0
      end

      it 'refreshes a cached token obtained since more than the maximum age' do
        cache('access_token' => valid_token, 'refresh_token' => refresh_token, 'obtained_at' => (Time.now - 3700).utc.iso8601)
        server('refresh_token' => {'access_token' => new_token})
        expect(oauth.token).to(eq(new_token))
        expect(@grants).to(eq(['refresh_token']))
      end

      it 'uses a cached token obtained since less than the maximum age' do
        cache('access_token' => valid_token, 'refresh_token' => refresh_token, 'obtained_at' => (Time.now - 60).utc.iso8601)
        server({})
        expect(oauth.token).to(eq(valid_token))
        expect(@grants).to(be_empty)
      end
    end

    it 'rejects an answer without token' do
      server('client_credentials' => {'other' => 'x'})
      expect { oauth.token }.to(raise_error(Aspera::OAuth::TokenError, /no field access_token/))
    end

    context 'with a nested token field' do
      # e.g. Slack: the user token is in `authed_user`
      let(:oauth) { Aspera::OAuth::Generic.new(grant_type: 'client_credentials', base_url: 'https://example.com/oauth2', token_field: 'authed_user.access_token') }

      it 'generates a token read from the nested field, and uses it from cache' do
        server('client_credentials' => {'ok' => true, 'authed_user' => {'access_token' => new_token}})
        expect(oauth.token).to(eq(new_token))
        expect(cached).to(include('authed_user' => {'access_token' => new_token}))
        expect(oauth.token).to(eq(new_token))
        expect(@grants).to(eq(['client_credentials']))
      end

      it 'rejects an answer without the nested field' do
        server('client_credentials' => {'ok' => true, 'authed_user' => 'x', 'access_token' => valid_token})
        expect { oauth.token }.to(raise_error(Aspera::OAuth::TokenError, /no field authed_user.access_token/))
      end
    end
  end

  describe 'cache of tokens' do
    # @return [String] Identifier of the token in cache
    def cache_id(**params)
      Aspera::OAuth::Generic.new(grant_type: 'client_credentials', base_url: 'https://example.com/oauth2', params: params).instance_variable_get(:@token_cache_id)
    end

    # @return [String] Identifier of the token in cache, with other parameters of the creator
    def id_for(base_url: 'https://example.com/oauth2', **options)
      Aspera::OAuth::Generic.new(grant_type: 'client_credentials', base_url: base_url, **options).instance_variable_get(:@token_cache_id)
    end

    it 'has a token for each API client of the same server and user, with an identifier of fixed size' do
      expect(cache_id(client_id: 'client_a')).not_to(eq(cache_id(client_id: 'client_b')))
      expect(cache_id(client_id: 'client_a')).to(eq(cache_id(client_id: 'client_a')))
      expect([cache_id, cache_id(client_id: SecureRandom.uuid, scope: 'https://www.example.com/auth/some.scope ' * 20)]).to(all(match(/\Atoken_[0-9a-f]{32}\z/)))
    end

    {
      'port of the server'                   => [{base_url: 'https://example.com:8443/auth'}, {base_url: 'https://example.com:9443/auth'}],
      'path of the server (e.g. AoC org)'    => [{base_url: 'https://example.com/oauth2/org1'}, {base_url: 'https://example.com/oauth2/org2'}],
      'punctuation of the user'              => [{cache_ids: ['john.doe']}, {cache_ids: ['john_doe']}],
      'case of the scope (e.g. access key)'  => [{params: {scope: 'node.AbC:user:all'}}, {params: {scope: 'node.aBc:user:all'}}],
      'position of a value'                  => [{cache_ids: ['a', nil]}, {cache_ids: [nil, 'a']}],
      'separation of values'                 => [{cache_ids: %w[a b]}, {cache_ids: ['a_b']}],
      'receiver of a delegated token'        => [{receiver_client_ids: 'a'}, {receiver_client_ids: 'b'}],
      'API key'                              => [{apikey: 'a'}, {apikey: 'b'}]
    }.each do |difference, (first, second)|
      it "has a token for each: #{difference}" do
        expect(id_for(**first)).not_to(eq(id_for(**second)))
      end
    end

    it 'has the same token for the same URL written in another way' do
      expect(id_for(base_url: 'https://Example.com:443/oauth2/')).to(eq(id_for(base_url: 'https://example.com/oauth2')))
    end

    it 'saves with the token what it was obtained for, without the secrets' do
      apikey = SecureRandom.alphanumeric(16)
      creator = Aspera::OAuth::Generic.new(
        grant_type: 'client_credentials', base_url: 'https://example.com/oauth2', apikey: apikey, cache_ids: ['user1'], params: {client_id: 'app', client_secret: refresh_token, scope: 'all'}
      )
      allow(creator.api).to(receive(:create).and_return(instance_double(Net::HTTPResponse, body: JSON.generate({'access_token' => new_token}))))
      creator.token
      saved = store.data.values.first
      expect(JSON.parse(saved)['cached_for']).to(eq(
        'url' => 'https://example.com/oauth2', 'grant' => 'generic', 'ids' => ['client_credentials', described_class.id_digest(apikey), 'user1'], 'client_id' => 'app', 'scope' => 'all'
      ))
      expect(saved).not_to(include(apikey))
      expect(saved).not_to(include(refresh_token))
    end
  end

  describe 'garbage collection of the cache folder' do
    let(:folder) { Dir.mktmpdir }
    let(:factory) { Aspera::OAuth::Factory.instance }
    let(:hour) { 3600 }
    let(:day) { 86_400 }

    after { FileUtils.rm_rf(folder) }

    # @param seconds [Integer] Duration before now
    # @return [String] Time in the past, as cached
    def ago(seconds) = (Time.now - seconds).utc.iso8601

    # Write a token in the cache folder
    # @param name       [String] End of the identifier of the token
    # @param token_data [Object] Cached token creation response
    # @param saved_at   [Time]   Time of the last save of the file
    def saved(name, token_data, saved_at: Time.now)
      id = "token_#{name}"
      Aspera::PersistencyFolder.new(folder).put(id, JSON.generate(token_data))
      File.utime(saved_at, saved_at, File.join(folder, "#{id}.txt"))
    end

    # Use the folder as cache: garbage collection on its first access
    # @return [Array<String>] Identifiers of the tokens left in cache
    def kept
      factory.persist_mgr = Aspera::PersistencyFolder.new(folder)
      factory.persist_mgr.current_items('token').keys.sort
    end

    it 'deletes a token only when neither the token nor its refresh token can be used' do
      expired = jwt(-hour)
      saved('refresh', {'access_token' => expired, 'refresh_token' => refresh_token, 'obtained_at' => ago(2 * hour)}, saved_at: Time.now - (2 * hour))
      saved('refresh_old', {'access_token' => expired, 'refresh_token' => refresh_token, 'obtained_at' => ago(31 * day)})
      saved('refresh_expired', {'access_token' => expired, 'refresh_token' => refresh_token, 'obtained_at' => ago(2 * hour), 'refresh_expires_at' => ago(60)})
      saved('refresh_valid', {'access_token' => expired, 'refresh_token' => refresh_token, 'obtained_at' => ago(31 * day), 'refresh_expires_at' => ago(-hour)})
      saved('refresh_not_supported', {'access_token' => expired, 'refresh_token' => 'not_supported', 'obtained_at' => ago(2 * hour)})
      saved('expired', {'access_token' => expired, 'obtained_at' => ago(2 * hour)})
      saved('valid', {'access_token' => jwt(hour), 'obtained_at' => ago(31 * day)})
      saved('opaque', {'access_token' => SecureRandom.alphanumeric(12), 'obtained_at' => ago(2 * hour)})
      saved('opaque_old', {'access_token' => SecureRandom.alphanumeric(12)}, saved_at: Time.now - (31 * day))
      saved('unreadable', 'not a token')
      expect(kept).to(eq(%w[token_opaque token_refresh token_refresh_valid token_valid]))
    end

    it 'lists the cached tokens with the information decoded from the token, without the token' do
      saved('jwt', {'access_token' => jwt(hour), 'obtained_at' => ago(60)})
      factory.persist_mgr = Aspera::PersistencyFolder.new(folder)
      listed = factory.persisted_tokens
      expect(listed.length).to(eq(1))
      expect(listed.first).to(include(id: 'token_jwt', 'exp' => be_within(5).of(Time.now.to_i + hour)))
      expect(listed.first).not_to(have_key('access_token'))
    end

    it 'applies token_cache_max_age set after the cache, e.g. by the default preset of a plugin' do
      saved('refresh', {'access_token' => jwt(-hour), 'refresh_token' => refresh_token, 'obtained_at' => ago(2 * hour)})
      previous = factory.parameters[:token_cache_max_age]
      factory.persist_mgr = Aspera::PersistencyFolder.new(folder)
      factory.parameters[:token_cache_max_age] = hour
      expect(factory.persist_mgr.current_items('token')).to(be_empty)
    ensure
      factory.parameters[:token_cache_max_age] = previous
    end

    it 'refreshes a token obtained two hours ago, instead of creating one (e.g. browser login of Shares)' do
      saved(oauth.instance_variable_get(:@token_cache_id).delete_prefix('token_'),
        {'access_token' => jwt(-hour), 'refresh_token' => refresh_token, 'obtained_at' => ago(2 * hour)}, saved_at: Time.now - (2 * hour))
      factory.persist_mgr = Aspera::PersistencyFolder.new(folder)
      server('refresh_token' => {'access_token' => new_token, 'refresh_token' => refresh_token})
      expect(oauth.token).to(eq(new_token))
      expect(@grants).to(eq(['refresh_token']))
    end
  end

  describe 'Factory#create' do
    it 'creates an instance of a registered grant method' do
      expect(Aspera::OAuth::Factory.instance.create(grant_method: :generic, base_url: 'https://example.com', grant_type: 'client_credentials')).to(be_a(Aspera::OAuth::Generic))
    end

    it 'refuses a grant method that is not registered, without loading a file for it' do
      allow(Aspera::OAuth::Factory.instance).to(receive(:require))
      expect { Aspera::OAuth::Factory.instance.create(grant_method: :url_json_unknown) }.to(raise_error(Aspera::AssertError, /token grant method unknown: 'url_json_unknown'/))
      expect(Aspera::OAuth::Factory.instance).not_to(have_received(:require))
    end
  end

  describe 'Factory.token_value' do
    it 'reads a field, or a dot-separated path of a nested field' do
      expect(Aspera::OAuth::Factory.token_value({'access_token' => 'a'}, 'access_token')).to(eq('a'))
      expect(Aspera::OAuth::Factory.token_value({'authed_user' => {'access_token' => 'b'}}, 'authed_user.access_token')).to(eq('b'))
    end

    it 'gives nil for a missing field, or an intermediate value that is not a Hash' do
      expect(Aspera::OAuth::Factory.token_value({'other' => 'x'}, 'access_token')).to(be_nil)
      expect(Aspera::OAuth::Factory.token_value({'authed_user' => 'x'}, 'authed_user.access_token')).to(be_nil)
      expect(Aspera::OAuth::Factory.token_value({}, 'authed_user.access_token')).to(be_nil)
    end
  end

  describe '#renew_token' do
    it 'refreshes the cached token, even if it does not expire soon' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      server('refresh_token' => {'access_token' => new_token})
      expect(oauth.renew_token).to(eq(new_token))
      expect(@grants).to(eq(['refresh_token']))
    end

    it 'generates a new token if refresh fails' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      server('refresh_token' => Aspera::Rest::CallError.new('refresh'), 'client_credentials' => {'access_token' => new_token})
      expect(oauth.renew_token).to(eq(new_token))
      expect(@grants).to(eq(%w[refresh_token client_credentials]))
      expect(cached).to(include('access_token' => new_token))
    end

    it 'generates a new token if refresh is not supported' do
      cache('access_token' => valid_token, 'refresh_token' => 'not_supported')
      server('client_credentials' => {'access_token' => new_token})
      expect(oauth.renew_token).to(eq(new_token))
      expect(@grants).to(eq(['client_credentials']))
    end

    it 'raises the error of generation, after a single attempt, and discards the cached token whose refresh token is refused' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      server('refresh_token' => call_error('refresh', '400'), 'client_credentials' => call_error('generate', '400'))
      expect { oauth.renew_token }.to(raise_error(Aspera::Rest::CallError, 'generate'))
      expect(@grants).to(eq(%w[refresh_token client_credentials]))
      expect(cached).to(be_nil)
    end

    it 'keeps the refresh token if the server does not give a new one (RFC 6749 section 6), with its expiration' do
      expiration = (Time.now + 7200).utc.iso8601
      cache('access_token' => valid_token, 'refresh_token' => refresh_token, 'refresh_expires_at' => expiration)
      server('refresh_token' => {'access_token' => new_token})
      2.times { oauth.renew_token }
      expect(@grants).to(eq(%w[refresh_token refresh_token]))
      expect(cached).to(include('access_token' => new_token, 'refresh_token' => refresh_token, 'refresh_expires_at' => expiration))
    end

    it 'replaces the refresh token by the new one, without the expiration of the former one' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token, 'refresh_expires_at' => (Time.now + 7200).utc.iso8601)
      server('refresh_token' => {'access_token' => new_token, 'refresh_token' => 'other'})
      oauth.renew_token
      expect(cached).to(include('refresh_token' => 'other'))
      expect(cached).not_to(have_key('refresh_expires_at'))
    end

    %w[503 429].each do |code|
      it "keeps the refresh token after a temporary error: #{code}" do
        cache('access_token' => valid_token, 'refresh_token' => refresh_token)
        server('refresh_token' => call_error('refresh', code), 'client_credentials' => call_error('generate', code))
        expect { oauth.renew_token }.to(raise_error(Aspera::Rest::CallError, 'generate'))
        expect(cached).to(include('refresh_token' => refresh_token))
      end
    end

    it 'keeps the refresh token and does not generate a token (e.g. browser login) if the server cannot be reached' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      server('refresh_token' => Errno::ECONNREFUSED.new)
      expect { oauth.renew_token }.to(raise_error(Errno::ECONNREFUSED))
      expect(@grants).to(eq(%w[refresh_token]))
      expect(cached).to(include('refresh_token' => refresh_token))
    end

    it 'does not replace the cached token by an answer without token' do
      cache('access_token' => valid_token, 'refresh_token' => refresh_token)
      server('refresh_token' => {'ok' => false}, 'client_credentials' => {'ok' => false})
      expect { oauth.renew_token }.to(raise_error(Aspera::OAuth::TokenError, /no field /))
      expect(cached).to(include('refresh_token' => refresh_token))
    end
  end

  describe 'renewal by several processes or threads' do
    let(:folder) { Dir.mktmpdir }

    before { Aspera::OAuth::Factory.instance.persist_mgr = Aspera::PersistencyFolder.new(folder) }
    after { FileUtils.rm_rf(folder) }

    # Another process has its own object for the same folder
    # @param token_data [Hash] Token saved by another process
    def saved_by_another_process(token_data)
      Aspera::PersistencyFolder.new(folder).put(oauth.instance_variable_get(:@token_cache_id), JSON.generate(token_data))
    end

    it 'uses the token renewed by another process, instead of the refresh token already used' do
      saved_by_another_process('access_token' => valid_token, 'refresh_token' => refresh_token)
      server({})
      expect(oauth.token).to(eq(valid_token))
      renewed = SecureRandom.alphanumeric(12)
      saved_by_another_process('access_token' => renewed, 'refresh_token' => 'other')
      expect(oauth.renew_token).to(eq(renewed))
      expect(@grants).to(be_empty)
    end

    it 'renews the token when it is still the one rejected by the server' do
      saved_by_another_process('access_token' => valid_token, 'refresh_token' => refresh_token)
      renewed = SecureRandom.alphanumeric(12)
      server('refresh_token' => {'access_token' => renewed})
      oauth.token
      expect(oauth.renew_token).to(eq(renewed))
      expect(@grants).to(eq(%w[refresh_token]))
    end

    {'files' => -> { Aspera::PersistencyFolder.new(folder) }, 'memory' => -> { Aspera::PersistencyMemory.new }}.each do |name, cache|
      it "generates a single token for several threads, with a cache in #{name}" do
        Aspera::OAuth::Factory.instance.persist_mgr = instance_exec(&cache)
        requests = Queue.new
        allow(oauth.api).to(receive(:create)) do
          requests.push(true)
          sleep(0.05)
          instance_double(Net::HTTPResponse, body: JSON.generate({'access_token' => SecureRandom.alphanumeric(12), 'expires_in' => 3600}))
        end
        expect(Array.new(4) { Thread.new { oauth.token } }.map(&:value).uniq.size).to(eq(1))
        expect(requests.size).to(eq(1))
      end
    end
  end

  describe 'Authorization header' do
    it 'prefixes the token with Bearer' do
      cache('access_token' => valid_token)
      server('client_credentials' => {'access_token' => new_token})
      expect(oauth.authorization).to(eq("Bearer #{valid_token}"))
      expect(oauth.renewed_authorization).to(eq("Bearer #{new_token}"))
    end
  end

  describe 'token end point as absolute URL' do
    let(:token_url) { 'https://token.example.org/token' }
    let(:oauth_abs) { Aspera::OAuth::Generic.new(grant_type: 'client_credentials', base_url: 'https://example.com/oauth2', path_token: token_url) }

    it 'gives the URL of an end point, relative to the base URL or absolute' do
      expect(oauth.endpoint_url('authorize')).to(eq('https://example.com/oauth2/authorize'))
      expect(oauth.endpoint_url('HTTPS://other.example.org/auth')).to(eq('HTTPS://other.example.org/auth'))
    end

    it 'uses the OAuth API for a path, and an API on the URL for an absolute URL' do
      expect(oauth.endpoint_api('token')).to(eq([oauth.api, 'token']))
      {
        token_url                                => ['https://token.example.org', 'token'],
        'https://token.example.org/token/'       => ['https://token.example.org', 'token/'],
        'HTTPS://token.example.org:8443/a/b?c=1' => ['HTTPS://token.example.org:8443', 'a/b?c=1'],
        'https://token.example.org/'             => ['https://token.example.org', '/'],
        'https://token.example.org'              => ['https://token.example.org', '']
      }.each do |url, expected|
        api, subpath = oauth_abs.endpoint_api(url)
        expect([api.base_url, subpath]).to(eq(expected))
      end
      token_api, = oauth_abs.endpoint_api(token_url)
      expect(token_api.params.except(:base_url)).to(eq(oauth_abs.api.params.except(:base_url)))
    end

    it 'creates the token on the absolute URL' do
      token_api = instance_double(Aspera::Rest::Client)
      allow(Aspera::Rest::Client).to(receive(:new).and_call_original)
      allow(Aspera::Rest::Client).to(receive(:new).with(hash_including(base_url: 'https://token.example.org')).and_return(token_api))
      allow(token_api).to(receive(:create).and_return(instance_double(Net::HTTPResponse, body: JSON.generate({'access_token' => new_token}))))
      expect(oauth_abs.token).to(eq(new_token))
      expect(token_api).to(have_received(:create).with('token', include(grant_type: 'client_credentials'), any_args))
    end

    it 'keeps the token cache id of the base URL' do
      expect(oauth_abs.instance_variable_get(:@token_cache_id)).to(eq(oauth.instance_variable_get(:@token_cache_id)))
    end
  end

  describe 'logs at trace level' do
    let(:log) { Aspera::Log.instance }
    let(:output) { StringIO.new }
    let(:client_secret) { SecureRandom.alphanumeric(16) }

    # Local OAuth server: each answer has new tokens, recorded in `@issued` (one Hash per answer)
    around do |example|
      parameters = Aspera::Rest::Parameters.instance
      saved_session_cb = parameters.session_cb
      saved_logger = log.logger
      @issued = []
      issued = @issued
      server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
      server.mount_proc('/oauth2/token') do |_req, res|
        tokens = %w[access_token refresh_token id_token].to_h { |k| [k, SecureRandom.alphanumeric(16)] }
        issued.push(tokens)
        res['Content-Type'] = 'application/json'
        res.body = JSON.generate(tokens.merge('token_type' => 'bearer', 'expires_in' => 3600))
      end
      thread = Thread.new { server.start }
      sleep(0.01) until server.status.eql?(:Running)
      @url = "http://127.0.0.1:#{server.config[:Port]}/oauth2"
      log.instance_variable_set(:@logger, Logger.new(output).extend(Aspera::Log::TraceLevels))
      log.formatter = ->(_s, _d, _p, m) { "#{m}\n" }
      log.level = :trace2
      # As `ascli` at level trace2 (Cli::Http#update_session): debug output of Net::HTTP, i.e. data sent and received
      parameters.session_cb = ->(http) { http.set_debug_output(Aspera::LineLogger.new(:trace2)) }
      example.run
    ensure
      parameters.session_cb = saved_session_cb
      log.instance_variable_set(:@logger, saved_logger)
      server&.shutdown
      thread&.join
    end

    it 'hides the tokens of the response and the credentials of the request, and shows their keys' do
      local = Aspera::OAuth::Generic.new(grant_type: 'client_credentials', base_url: @url, params: {client_id: 'app', client_secret: client_secret})
      local.token
      # refresh: client secret and refresh token in the form body
      local.renew_token
      credentials = %w[code code_verifier assertion].to_h { |k| [k.to_sym, SecureRandom.alphanumeric(16)] }
      local.create_token_base(include_secret: true, grant_type: 'authorization_code', **credentials)
      expect(@issued.size).to(eq(3))
      [*@issued.flat_map(&:values), client_secret, *credentials.values].each { |value| expect(output.string).not_to(include(value)) }
      expect(output.string).to(include('result_data_raw', '-> "{', 'access_token', 'id_token', 'bearer', 'client_secret', 'refresh_token', 'code_verifier', 'assertion'))
    end
  end
end
