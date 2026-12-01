# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/rest'
require_relative '../lib/aspera/oauth/client/generic'
require 'securerandom'
require 'base64'
require 'json'
require 'uri'
require 'webrick'

RSpec.describe(Aspera::OAuth::Generic) do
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
  let(:scope) { 'https://outlook.office365.com/.default' }
  let(:client_secret) { SecureRandom.alphanumeric(16) }

  around do |example|
    factory = Aspera::OAuth::Factory.instance
    previous = factory.instance_variable_get(:@persist)
    factory.persist_mgr = store
    example.run
  ensure
    factory.instance_variable_set(:@persist, previous)
  end

  # Local token end point: each request is recorded in `@requests` (`Authorization` header and form body)
  around do |example|
    @requests = []
    requests = @requests
    server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    server.mount_proc('/oauth2/token') do |req, res|
      requests.push(authorization: req['Authorization'], body: URI.decode_www_form(req.body).to_h)
      res['Content-Type'] = 'application/json'
      res.body = JSON.generate('access_token' => SecureRandom.alphanumeric(16), 'token_type' => 'Bearer', 'expires_in' => 3600)
    end
    thread = Thread.new { server.start }
    sleep(0.01) until server.status.eql?(:Running)
    @url = "http://127.0.0.1:#{server.config[:Port]}/oauth2"
    example.run
  ensure
    server&.shutdown
    thread&.join
  end

  # @param client_id [String] Client ID, given with HTTP Basic
  # @param creator_params [Hash] Other parameters of the creator
  # @return [Aspera::OAuth::Generic] Token creator with the `client_credentials` grant
  def client_credentials(client_id, **creator_params)
    described_class.new(
      grant_type: 'client_credentials',
      base_url:   @url,
      auth:       {type: :basic, username: client_id, password: client_secret},
      params:     {scope: scope},
      **creator_params
    )
  end

  it 'sends grant type and scope in the body, and the client with HTTP Basic' do
    client_credentials('client_a').token
    expect(@requests.size).to(eq(1))
    expect(@requests.first[:body]).to(eq('grant_type' => 'client_credentials', 'scope' => scope))
    expect(@requests.first[:authorization]).to(eq("Basic #{Base64.strict_encode64("client_a:#{client_secret}")}"))
  end

  it 'has a token for each client of HTTP Basic' do
    client_credentials('client_a').token
    client_credentials('client_b').token
    client_credentials('client_a').token
    expect(@requests.size).to(eq(2))
    expect(store.data.size).to(eq(2))
  end

  it 'has a token for each value of cache_ids of the caller' do
    client_credentials('client_a', cache_ids: ['sender_a']).token
    client_credentials('client_a', cache_ids: ['sender_b']).token
    client_credentials('client_a', cache_ids: ['sender_a']).token
    expect(@requests.size).to(eq(2))
    expect(store.data.size).to(eq(2))
  end

  it 'keeps the cache id of a grant without client' do
    apikey = SecureRandom.alphanumeric(12)
    creator = described_class.new(base_url: 'https://iam.cloud.ibm.com/identity', grant_type: 'urn:ibm:params:oauth:grant-type:apikey', response_type: 'cloud_iam', apikey: apikey)
    expect(creator.instance_variable_get(:@token_cache_id)).to(eq("token_iam_cloud_ibm_com_generic_apikey_#{apikey.downcase}_cloud_iam"))
  end
end
