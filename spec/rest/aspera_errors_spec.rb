# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/rest/aspera_errors'
require 'net/http'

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
    expect(call_error({'message' => 'boom'}).message).to(eq("boom\nexample.com 400 Bad Request"))
  end

  it 'gives the message of an OAuth error once, with its code' do
    error = call_error({'error' => 'invalid_grant', 'error_description' => 'bad key'})
    expect(error.message).to(eq("bad key (invalid_grant)\nexample.com 400 Bad Request"))
    expect(error.error_code).to(eq('invalid_grant'))
    expect(error.details).to(eq({}))
  end

  it 'gives the other fields as details, and not the code equal to the HTTP code' do
    error = call_error({'error' => {'code' => 404, 'reason' => 'Not Found', 'user_message' => 'Path not found', 'internal_message' => 'Path not found'}}, code: '404', message: 'Not Found')
    expect(error.message).to(eq("Path not found\nreason: Not Found\nexample.com 404 Not Found"))
    expect(error.error_code).to(eq(404))
    expect(error.details).to(eq({'reason' => 'Not Found', 'internal_message' => 'Path not found'}))
  end

  it 'finds an error with code 200 when the shape is always an error' do
    body = {'error' => {'code' => 32770, 'user_message' => 'Package creation failed', 'internal_message' => 'Missing metadata'}}
    expect(call_error(body, code: '200', message: 'OK').message).to(eq("Package creation failed (32770)\ninternal_message: Missing metadata"))
    expect(call_error({'message' => 'not an error'}, code: '200', message: 'OK')).to(be_nil)
  end

  it 'gives the HTTP status when no handler finds an error' do
    expect(call_error('<html/>', code: '502', message: 'Bad Gateway').message).to(eq('example.com 502 Bad Gateway'))
  end

  it 'gives the errors of the IBM Cloud IAM with their code' do
    error = call_error({'errorCode' => 'BXNIM0408E', 'errorMessage' => 'Provided refresh token is expired', 'context' => {'requestId' => 'x'}})
    expect(error.message).to(eq("Provided refresh token is expired (BXNIM0408E)\nexample.com 400 Bad Request"))
  end

  it 'gives each validation error of a Rails model' do
    expect(call_error({'errors' => {'name' => ['is missing'], 'url' => ['is invalid']}}).message.lines.map(&:chomp))
      .to(eq(['name: ["is missing"]', 'url: ["is invalid"]', 'example.com 400 Bad Request']))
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
      expect(call_error(body, analyzer: analyzer, handlers: %w[c a]).message).to(eq("third\na: first\nb: second\nexample.com 400 Bad Request"))
      expect(call_error(body, analyzer: analyzer).message).to(eq("second\na: first\nc: third\nexample.com 400 Bad Request"))
    end

    it 'refuses a client that names a handler not added' do
      analyzer.add_handler('product', generic: false) { nil }
      expect { analyzer.assert_handlers(%w[product]) }.not_to(raise_error)
      expect { analyzer.assert_handlers(%w[product none]) }.to(raise_error(ArgumentError, /no error handler named: none/))
      expect { Aspera::Rest::Client.new(base_url: 'https://example.com', errors: ['none']) }.to(raise_error(ArgumentError, /none/))
    end

    it 'ignores a handler that fails, or that gives no message' do
      allow(Aspera::Log.log).to(receive(:error))
      analyzer.add_handler('fails', generic: true) { raise 'bug' }
      analyzer.add_handler('empty', generic: true) { {messages: ['', nil]} }
      analyzer.add_handler('found', generic: true) { {messages: ['found']} }
      expect(call_error({}, analyzer: analyzer).message).to(eq("found\nexample.com 400 Bad Request"))
      expect(Aspera::Log.log).to(have_received(:error).with(no_args))
    end

    it 'removes the backtrace of a Ruby exception' do
      analyzer.add_handler('ruby', generic: true) { {messages: ["x.rb:1:in 'y': boom (RuntimeError)\n\tfrom /app/x.rb:12:in 'z'"]} }
      expect(call_error({}, analyzer: analyzer).message).to(eq("x.rb:1:in 'y': boom (RuntimeError)\nexample.com 400 Bad Request"))
    end
  end
end
