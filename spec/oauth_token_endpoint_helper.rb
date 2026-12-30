# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Local OAuth token endpoint and in-memory cache of tokens, for the specs of token creators and of their users (e.g. the mailer).

require_relative '../lib/aspera/oauth/client/factory'
require 'json'
require 'securerandom'
require 'uri'
require 'webrick'

RSpec.shared_context('with a local OAuth token endpoint') do
  # Requests received by the token endpoint: `authorization` (header), `body` (form), `token` (issued), `path`
  attr_reader :token_requests
  # Base URL of the token creator: the token endpoint is its path `token`
  attr_reader :token_endpoint_url

  # In-memory cache of tokens of `OAuth::Factory`
  let(:token_store) do
    Class.new do
      attr_reader :data

      def initialize; @data = {}; end
      def get(id); @data[id]; end
      def put(id, value); @data[id] = value; end
      def delete(id); @data.delete(id); end
      def garbage_collect(_category, _max_age = nil); []; end
    end.new
  end

  around do |example|
    factory = Aspera::OAuth::Factory.instance
    previous = factory.instance_variable_get(:@persist)
    factory.persist_mgr = token_store
    example.run
  ensure
    factory.instance_variable_set(:@persist, previous)
  end

  # Token endpoint: issues a new random token for each request
  around do |example|
    @token_requests = []
    requests = @token_requests
    server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    server.mount_proc('/oauth2/token') do |req, res|
      token = SecureRandom.alphanumeric(16)
      requests.push(authorization: req['Authorization'], body: URI.decode_www_form(req.body).to_h, token: token, path: req.path)
      res['Content-Type'] = 'application/json'
      res.body = JSON.generate('access_token' => token, 'token_type' => 'Bearer', 'expires_in' => 3600)
      # A kept-alive connection delays the shutdown of the server by 0.5 s
      res.keep_alive = false
    end
    # Refuses all requests
    server.mount_proc('/oauth2/refused') do |_req, res|
      res.status = 400
      res['Content-Type'] = 'application/json'
      res.body = JSON.generate('error' => 'invalid_client')
      res.keep_alive = false
    end
    # Login page instead of a token
    server.mount_proc('/oauth2/page') do |_req, res|
      res['Content-Type'] = 'text/html'
      res.body = '<html><title>Please log in</title></html>'
      res.keep_alive = false
    end
    thread = Thread.new { server.start }
    sleep(0.01) until server.status.eql?(:Running)
    @token_endpoint_url = "http://127.0.0.1:#{server.config[:Port]}/oauth2"
    example.run
  ensure
    server&.shutdown
    thread&.join
  end
end
