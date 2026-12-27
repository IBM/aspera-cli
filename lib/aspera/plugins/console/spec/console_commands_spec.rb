# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands of plugin console: the requests they send to Console and what they return, the API is answered by the examples.

require 'spec_helper'
require 'aspera/cli/test_kit'
require 'aspera/cli/context'
require 'securerandom'
require_relative '../commands'

RSpec.describe(Aspera::Plugins::Console::Commands) do
  include Aspera::Cli::TestKit

  # A plugin of the gem: no plugin folder to add
  def plugin_folders = []

  let(:url) { 'https://console.example.com/aspera/console' }
  # Generated: the specs hold no secret
  let(:password) { SecureRandom.hex(8) }

  # @return [Aspera::Cli::Result] Result of command `console <args>`
  def console(*args)
    ascli('console', *args, "--url=#{url}", '--username=my_user', "--password=#{password}")
  end

  # Every request is answered with `body`
  def answer(body, status: 200)
    http_answers { http_response(body, status: status) }
  end

  # @return [Array<String>] Method and path (below the URL of Console) of each request
  def sent = http_requests.map { |request| "#{request.operation} #{request.path.delete_prefix('/aspera/console/')}" }

  describe 'transfer current' do
    it 'lists transfers, authenticated with options username and password' do
      answer([{'id' => 7, 'contact' => 'a', 'name' => 'n', 'status' => 'running', 'other' => 1}])
      result = console('transfer', 'current', 'list', '--query=@json:{"from":"2026-01-02 03:04:05","to":"2026-01-03 03:04:05"}')
      expect(sent).to(eq(['GET api/transfers']))
      expect(http_requests.first.query).to(eq({'from' => '2026-01-02 03:04:05', 'to' => '2026-01-03 03:04:05'}))
      expect(http_requests.first.headers['authorization']).to(eq("Basic #{["my_user:#{password}"].pack('m0')}"))
      expect(result.data).to(eq([{'id' => 7, 'contact' => 'a', 'name' => 'n', 'status' => 'running', 'other' => 1}]))
      expect(result.fields).to(eq(%w[id contact name status]))
    end

    it 'returns an empty list' do
      answer([])
      expect(console('transfer', 'current', 'list').data).to(eq([]))
    end

    it 'sends an extended filter as numbered fields' do
      answer([])
      console('transfer', 'current', 'list', '--query=@json:{"filter":"(name eq my file)and(status ne done)"}')
      query = http_requests.first.query
      expect(query.except('from', 'to')).to(eq({
        'filter1' => 'name', 'comp1' => 'eq', 'val1' => 'my file',
        'filter2' => 'status', 'comp2' => 'ne', 'val2' => 'done'
      }))
    end

    ['name eq a', '(name)'].each do |filter|
      it "refuses the invalid filter `#{filter}` without request" do
        expect { console('transfer', 'current', 'list', "--query=@json:{\"filter\":\"#{filter}\"}") }
          .to(raise_error(Aspera::Cli::BadArgument, /Invalid (filter|expression)/))
        expect(http_requests).to(be_empty)
      end
    end

    it 'shows a transfer' do
      answer({'id' => '42'})
      expect(console('transfer', 'current', 'show', '42').data).to(eq({'id' => '42'}))
      expect(sent).to(eq(['GET api/transfers/42']))
    end

    it 'lists the files of a transfer, 100 at most by default' do
      answer([{'name' => 'f'}])
      expect(console('transfer', 'current', 'files', '42').data).to(eq([{'name' => 'f'}]))
      console('transfer', 'current', 'files', '42', '--query=@json:{"limit":5}')
      expect(sent).to(eq(['GET api/transfers/42/files'] * 2))
      expect(http_requests.map(&:query)).to(eq([{'limit' => '100'}, {'limit' => '5'}]))
    end

    it 'submits a transfer' do
      answer({'id' => 1}, status: 201)
      expect(console('transfer', 'current', 'submit', '@json:{"source":"a"}').data).to(eq({'id' => 1}))
      expect(sent).to(eq(['POST api/transfers']))
      expect(http_requests.first.json).to(eq({'source' => 'a'}))
    end

    %w[start pause cancel resume].each do |verb|
      it "does `#{verb}` with a PUT" do
        answer({'id' => 42})
        expect(console('transfer', 'current', verb, '42').data).to(eq({'id' => 42}))
        expect(sent).to(eq(["PUT api/transfers/42/#{verb}"]))
      end
    end

    it 'reruns a transfer with a POST' do
      answer({'id' => 43})
      expect(console('transfer', 'current', 'rerun', '42').data).to(eq({'id' => 43}))
      expect(sent).to(eq(['POST api/transfers/42/rerun']))
    end

    {'change_rate' => {'target_rate_kbps' => 1000}, 'change_policy' => {'rate_policy' => 'fair'}}.each do |verb, body|
      it "does `#{verb}` with a PUT and its body" do
        answer({'id' => 42})
        console('transfer', 'current', verb, '42', "@json:#{JSON.generate(body)}")
        expect(sent).to(eq(["PUT api/transfers/42/#{verb}"]))
        expect(http_requests.first.json).to(eq(body))
      end
    end
  end

  describe 'transfer queue' do
    it 'lists the transfers of a queue' do
      answer([{'id' => 1}])
      expect(console('transfer', 'queue', '3', 'list').data).to(eq([{'id' => 1}]))
      expect(sent).to(eq(['GET api/queues/3/items']))
    end

    %w[move_forwards move_back].each do |verb|
      it "does `#{verb}` on a transfer of a queue" do
        answer({'id' => 42})
        console('transfer', 'queue', '3', verb, '42')
        expect(sent).to(eq(["PUT api/queues/3/items/42/#{verb}"]))
      end
    end
  end

  describe 'transfer smart' do
    it 'lists, submits and pauses smart transfers' do
      answer([{'id' => 5}])
      expect(console('transfer', 'smart', 'list').data).to(eq([{'id' => 5}]))
      console('transfer', 'smart', 'submit', '5', '@json:{"source_paths":["a"]}')
      answer({'id' => 5})
      console('transfer', 'smart', 'pause', '5')
      expect(sent).to(eq(['GET api/smart_transfers', 'POST api/smart_transfers/5', 'PUT api/smart_transfers/5/pause']))
      expect(http_requests[1].json).to(eq({'source_paths' => ['a']}))
    end
  end

  describe 'endpoints, SSH keys and administration' do
    it 'lists endpoints and SSH keys' do
      answer([{'id' => 1}])
      expect(console('endpoint', 'list').data).to(eq([{'id' => 1}]))
      expect(console('ssh_key', 'list').data).to(eq([{'id' => 1}]))
      expect(sent).to(eq(['GET api/endpoints', 'GET api/ssh_keys']))
    end

    %w[email_server_update nodeapi_credentials_update].each do |verb|
      it "posts `#{verb}`, with the value given or an empty one" do
        answer({})
        expect(console('admin', verb).data).to(eq('complete'))
        console('admin', verb, '@json:{"a":1}')
        expect(sent).to(eq(["POST api/#{verb}"] * 2))
        expect(http_requests.map(&:json)).to(eq([{}, {'a' => 1}]))
      end
    end
  end

  describe 'health' do
    it 'is ok when the process and the API answer' do
      http_answers { |request| request.path.end_with?('health/up') ? 'up' : [] }
      result = console('health')
      expect(result.data.map { |item| item.values_at('component', 'status') }).to(eq([['console process', 'ok'], ['console api', 'ok']]))
      expect(sent).to(eq(['GET health/up', 'GET api/ssh_keys']))
      # The health page is read without authentication
      expect(http_requests.first.headers).not_to(have_key('authorization'))
    end

    it 'is critical for the API when the credentials are refused' do
      http_answers { |request| request.path.end_with?('health/up') ? 'up' : http_response({'error' => 'denied'}, status: 401) }
      expect(console('health').data.map { |item| item['status'] }).to(eq(%w[ok critical]))
    end

    it 'is critical for both when the server fails' do
      answer('boom', status: 500)
      expect(console('health').data.map { |item| item['status'] }).to(eq(%w[critical critical]))
    end
  end

  describe 'errors of the API' do
    {401 => 'Unauthorized', 404 => 'Not Found'}.each do |status, reason|
      it "fails on status #{status}" do
        answer({'error' => {'user_message' => 'no way'}}, status: status)
        expect { console('transfer', 'current', 'show', '42') }.to(raise_error(Aspera::Rest::CallError, /#{reason}|no way/))
      end
    end
  end

  describe 'detection of the server' do
    it 'finds Console below the standard path and reads its version' do
      http_answers do |request|
        next http_response('nothing here', status: 200) unless request.path.start_with?('/aspera/console/')
        http_response('<title>IBM Aspera Console</title> (v3.4.2)')
      end
      expect(described_class.detect('console.example.com')).to(eq({version: '3.4.2', url: url}))
      expect(sent).to(eq(['GET /login', 'GET login']))
      expect(http_requests.last.query).to(eq({'local' => 'true'}))
    end

    it 'finds nothing on another application' do
      answer('<title>other</title>')
      expect(described_class.detect('https://console.example.com')).to(be_nil)
    end
  end
end
