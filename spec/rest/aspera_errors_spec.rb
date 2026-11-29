# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/rest/aspera_errors'
require_relative '../../lib/aspera/rest/client'
require 'net/http'
require 'securerandom'

RSpec.describe(Aspera::Rest::ErrorAnalyzer) do
  # @param body    [Object]  Parsed body of the response
  # @param code    [String]  HTTP code
  # @param message [String]  HTTP message
  # @param analyzer [Aspera::Rest::ErrorAnalyzer]
  # @param handlers [Array<String>] Error handlers of the client of the API
  # @return [Aspera::Rest::CallError, nil] Error raised for the response
  def call_error(body, code: '400', message: 'Bad Request', analyzer: described_class.instance, handlers: [])
    req = Net::HTTP::Get.new('/api')
    req['host'] = 'example.com'
    analyzer.raise_on_error(req, body, instance_double(Net::HTTPResponse, code: code, message: message), handlers: handlers)
  rescue Aspera::Rest::CallError => e
    e
  end

  it 'has Aspera handlers registered once on require' do
    expect(call_error({'message' => 'boom'}).message).to(eq("boom\nGET example.com/api: 400 Bad Request"))
  end

  it 'gives the message of an OAuth error once, with its code' do
    error = call_error({'error' => 'invalid_grant', 'error_description' => 'bad key'})
    expect(error.message).to(eq("bad key (invalid_grant)\nGET example.com/api: 400 Bad Request"))
    expect(error.error_code).to(eq('invalid_grant'))
    expect(error.details).to(eq({}))
  end

  it 'gives the other fields as details, and not the code equal to the HTTP code' do
    error = call_error({'error' => {'code' => 404, 'reason' => 'Not Found', 'user_message' => 'Path not found', 'internal_message' => 'Path not found'}}, code: '404', message: 'Not Found')
    expect(error.message).to(eq("Path not found\nreason: Not Found\nGET example.com/api: 404 Not Found"))
    expect(error.error_code).to(eq(404))
    expect(error.details).to(eq({'reason' => 'Not Found', 'internal_message' => 'Path not found'}))
  end

  it 'finds an error with code 200 when the shape is always an error' do
    body = {'error' => {'code' => 32770, 'user_message' => 'Package creation failed', 'internal_message' => 'Missing metadata'}}
    expect(call_error(body, code: '200', message: 'OK').message).to(eq("Package creation failed (32770)\ninternal_message: Missing metadata"))
    expect(call_error({'message' => 'not an error'}, code: '200', message: 'OK')).to(be_nil)
  end

  it 'gives the HTTP status when no handler finds an error' do
    expect(call_error('<html/>', code: '502', message: 'Bad Gateway').message).to(eq('GET example.com/api: 502 Bad Gateway'))
  end

  describe 'a body that no handler recognizes' do
    it 'is given in an excerpt on one line, also JSON' do
      expect(call_error({'fault' => {'faultstring' => 'Invalid ApiKey'}}, code: '401', message: 'Unauthorized').message)
        .to(eq(%Q(body: {"fault":{"faultstring":"Invalid ApiKey"}}\nGET example.com/api: 401 Unauthorized)))
      expect(call_error("Service down\n  retry later", code: '503', message: 'Service Unavailable').message)
        .to(eq("body: Service down retry later\nGET example.com/api: 503 Service Unavailable"))
      expect(call_error('x' * 400, code: '500', message: 'Internal Server Error').message.lines.first.chomp).to(eq("body: #{'x' * 300}..."))
    end

    it 'has its secrets hidden' do
      secret = SecureRandom.hex(16)
      expect(call_error({'fault' => 'denied', 'password' => secret}).message).not_to(include(secret)) # HashiCorpIgnore
      expect(call_error(%Q({"fault":"denied","password":"#{secret}"})).message).not_to(include(secret)) # HashiCorpIgnore
    end

    it 'gives the title of an HTML page, unless it is the HTTP status, and nothing for a binary body' do
      page = ->(title) { "<!DOCTYPE html>\n<html><head><title>#{title}</title></head><body><h1>#{title}</h1></body></html>" }
      expect(call_error(page.call('Access Denied'), code: '403', message: 'Forbidden').message).to(eq("body: Access Denied\nGET example.com/api: 403 Forbidden"))
      expect(call_error(page.call('502 Bad Gateway'), code: '502', message: 'Bad Gateway').message).to(eq('GET example.com/api: 502 Bad Gateway'))
      expect(call_error("\x89PNG\r\n\x1A\n\x00".b, code: '500', message: 'Internal Server Error').message).to(eq('GET example.com/api: 500 Internal Server Error'))
      # Linear time on a page without end of title
      expect(call_error("<html>#{'<title' * 100_000}", code: '500', message: 'Internal Server Error').message).to(eq('GET example.com/api: 500 Internal Server Error'))
    end
  end

  it 'gives the method and the URL of the request, without credentials and query' do
    req = Net::HTTP::Get.new(URI('https://example.com:8443/api/v1/users?api_key=x#top'))
    http = instance_double(Net::HTTPResponse, code: '404', message: 'Not Found')
    expect { described_class.instance.raise_on_error(req, nil, http) }.to(raise_error(Aspera::Rest::CallError, 'GET https://example.com:8443/api/v1/users: 404 Not Found'))
    req = Net::HTTP::Delete.new(URI('https://example.com:443/api/v1/users/1'))
    expect { described_class.instance.raise_on_error(req, nil, http) }.to(raise_error(Aspera::Rest::CallError, 'DELETE https://example.com/api/v1/users/1: 404 Not Found'))
  end

  it 'gives the errors of the IBM Cloud IAM with their code' do
    error = call_error({'errorCode' => 'BXNIM0408E', 'errorMessage' => 'Provided refresh token is expired', 'context' => {'requestId' => 'x'}})
    expect(error.message).to(eq("Provided refresh token is expired (BXNIM0408E)\nGET example.com/api: 400 Bad Request"))
  end

  it 'gives each validation error of a Rails model' do
    expect(call_error({'errors' => {'name' => ['is missing'], 'url' => ['is invalid']}}).message.lines.map(&:chomp))
      .to(eq(['name: ["is missing"]', 'url: ["is invalid"]', 'GET example.com/api: 400 Bad Request']))
  end

  it 'has the generic handlers registered on require' do
    names = described_class.instance.instance_variable_get(:@error_handlers).map { |handler| handler[:name] }
    expect(names).to(include('error.user_message', 'error_description', 'error', 'errors{}'))
  end

  describe 'with its own handlers' do
    let(:analyzer) { described_class.send(:new) }

    # @return [Array<String>] Names of the generic handlers, in the order they are tried
    def names = analyzer.instance_variable_get(:@error_handlers).map { |handler| handler[:name] }

    it 'tries the generic handlers in order of addition, and refuses a name added twice' do
      analyzer.add_handler('generic 1', generic: true) { nil }
      analyzer.add_handler('product 1') { nil }
      analyzer.add_handler('generic 2', generic: true) { nil }
      expect(names).to(eq(['generic 1', 'generic 2']))
      expect { analyzer.add_handler('product 1') { nil } }.to(raise_error(Aspera::AssertError, /already added/))
    end

    it 'tries the handlers of the product of the API first, in the order of the client, and only for this API' do
      analyzer.add_simple_handler(name: 'b', path: ['b'], generic: true)
      analyzer.add_simple_handler(name: 'a', path: ['a'])
      analyzer.add_simple_handler(name: 'c', path: ['c'])
      body = {'a' => 'first', 'b' => 'second', 'c' => 'third'}
      expect(call_error(body, analyzer: analyzer, handlers: %w[c a]).message).to(eq("third\na: first\nb: second\nGET example.com/api: 400 Bad Request"))
      expect(call_error(body, analyzer: analyzer).message).to(eq("second\na: first\nc: third\nGET example.com/api: 400 Bad Request"))
    end

    it 'refuses a client that names a handler not added' do
      analyzer.add_handler('product', generic: false) { nil }
      expect { analyzer.assert_handlers(%w[product]) }.not_to(raise_error)
      expect { analyzer.assert_handlers(%w[product none]) }.to(raise_error(ArgumentError, /no error handler named: none/))
      expect { Aspera::Rest::Client.new(base_url: 'https://example.com', errors: ['none']) }.to(raise_error(ArgumentError, /none/))
      expect { Aspera::Rest::Client.new(base_url: 'https://example.com').call(operation: 'GET', errors: ['none']) }.to(raise_error(ArgumentError, /none/))
    end

    it 'ignores a handler that fails, or that gives no message' do
      allow(Aspera::Log.log).to(receive(:error))
      analyzer.add_handler('fails', generic: true) { raise 'bug' }
      analyzer.add_handler('empty', generic: true) { {messages: ['', nil]} }
      analyzer.add_handler('found', generic: true) { {messages: ['found']} }
      expect(call_error({}, analyzer: analyzer).message).to(eq("found\nGET example.com/api: 400 Bad Request"))
      expect(Aspera::Log.log).to(have_received(:error).with(no_args))
    end

    it 'removes the backtrace of a Ruby exception' do
      analyzer.add_handler('ruby', generic: true) { {messages: ["x.rb:1:in 'y': boom (RuntimeError)\n\tfrom /app/x.rb:12:in 'z'"]} }
      expect(call_error({}, analyzer: analyzer).message).to(eq("x.rb:1:in 'y': boom (RuntimeError)\nGET example.com/api: 400 Bad Request"))
    end
  end
end
