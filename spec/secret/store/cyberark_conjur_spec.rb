# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# cspell:ignore Fpassword

# Unit tests for Aspera::Secret::Store::CyberarkConjur — local server with the answers of Conjur (checked with Conjur open source).

require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/cyberark_conjur'
require_relative 'cyberark_helper'
require 'tmpdir'

RSpec.describe(Aspera::Secret::Store::CyberarkConjur) do
  include CyberarkHelper

  # Maximum size of a list of the server
  let(:page_size) { 3 }
  let(:api_key) { SecureRandom.alphanumeric(32) }
  let(:password) { SecureRandom.alphanumeric(24) }
  let(:special) { 'ops/sp ace+a&b%c?d#é' }
  let(:json_value) { JSON.generate('username' => 'my_user', 'password' => password, 'port' => 5432, 'nested' => {'a' => 1}) }
  # Identifier → value, `nil`: no value, `:denied`: no permission
  let(:variables) { {'ops/db/password' => password, 'ops/json' => json_value, special => password, 'ops/empty' => nil, 'ops/denied' => :denied, 'top' => password} }
  # Valid API key, and access tokens given
  let(:state) { {api_key: api_key, tokens: [], lifetime: 480} }

  let(:answer) do
    lambda do |request|
      path, query = request[:uri].split('?')
      if request[:method].eql?('POST')
        next [401, 'text/plain', ''] unless path.eql?('/authn/my%20org/host%2Fmy%20app/authenticate') && request[:body].eql?(state[:api_key])
        now = Time.now.to_i
        payload = Base64.strict_encode64(JSON.generate(iat: now, exp: now + state[:lifetime], sub: SecureRandom.hex(8)))
        state[:tokens].push(Base64.strict_encode64(JSON.generate(protected: 'x', payload: payload, signature: SecureRandom.hex(32))))
        next [200, 'text/plain', state[:tokens].last]
      end
      next [401, 'text/plain', 'Malformed authorization token'] unless !state[:tokens].empty? && request[:header]['authorization'].eql?("Token token=\"#{state[:tokens].last}\"")
      if path.eql?('/resources/my%20org/variable')
        options = URI.decode_www_form(query.to_s).to_h
        limit = Integer(options.fetch('limit', page_size))
        next [422, 'application/json', '{}'] if limit > page_size
        next [200, 'application/json', JSON.generate(variables.keys.sort.drop(options.fetch('offset', 0).to_i).first(limit).map { |id| {'id' => "my org:variable:#{id}"} })]
      end
      value = variables[URI.decode_uri_component(path.delete_prefix('/secrets/my%20org/variable/'))]
      case value
      when nil then [404, 'application/json', '{"error":{"code":"not_found"}}']
      when :denied then [403, 'text/html', '']
      else [200, 'application/octet-stream', value]
      end
    end
  end

  def create(params = {})
    Aspera::Secret::Store::Factory.create({type: 'cyberark', source: 'conjur', url: 'http://127.0.0.1:1', account: 'my org', login: 'host/my app', api_key: api_key}.merge(params))
  end

  def with_store(params = {})
    with_server(answer) { |port, requests| yield(create({url: "http://127.0.0.1:#{port}"}.merge(params)), requests) }
  end

  def value(store, path, field = nil) = store.read_reference(ref(path, field))[:value]

  it 'reads a variable, with an encoded identifier and one login' do
    with_store do |store, requests|
      expect(value(store, 'ops/db/password')).to(eq(password))
      expect(value(store, 'ops/db/password', 'password')).to(eq(password))
      expect(value(store, special)).to(eq(password))
      expect(requests.map { |r| "#{r[:method]} #{r[:uri]}" }).to(eq([
        'POST /authn/my%20org/host%2Fmy%20app/authenticate',
        'GET /secrets/my%20org/variable/ops%2Fdb%2Fpassword',
        'GET /secrets/my%20org/variable/ops%2Fdb%2Fpassword',
        'GET /secrets/my%20org/variable/ops%2Fsp%20ace%2Ba%26b%25c%3Fd%23%C3%A9'
      ]))
      expect { value(store, 'ops/db/password', 'username') }.to(raise_error(Aspera::Secret::NotFound, 'no field: username'))
      expect(store.get(label: 'ops/db/password')).to(eq({label: 'ops/db/password', password: password}))
      expect(store.read_fields(ref('ops/db/password'))[:fields]).to(eq(['password']))
    end
  end

  it 'reads the fields of a JSON object, `password` by default' do
    with_store do |store, _|
      expect(value(store, 'ops/json')).to(eq(password))
      expect(value(store, 'ops/json', 'password')).to(eq(password))
      expect(value(store, 'ops/json', 'port')).to(eq('5432'))
      expect(store.read_fields(ref('ops/json'))[:fields]).to(eq(%w[username password port]))
      expect(store.get(label: 'ops/json')).to(eq({label: 'ops/json', username: 'my_user', password: password, port: '5432'}))
    end
  end

  it 'lists all pages of variables, and folders' do
    with_store do |store, _|
      expect(store.ids).to(match_array(variables.keys.map { |id| {label: id} }))
      expect(store.list_folder('')).to(eq([{name: 'ops', folder: true}, {name: 'top', folder: false}]))
      expect(store.list_folder('ops/')).to(eq([
        {name: 'db', folder: true}, {name: 'denied', folder: false}, {name: 'empty', folder: false}, {name: 'json', folder: false}, {name: 'sp ace+a&b%c?d#é', folder: false}
      ]))
      expect { store.list_folder('..') }.to(raise_error(Aspera::Secret::Error, 'invalid path: ..'))
      allow(Aspera::Log.log).to(receive(:warn))
      expect(store.all.map { |s| s[:label] }).to(contain_exactly('ops/db/password', 'ops/json', special, 'top'))
      expect(Aspera::Log.log).to(have_received(:warn).once)
    end
  end

  it 'refuses a binary value, and skips it in the list of all secrets' do
    variables.replace('bin' => "\xFF\x00".b, 'top' => password)
    with_store do |store, _|
      expect { value(store, 'bin') }.to(raise_error(Aspera::Secret::Error, 'the secret has a binary value: not supported'))
      expect(store.read_fields(ref('bin'))[:fields]).to(eq([]))
      allow(Aspera::Log.log).to(receive(:warn)) { |&block| expect(block.call).to(start_with('bin: ')) }
      expect(store.all).to(eq([{label: 'top', password: password}]))
      expect(Aspera::Log.log).to(have_received(:warn).once)
    end
  end

  it 'gives a short reason of errors' do
    with_store do |store, requests|
      expect { value(store, 'ops/empty') }.to(raise_error(Aspera::Secret::NotFound, 'CyberArk Conjur: 404: no variable, no value, or not visible for login'))
      expect { value(store, 'ops/denied') }.to(raise_error(Aspera::Secret::Error, 'CyberArk Conjur: 403: login has no permission to read the value'))
      expect(store.get(label: 'none', exception: false)).to(be_nil)
      requests.clear
      ['a/../b', 'a//b', '/a', "a\nb"].each { |path| expect { store.get(label: path) }.to(raise_error(Aspera::Secret::Error, /\Ainvalid path/)) }
      expect(requests).to(be_empty)
    end
    with_store({api_key: SecureRandom.alphanumeric(32)}) do |store, _|
      expect { value(store, 'top') }.to(raise_error(Aspera::Secret::AuthenticationError, 'CyberArk Conjur: 401: login refused, check login and its API key'))
    end
    with_server(->(_) { [200, 'text/html', '<html>'] }) do |port, _|
      expect { value(create(url: "http://127.0.0.1:#{port}"), 'top') }.to(raise_error(Aspera::Secret::Error, /unexpected response to authentication/))
    end
  end

  it 'gets a new token before the end of its lifetime, and when it is refused' do
    with_store do |store, _|
      clock = 1000
      allow(store).to(receive(:monotonic_time)) { clock }
      value(store, 'top')
      clock += 319
      value(store, 'top')
      expect(state[:tokens].size).to(eq(1))
      clock += 2
      value(store, 'top')
      expect(state[:tokens].size).to(eq(2))
      # Not known by the server any more
      state[:tokens].push('revoked')
      expect(value(store, 'top')).to(eq(password))
      expect(state[:tokens].size).to(eq(4))
      # Refused again: no endless loop
      state[:api_key] = SecureRandom.hex(8)
      state[:tokens].push('revoked')
      expect { value(store, 'top') }.to(raise_error(Aspera::Secret::AuthenticationError))
    end
  end

  it 'reads the API key again when its file is modified' do
    Dir.mktmpdir do |folder|
      path = File.join(folder, 'api_key')
      File.write(path, "#{api_key}\n")
      with_store({api_key: "@file:#{path}"}) do |store, _|
        expect(store.info).to(include(source: 'conjur', account: 'my org', login: 'host/my app', auth: 'API key file'))
        value(store, 'top')
        renewed = SecureRandom.alphanumeric(32)
        File.write(path, renewed)
        state[:api_key] = renewed
        File.utime(Time.now + 5, Time.now + 5, path)
        expect(value(store, 'top')).to(eq(password))
        expect(state[:tokens].size).to(eq(2))
      end
    end
  end

  it 'logs neither values, nor API key, nor token' do
    with_store do |store, _|
      logs = full_logs do
        value(store, 'ops/json', 'password')
        store.ids
      end
      expect(logs).to(include('CyberArk Conjur: POST http://127.0.0.1:'))
      [password, api_key, *state[:tokens]].each { |secret| expect(logs).not_to(include(secret)) }
    end
  end

  it 'checks its parameters' do
    expect { create(url: 'http://conjur.example.com') }.to(raise_error(Aspera::ParameterError, /\Aurl: expecting/))
    expect { create(api_key: '') }.to(raise_error(Aspera::Secret::Error, /\Aapi_key: expecting/))
    expect { Aspera::Secret::Store::Factory.create({type: 'cyberark', source: 'conjur', url: 'https://a'}) }.to(raise_error(Aspera::Secret::Error, 'missing keys: account, login, api_key'))
  end
end
