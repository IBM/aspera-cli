# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# The secrets of a store that has a REST API are not in logs, with a local server that plays 1Password Connect.

require_relative '../../../lib/aspera/secret/store/one_password_api'
require_relative '../../../lib/aspera/line_logger'
require_relative '../../../lib/aspera/log'
require 'securerandom'
require 'stringio'
require 'webrick'

RSpec.describe(Aspera::Secret::Store::QuietClient) do
  let(:secret) { SecureRandom.alphanumeric(20) }
  let(:other) { SecureRandom.alphanumeric(20) }

  around do |example|
    server = WEBrick::HTTPServer.new(BindAddress: '127.0.0.1', Port: 0, Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    server.mount_proc('/') { |request, response| answer(request, response) }
    thread = Thread.new { server.start }
    @url = "http://127.0.0.1:#{server.config[:Port]}"
    log = Aspera::Log.instance
    logger = log.logger
    session_cb = Aspera::Rest::Parameters.instance.session_cb
    @output = StringIO.new
    log.instance_variable_set(:@logger, Logger.new(@output).extend(Aspera::Log::TraceLevels))
    log.formatter = ->(_severity, _date, _program, message) { "#{Aspera::Secret::Hider.instance.hide_secrets_in_string(message.to_s)}\n" }
    log.level = :trace2
    # As `ascli` at level trace2: debug output of Net::HTTP
    Aspera::Rest::Parameters.instance.session_cb = ->(http) { http.set_debug_output(Aspera::LineLogger.new(:trace2)) }
    example.run
  ensure
    Aspera::Rest::Parameters.instance.session_cb = session_cb
    log.instance_variable_set(:@logger, logger)
    server.shutdown
    thread.join
  end

  def answer(request, response)
    response['Content-Type'] = 'application/json'
    response.body =
      if request.path.end_with?('/invalid') then "{#{secret}"
      elsif !request.path.end_with?('/items') then JSON.generate(id: 'I1', title: 'x', fields: [{id: 'password', type: 'CONCEALED', value: secret}])
      elsif request.query['filter'].to_s.include?('none') then '[]'
      else JSON.generate([{id: 'I1', title: 'x'}])
      end
  end

  it 'has no secret in logs, at all levels' do
    store = Aspera::Secret::Store::OnePasswordApi.new(url: @url, token: SecureRandom.hex, vault_id: 'V1')
    expect(store.get(label: 'x')[:password]).to(eq(secret))
    store.set({label: 'none', password: other}) # HashiCorpIgnore
    expect(@output.string).to(include('v1/vaults/V1/items'))
    [secret, other].each { |value| expect(@output.string).not_to(include(value)) }
  end

  it 'has no part of the response in the error of an invalid JSON' do
    expect { described_class.new(base_url: @url).read('invalid') }.to(raise_error(Aspera::Secret::Error, 'HTTP 200: invalid JSON in response'))
  end
end
