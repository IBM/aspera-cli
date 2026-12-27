# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Specs of the bundle `api_contract`, written with the test kit of the public plugin API, as by the author of a plugin.
# Run by `spec/test_kit_spec.rb` in another process (as `rake test:plugins[spec/fixtures/plugin_api]` does), not with the specs of the gem (`.rspec`).

require 'aspera/cli/test_kit'
require 'base64'
require 'securerandom'

RSpec.describe('Bundle api_contract') do
  include Aspera::Cli::TestKit

  # URL of the API, answered by the spec
  let(:url) { 'https://api.example.com/v1' }

  # The dependency `api_contract_lib` is in another plugin folder
  def plugin_folders = super + [File.expand_path('../../../plugin_api_lib', __dir__)]

  it 'runs a command with its options, and gives its result' do
    expect(ascli('api_contract', 'values', '--contract-count=3').data).to(include('count' => 3, 'mixin' => 'mixed'))
    expect(ascli('api_contract', 'result', 'list')).to(be_a(Aspera::Cli::Result::ObjectList))
    expect(ascli('api_contract', 'engine').data).to(include('dependency' => 'shared code', 'main_folder' => true))
  end

  it 'raises the error of a command' do
    expect { ascli('api_contract', 'fail', 'argument') }.to(raise_error(Aspera::Cli::BadArgument, 'contract argument'))
  end

  it 'uses a session saved by the spec, and the one saved by a command' do
    expect { ascli('api_contract', 'info') }.to(raise_error(Aspera::Cli::BadArgument, /No session of plugin api_contract/))
    session_store.save({'token' => SecureRandom.alphanumeric(20), 'user' => 'spec'})
    expect(ascli('api_contract', 'info').data).to(include('user' => 'spec'))
    ascli('api_contract', 'logout')
    expect(session_store.load(mandatory: false)).to(be_nil)
    token = SecureRandom.alphanumeric(20)
    ascli('api_contract', 'login', token)
    expect(session_store.load).to(include('token' => token, 'user' => 'contract'))
  end

  it 'uses a value kept by the spec, and the one kept by a command' do
    persistency.put('api_contract_kept', 'by the spec')
    expect(ascli('api_contract', 'kept', 'load').data).to(eq('by the spec'))
    ascli('api_contract', 'kept', 'save', 'by a command')
    expect(persistency.get('api_contract_kept')).to(eq('by a command'))
  end

  it 'answers the requests of the plugin: structure, text, with the query decoded' do
    http_answers do |request|
      case request.path
      when '/v1/echo' then {'query' => request.query}
      when '/v1/text' then 'plain text'
      end
    end
    expect(ascli('api_contract', 'api', '/echo?name=a%20b&limit=10', "--url=#{url}").data).to(eq({'query' => {'name' => 'a b', 'limit' => '10'}}))
    expect(ascli('api_contract', 'api', 'text', "--url=#{url}").data).to(eq('plain text'))
    expect(http_requests.map(&:operation)).to(eq(%w[GET GET]))
    expect(http_requests.map(&:path)).to(eq(%w[/v1/echo /v1/text]))
  end

  it 'gives the requests with their headers and body' do
    password = SecureRandom.alphanumeric(16)
    http_answers do |request|
      case [request.operation, request.path]
      when ['POST', '/v1/items'] then {'created' => request.json['name']}
      when ['GET', '/v1/items'] then [{'name' => request.query['name']}]
      when ['GET', '/v1/echo'] then {'header' => request.headers['x-contract']}
      end
    end
    expect(ascli('api_contract', 'rest', "--url=#{url}", '--username=spec', "--password=#{password}").data)
      .to(eq({'created' => 'three', 'listed' => 'one', 'header' => 'yes', 'code' => '200'}))
    expect(http_requests.first.headers['authorization']).to(eq("Basic #{Base64.strict_encode64("spec:#{password}")}"))
  end

  it 'answers with a status' do
    http_answers { http_response({'error' => 'unauthorized'}, status: 401) }
    expect { ascli('api_contract', 'rest', "--url=#{url}", '--username=spec', "--password=#{SecureRandom.alphanumeric(16)}") }
      .to(raise_error(Aspera::Rest::CallError, /unauthorized/))
  end

  it 'fails on a request without answer' do
    http_answers { |request| {} if request.path.eql?('/v1/known') }
    expect { ascli('api_contract', 'api', 'other', "--url=#{url}") }
      .to(raise_error(Aspera::Cli::TestKit::UnexpectedRequest, "No answer of http_answers to: GET #{url}/other"))
  end
end
