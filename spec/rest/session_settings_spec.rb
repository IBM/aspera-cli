# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/rest'
require_relative '../../lib/aspera/oauth/client/generic'
require_relative '../../lib/aspera/secret/hider'
require 'bundler/setup'
require 'securerandom'
require 'tmpdir'

RSpec.describe(Aspera::Rest::SessionSettings) do
  let(:url) { 'https://server.example.com:9092/api' }
  let(:parameters) { Aspera::Rest::Parameters.instance }
  let(:password) { SecureRandom.alphanumeric(12) }

  # @return [Net::HTTP] Session, not started, as created by `Rest.start_http_session` for a client
  def session_of(client, base_url = client.base_url)
    http = nil
    allow_any_instance_of(Net::HTTP).to(receive(:start)) { |instance| http = instance }
    Aspera::Rest.start_http_session(base_url, session: client.params[:session])
    http
  end

  # @return [Net::HTTP] Session, not started, of a client with these settings
  def session_with(**settings) = session_of(Aspera::Rest::Client.new(base_url: url, session: settings))

  describe 'tls' do
    it 'validates the certificates by default, and with other settings' do
      expect(session_with(read_timeout: 5).verify_mode).not_to(eq(OpenSSL::SSL::VERIFY_NONE))
    end

    it 'does not validate the certificate of the server with insecure' do
      expect(session_with(tls: {insecure: true}).verify_mode).to(eq(OpenSSL::SSL::VERIFY_NONE))
    end

    it 'validates the certificate of another server, for a copy of the client' do
      client = Aspera::Rest::Client.new(base_url: url, session: {tls: {insecure: true}})
      ['https://other.example.com:9092', 'https://server.example.com'].each do |other|
        copy = Aspera::Rest::Client.new(**client.params, base_url: other)
        expect(session_of(copy).verify_mode).not_to(eq(OpenSSL::SSL::VERIFY_NONE), other)
      end
      expect(session_of(Aspera::Rest::Client.new(**client.params, base_url: 'https://SERVER.example.com:9092/x')).verify_mode).to(eq(OpenSSL::SSL::VERIFY_NONE))
    end

    it 'validates the certificate with insecure false, when the common settings do not' do
      parameters.session_cb = lambda do |http|
        http.verify_mode = OpenSSL::SSL::VERIFY_NONE
        http.verify_hostname = false
      end
      expect(session_with(read_timeout: 5).verify_mode).to(eq(OpenSSL::SSL::VERIFY_NONE))
      expect(session_with(tls: {insecure: false})).to(have_attributes(verify_mode: OpenSSL::SSL::VERIFY_PEER, verify_hostname: true))
    end

    it 'uses the trusted certificates of files, folders and the system' do
      Dir.mktmpdir do |folder|
        store = instance_double(OpenSSL::X509::Store)
        allow(OpenSSL::X509::Store).to(receive(:new).and_return(store))
        file = File.join(folder, 'ca.pem').tap { |path| File.write(path, '') }
        expect(store).to(receive(:set_default_paths))
        expect(store).to(receive(:add_file).with(file))
        expect(store).to(receive(:add_path).with(folder))
        expect(session_with(tls: {trusted_certs: ['DEF', file, folder]}).cert_store).to(be(store))
      end
    end
  end

  describe 'proxy' do
    let(:proxy) { {url: 'http://proxy.example.com:3128', username: 'user', password: password} }

    it 'is used with its credentials, which are hidden and given to the check of what is sent' do
      sent = []
      parameters.egress_cb = ->(**request) { sent.push(request) }
      http = session_with(proxy: proxy)
      expect(http).to(have_attributes(proxy_address: 'proxy.example.com', proxy_port: 3128, proxy_user: 'user', proxy_pass: password))
      expect(sent).to(eq([{url: 'http://proxy.example.com:3128', auth: {username: 'user', password: password}}]))
      expect(Aspera::Secret::Hider.instance.hide_secrets_in_string("x #{password}")).not_to(include(password))
    end

    it 'without URL: does not use the one of the environment nor of the common settings' do
      parameters.session_cb = ->(http) { http.proxy_address = 'common.example.com' }
      stub_const('ENV', ENV.to_h.merge('https_proxy' => 'http://env.example.com:1', 'http_proxy' => 'http://env.example.com:1'))
      expect(session_with(read_timeout: 5).proxy?).to(be_truthy)
      expect(session_with(proxy: {url: nil}).proxy?).to(be_falsey)
    end

    it 'refuses a URL with credentials, without showing them' do
      expect { session_with(proxy: {url: "http://user:#{password}@proxy.example.com"}) }.to(raise_error(Aspera::ParameterError) { |e| expect(e.message).not_to(include(password)) })
    end
  end

  it 'changes only the settings given, over the common ones' do
    parameters.session_cb = lambda do |http|
      http.read_timeout = 1
      http.open_timeout = 2
    end
    expect(session_with(read_timeout: 30)).to(have_attributes(read_timeout: 30, open_timeout: 2))
  end

  it 'applies to the login server, whose certificate is validated on another host' do
    client = lambda do |auth_url|
      Aspera::Rest::Client.new(base_url: url, session: {tls: {insecure: true}, read_timeout: 30}, auth: {type: :oauth2, grant_method: :generic, grant_type: 'client_credentials', base_url: auth_url})
    end
    expect(session_of(client.call('https://server.example.com:9092/auth').oauth.api)).to(have_attributes(verify_mode: OpenSSL::SSL::VERIFY_NONE, read_timeout: 30))
    other = session_of(client.call('https://login.example.com/auth').oauth.api)
    expect(other.read_timeout).to(eq(30))
    expect(other.verify_mode).not_to(eq(OpenSSL::SSL::VERIFY_NONE))
  end

  [
    {verify_mode: 0}, {read_timeout: 'x'}, {read_timeout: -1}, {retry_max: -1}, {retry_max: 1.5}, {retry_max: '1'}, {tls: {insecure: 'yes'}}, {tls: {ignore: []}}, {tls: {trusted_certs: []}},
    {tls: {trusted_certs: ['/not/found']}}, {proxy: {pac: 'x'}}, {proxy: {url: 'ftp://proxy.example.com'}}, {proxy: 'http://proxy.example.com'}
  ].each do |settings|
    it "refuses #{settings}" do
      expect { session_with(**settings) }.to(raise_error(Aspera::ParameterError))
    end
  end

  it 'does not show the credentials of the proxy' do
    settings = described_class.create({proxy: {url: 'http://proxy.example.com', password: password}}, url: url)
    expect(settings.inspect).to(eq('#<Aspera::Rest::SessionSettings server.example.com:9092>'))
    expect(settings).to(be_frozen)
  end
end
