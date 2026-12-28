# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::CyberarkCcp — local server that answers as described in the documentation of CCP.

require_relative '../../../lib/aspera/secret/resolver'
require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/cyberark_ccp'
require_relative 'cyberark_helper'
require 'tmpdir'

RSpec.describe(Aspera::Secret::Store::CyberarkCcp) do
  include CyberarkHelper

  let(:password) { SecureRandom.alphanumeric(24) }
  let(:account) do
    {
      'Content' => password, 'UserName' => 'my_user', 'Address' => 'https://example.com', 'Safe' => 'Ops', 'Folder' => 'Root', 'Name' => 'My App-db',
      'PolicyID' => 'Oracle', 'PasswordChangeInProcess' => 'False', 'Database' => ''
    }
  end
  # Response of the server
  let(:answer) { ->(_request) { [200, 'application/json; charset=utf-8', JSON.generate(account)] } }

  def create(params = {}) = Aspera::Secret::Store::Factory.create({type: 'cyberark', source: 'ccp', url: 'http://127.0.0.1:1', app_id: 'my app'}.merge(params))

  def error(status, code)
    ->(_request) { [status, 'application/json', JSON.generate('ErrorCode' => code, 'ErrorMsg' => 'text of server')] }
  end

  it 'reads an account by safe and object' do
    with_server(answer) do |port, requests|
      store = create(url: "http://127.0.0.1:#{port}/")
      expect(store.read_reference(ref('Ops/My App-db'))).to(eq({value: password, version: nil, updated_time: nil}))
      expect(requests).to(contain_exactly(include(method: 'GET', uri: '/AIMWebService/api/Accounts?AppID=my%20app&Safe=Ops&Object=My%20App-db&QueryFormat=Exact')))
      {'password' => password, 'username' => 'my_user', 'url' => 'https://example.com', 'Content' => password, 'PolicyID' => 'Oracle'}.each do |field, value|
        expect(store.read_reference(ref('Ops/My App-db', field))[:value]).to(eq(value))
      end
      expect { store.read_reference(ref('Ops/My App-db', 'none')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: none'))
      expect(store.read_fields(ref('Ops/My App-db'))[:fields]).to(contain_exactly('password', 'username', 'url', 'Safe', 'Folder', 'Name', 'PolicyID', 'PasswordChangeInProcess'))
      expect(store.get(label: 'Ops/My App-db')).to(include(label: 'Ops/My App-db', password: password, username: 'my_user', url: 'https://example.com', PolicyID: 'Oracle'))
    end
  end

  it 'uses the default safe, the folder and the name of the web service' do
    with_server(answer) do |port, requests|
      store = create(url: "http://localhost:#{port}/site", safe: 'ops', folder: 'Root\\a', web_service: 'My.Service')
      expect(store.get(label: 'my app-db')[:password]).to(eq(password))
      expect(requests.first[:uri]).to(eq('/site/My.Service/api/Accounts?AppID=my%20app&Safe=ops&Folder=Root%5Ca&Object=my%20app-db&QueryFormat=Exact'))
      expect(store.info).to(eq({source: 'ccp', url: "http://localhost:#{port}/site", web_service: 'My.Service', app_id: 'my app', safe: 'ops', folder: 'Root\\a', auth: 'none'}))
    end
  end

  it 'sends nothing for a path that could select another account' do
    with_server(answer) do |port, requests|
      store = create(url: "http://127.0.0.1:#{port}")
      [
        'Ops/a&Safe=Other', 'Ops&Query=x/a', 'Ops/a;Safe=Other', 'Ops/a%26b', 'Ops/a+b', 'Ops/.*', "Ops/a\nb", 'Ops/', '/a', 'a', 'Ops/a/b', '..'
      ].each do |path|
        reference = Aspera::Secret::Reference.new(text: 't', store: 's', path: path, options: {}, field: nil)
        expect { store.check_reference(reference) }.to(raise_error(Aspera::Secret::Error), path)
        expect { store.get(label: path, exception: false) }.to(raise_error(Aspera::Secret::Error), path)
      end
      expect(requests).to(be_empty)
    end
  end

  it 'refuses an account that is not the one of the path' do
    with_server(answer) do |port, _|
      store = create(url: "http://127.0.0.1:#{port}")
      expect { store.read_reference(ref('Ops/My App')) }.to(raise_error(Aspera::Secret::NotFound, /not the one of the path/))
      expect { store.read_reference(ref('Other/My App-db')) }.to(raise_error(Aspera::Secret::NotFound, /not the one of the path/))
    end
  end

  it 'gives a short reason of errors, without text of the server' do
    not_found = Aspera::Secret::NotFound
    refused = Aspera::Secret::AuthenticationError
    other = Aspera::Secret::Error
    [
      [error(404, 'APPAP004E'), not_found, '404 APPAP004E: account not found, or not allowed for the application'],
      [error(400, 'APPAP228E'), not_found, /\A400 APPAP228E: several accounts match/],
      [error(403, 'APPAP306E'), refused, /\A403 APPAP306E: authentication of the application refused/],
      [error(200, 'APPAP282E'), other, '200 APPAP282E: a change of the password is in progress'],
      [error(400, 'APPAP999E'), other, '400 APPAP999E: request refused'],
      [error(500, "bad #{password}"), other, '500: request refused'],
      [->(_) { [403, 'text/html', "<p>#{password}</p>"] }, refused, /\A403: access refused, check the client certificate/],
      [->(_) { [302, 'text/html', ''] }, other, '302: request refused'],
      [->(_) { [200, 'text/html', "not json #{password}"] }, other, 'the response is not JSON, check url'],
      [->(_) { [200, 'application/json', '[]'] }, other, 'unexpected response, check url']
    ].each do |server_answer, type, reason|
      with_server(server_answer) do |port, _|
        expect { create(url: "http://127.0.0.1:#{port}").read_reference(ref('Ops/a')) }.to(raise_error do |e|
          expect(e).to(be_an_instance_of(type))
          expect(e.message.delete_prefix('CyberArk CCP: ')).to(match(reason))
          expect(e.full_message).not_to(include(password))
        end)
      end
    end
    with_server(error(404, 'APPAP004E')) { |port, _| expect(create(url: "http://127.0.0.1:#{port}").get(label: 'Ops/a', exception: false)).to(be_nil) }
  end

  it 'is read only, without list' do
    store = create
    [-> { store.set({label: 'a', password: password}) }, -> { store.delete(label: 'a') }, -> { store.write_reference(ref('a/b'), {}) }].each do |write|
      expect(&write).to(raise_error(Aspera::Secret::Error, 'CyberArk CCP: read only store: create and delete secrets in CyberArk'))
    end
    [-> { store.ids }, -> { store.all }, -> { store.list_folder('') }].each { |list| expect(&list).to(raise_error(Aspera::Secret::Error, /accounts cannot be listed/)) }
  end

  it 'checks its parameters' do
    [
      [{url: 'http://ccp.example.com'}, 'url: https is required, http is accepted only for localhost'],
      [{url: 'http://127.0.0.1.example.com'}, 'url: https is required, http is accepted only for localhost'],
      [{url: 'https://u:p@ccp.example.com'}, /\Aurl: expecting/],
      [{url: 'https://ccp.example.com?a=b'}, /\Aurl: expecting/],
      [{url: 'ftp://ccp.example.com'}, /\Aurl: expecting/],
      [{url: 'https://a b'}, 'url: not a valid URL'],
      [{app_id: 'a&b'}, /\Aapp_id: characters/],
      [{safe: 'a;b'}, /\Asafe: characters/],
      [{web_service: '../x'}, /\Aweb_service: /],
      [{key_passphrase: password}, 'key, key_passphrase: cert is required'],
      [{cert: '/no/such/file'}, 'cert: no such file: /no/such/file'],
      [{ca_file: '/no/such/file'}, 'ca_file: no such file: /no/such/file'],
      [{account: 'a'}, 'unsupported keys: account']
    ].each { |params, message| expect { create(params) }.to(raise_error(Aspera::Secret::Error, message)) }
    expect { Aspera::Secret::Store::Factory.create({type: 'cyberark', source: 'ccp', safe: 'a'}) }.to(raise_error(Aspera::Secret::Error, 'missing keys: url, app_id'))
  end

  describe 'with TLS' do
    # Same keys for all examples: slow to generate
    before(:all) do
      @folder = Dir.mktmpdir
      @authority = CyberarkHelper::Authority.new
      @server = @authority.issue('server', 'subjectAltName' => 'IP:127.0.0.1')
      cert, key = @authority.issue('my-client')
      @passphrase = SecureRandom.alphanumeric(24)
      files = {
        'ca.pem'        => @authority.certificate.to_pem,
        'client.pem'    => cert.to_pem,
        'client.key'    => key.to_pem,
        'both.pem'      => cert.to_pem + key.to_pem,
        'encrypted.key' => key.to_pem(OpenSSL::Cipher.new('aes-256-cbc'), @passphrase),
        'pass.txt'      => "#{@passphrase}\n",
        'other.key'     => OpenSSL::PKey::RSA.new(2048).to_pem
      }
      files.each { |name, content| File.write(File.join(@folder, name), content, perm: 0o600) }
    end

    after(:all) { FileUtils.rm_rf(@folder) }

    let(:mutual_tls) do
      trusted = OpenSSL::X509::Store.new
      trusted.add_cert(@authority.certificate)
      {
        SSLEnable: true, SSLCertificate: @server.first, SSLPrivateKey: @server.last, SSLCertificateStore: trusted,
        SSLVerifyClient: OpenSSL::SSL::VERIFY_PEER | OpenSSL::SSL::VERIFY_FAIL_IF_NO_PEER_CERT
      }
    end

    def file(name) = File.join(@folder, name)

    def read(port, params)
      create({url: "https://127.0.0.1:#{port}"}.merge(params)).read_reference(ref('Ops/My App-db'))[:value]
    end

    it 'authenticates with a client certificate' do
      with_server(answer, mutual_tls) do |port, requests|
        [
          {cert: file('client.pem'), key: file('client.key')},
          {cert: file('both.pem')},
          {cert: file('client.pem'), key: file('encrypted.key'), key_passphrase: @passphrase},
          {cert: file('client.pem'), key: file('encrypted.key'), key_passphrase: "@file:#{file('pass.txt')}"}
        ].each { |params| expect(read(port, params.merge(ca_file: file('ca.pem')))).to(eq(password)) }
        expect(requests.map { |r| r[:client] }).to(eq(['/CN=my-client'] * 4))
      end
    end

    it 'fails without client certificate, or with a wrong key' do
      with_server(answer, mutual_tls) do |port, requests|
        [
          [{}, /\ACyberArk CCP: cannot connect: /],
          [{cert: file('client.pem')}, /\Akey: cannot read a private key/],
          [{cert: file('ca.pem'), key: file('client.key')}, 'key: not the private key of cert'],
          [{cert: file('client.pem'), key: file('other.key')}, 'key: not the private key of cert'],
          [{cert: file('client.key')}, /\Acert: no certificate/],
          [{cert: file('client.pem'), key: file('encrypted.key')}, /\Akey: .*check its passphrase/],
          [{cert: file('client.pem'), key: file('encrypted.key'), key_passphrase: password}, /\Akey: .*check its passphrase/]
        ].each { |params, message| expect { read(port, params.merge(ca_file: file('ca.pem'))) }.to(raise_error(Aspera::Secret::Error, message)) }
        expect(requests).to(be_empty)
      end
    end

    it 'always validates the certificate of the server' do
      parameters = Aspera::Rest::Parameters.instance
      saved = parameters.session_cb
      # As option `insecure` of `ascli`
      parameters.session_cb = ->(http) { http.verify_mode = OpenSSL::SSL::VERIFY_NONE }
      with_server(answer, mutual_tls) do |port, requests|
        expect { read(port, {cert: file('both.pem')}) }.to(raise_error(Aspera::Secret::Error, /cannot connect: .*certificate verify failed/))
        expect(requests).to(be_empty)
      end
    ensure
      parameters.session_cb = saved
    end
  end

  it 'logs neither the password nor the passphrase' do
    with_server(answer) do |port, _|
      logs = full_logs do
        store = create(url: "http://127.0.0.1:#{port}")
        store.read_reference(ref('Ops/My App-db'))
        store.get(label: 'Ops/My App-db')
      end
      expect(logs).to(include('CyberArk CCP: GET http://127.0.0.1:'))
      expect(logs).not_to(include(password))
    end
  end

  it 'reports an unreachable server with the reference' do
    port = with_server(answer) { |used, _| used }
    resolver = Aspera::Secret::Resolver.new({'stores' => {'c' => {'type' => 'cyberark', 'source' => 'ccp', 'url' => "http://127.0.0.1:#{port}", 'app_id' => 'a'}}})
    expect { resolver.resolve('secret://c/Ops/a') }.to(raise_error(Aspera::Secret::Error, %r{\Asecret reference secret://c/Ops/a: CyberArk CCP: cannot connect: }))
  end
end
