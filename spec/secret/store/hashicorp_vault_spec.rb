# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::HashicorpVault: requests of its client, and where it sends its token — local servers.
# References, token file and AppRole: see `reference_vault_spec.rb`.

require_relative '../../../lib/aspera/secret/store/hashicorp_vault'
require_relative '../../../lib/aspera/secret/resolver'
require 'json'
require 'securerandom'
require 'stringio'
require 'tmpdir'
require 'webrick'

RSpec.describe(Aspera::Secret::Store::HashicorpVault) do
  let(:token) { SecureRandom.hex(16) }
  let(:password) { SecureRandom.alphanumeric(20) }

  # Starts a server on this computer during the block
  # @param answer [Proc] Called with request and response, returns the body as Hash
  # @yieldparam url      [String]
  # @yieldparam requests [Array<Hash>] Requests received: `method`, `uri`, `token`, `body`
  def with_server(answer)
    requests = []
    server = WEBrick::HTTPServer.new(BindAddress: '127.0.0.1', Port: 0, Logger: WEBrick::Log.new(StringIO.new), AccessLog: [])
    server.mount_proc('/') do |request, response|
      requests.push({method: request.request_method, uri: request.unparsed_uri, token: request['X-Vault-Token'], body: request.body})
      response['Content-Type'] = 'application/json'
      response.body = JSON.generate(answer.call(request, response))
    end
    thread = Thread.new { server.start }
    sleep(0.01) until server.status.eql?(:Running)
    yield("http://127.0.0.1:#{server.config[:Port]}", requests)
  ensure
    server&.shutdown
    thread&.join
  end

  def fail_with(response, code, *errors)
    response.status = code
    {errors: errors}
  end

  def secret_data(fields) = {data: {data: fields, metadata: {version: 1, created_time: '2026-10-31T10:00:00Z'}}}

  def store(url, **params) = described_class.new(url: url, token: token, **params)

  def resolver(url, params = {})
    Aspera::Secret::Resolver.new({'cache_ttl' => 0, 'stores' => {'s' => {'type' => 'vault', 'url' => url, 'token' => token}.merge(params)}})
  end

  describe 'redirect' do
    # Any path is redirected once to its normal form, or always if `endless`
    def redirect_to(base, endless: false)
      lambda do |request, response|
        next secret_data({password: password}) if request.path.end_with?('/normal') && !endless
        response.status = 307
        response['Location'] = "#{base}/v1/kv/data/normal"
        {}
      end
    end

    it 'is followed on the same server' do
      with_server(redirect_to('')) do |url, requests|
        expect(resolver(url).resolve('secret://s/kv/app#password')).to(eq(password))
        expect(requests.map { |request| request[:uri] }).to(eq(['/v1/kv/data/app', '/v1/kv/data/normal']))
      end
    end

    it 'is refused to another server, which receives neither the token nor the secret' do
      with_server(->(_request, _response) { secret_data({}) }) do |other_url, other_requests|
        with_server(redirect_to(other_url)) do |url, _|
          message = "Vault: redirected to another server: set url to #{other_url}"
          expect { resolver(url).resolve('secret://s/kv/app#password') }.to(raise_error(Aspera::Secret::Error, "secret reference secret://s/kv/app#password: #{message}"))
          expect { resolver(url, {'writable' => true}).write('secret://s/kv/app', {'password' => password}) }.to(raise_error(Aspera::Secret::Error, /#{message}\z/))
        end
        expect(other_requests).to(be_empty)
      end
    end

    it 'is not followed endlessly' do
      with_server(redirect_to('', endless: true)) do |url, requests|
        expect { resolver(url).resolve('secret://s/kv/app#password') }.to(raise_error(Aspera::Secret::Error, /: Vault: too many redirects by #{url}\z/))
        expect(requests.size).to(eq(4))
      end
    end
  end

  describe 'paths' do
    let(:answer) { ->(_request, _response) { secret_data({password: password}) } }

    it 'are refused if they are another path once decoded, without request' do
      with_server(answer) do |url, requests|
        resolver = resolver(url, {'allowed_prefixes' => ['kv/app/']})
        ['kv/app/%2e%2e/%2E%2e/secret', 'kv/app/.%2e/secret', 'kv/app/a%2f..%2f..%2fsecret', 'kv/app/%2f/secret'].each do |mount|
          [{}, {'mount' => mount}].each do |options|
            reference = Aspera::Secret.reference_text(store: 's', path: "#{mount}/hidden", options: options, field: 'password')
            expect { resolver.resolve(reference) }.to(raise_error(Aspera::Secret::Error, /: invalid path: /), reference)
          end
          expect { resolver.list('s', mount, {'mount' => mount}) }.to(raise_error(Aspera::Secret::Error, /: invalid path: /), mount)
        end
        expect(requests).to(be_empty)
      end
    end

    it 'are encoded, the mount too' do
      with_server(answer) do |url, requests|
        path = "my k\u00e9y/50% #1?/a%2eb"
        encoded = '50%25%20%231%3F/a%252eb'
        store(url).get(label: "50% \u00e9")
        resolver(url).resolve(Aspera::Secret.reference_text(store: 's', path: path, field: 'password'))
        resolver(url, {'writable' => true}).write(Aspera::Secret.reference_text(store: 's', path: path), {'password' => password})
        expect(requests.map { |request| request[:uri] }).to(eq(['/v1/secret/data/50%25%20%C3%A9', "/v1/my%20k%C3%A9y/data/#{encoded}", "/v1/my%20k%C3%A9y/data/#{encoded}"]))
      end
    end
  end

  describe 'token' do
    it 'of the user is not sent by the login with AppRole' do
      personal = SecureRandom.hex(16)
      allow(Vault::Defaults).to(receive(:token).and_return(personal))
      login = ->(request, _response) { request.path.end_with?('/login') ? {auth: {client_token: token, lease_duration: 60, policies: []}} : secret_data({password: password}) }
      with_server(login) do |url, requests|
        vault = described_class.new(url: url, approle: {role_id: 'my_role', secret_id: SecureRandom.uuid})
        expect(vault.get(label: 'app')).to(eq({password: password}))
        expect(requests.map { |request| request[:token] }).to(eq([nil, token]))
      end
    end

    it 'read again by a thread is used by another one, whose call was refused with the old token' do
      Dir.mktmpdir do |folder|
        path = File.join(folder, 'token')
        File.write(path, 'old')
        refused = Queue.new
        renewed = Queue.new
        answer = lambda do |request, response|
          next secret_data({password: password}) if request['X-Vault-Token'].eql?(token)
          # The file changes when both calls are received. The answer to the second one waits until the first thread has the new token
          refused.push(true)
          renewed.pop if request.path.end_with?('/slow')
          fail_with(response, 403, 'permission denied')
        end
        with_server(answer) do |url, _|
          vault = described_class.new(url: url, token: "@file:#{path}")
          slow = Thread.new { vault.get(label: 'slow') }
          refused.pop
          File.write(path, token)
          File.utime(Time.now + 5, Time.now + 5, path)
          expect(vault.get(label: 'fast')).to(eq({password: password}))
          renewed.push(true)
          expect(slow.value).to(eq({password: password}))
        end
      end
    end
  end

  describe '#all' do
    it 'skips a secret that the token cannot read, with a warning and without new login' do
      answer = lambda do |request, response|
        next {auth: {client_token: token, lease_duration: 60, policies: []}} if request.path.end_with?('/login')
        next {data: {keys: %w[app denied last]}} if request.query['list']
        next fail_with(response, 403, 'permission denied') if request.path.end_with?('/denied')
        secret_data({password: password})
      end
      with_server(answer) do |url, requests|
        warnings = []
        allow(Aspera::Log.log).to(receive(:warn)) { |&block| warnings.push(block.call) }
        vault = described_class.new(url: url, approle: {role_id: 'my_role', secret_id: SecureRandom.uuid})
        expect(vault.all.map { |entry| entry[:label] }).to(eq(%w[app last]))
        expect(warnings).to(eq(['denied: Vault: 403 permission denied']))
        expect(requests.count { |request| request[:uri].end_with?('/login') }).to(eq(1))
      end
    end

    it 'raises an error that is not for one secret' do
      with_server(->(_request, response) { fail_with(response, 403, 'permission denied') }) do |url, _|
        expect { store(url).all }.to(raise_error(Vault::HTTPClientError))
      end
      answer = ->(request, response) { request.query['list'] ? {data: {keys: %w[app]}} : fail_with(response, 503, 'Vault is sealed') }
      with_server(answer) do |url, _|
        expect { store(url).all }.to(raise_error(Vault::HTTPServerError))
      end
    end
  end

  describe '#write_reference' do
    def write(answer)
      with_server(answer) { |url, _| resolver(url, {'writable' => true}).write('secret://s/kv/app', {'password' => password}) }
    end

    it 'tells that the secret exists only when it is the reason' do
      expect { write(->(_request, response) { fail_with(response, 400, 'check-and-set parameter did not match the current version') }) }
        .to(raise_error(Aspera::Secret::Error, 'secret reference secret://s/kv/app: secret exists: kv/app'))
      expect { write(->(_request, response) { fail_with(response, 400, 'invalid data') }) }
        .to(raise_error(Aspera::Secret::Error, 'secret reference secret://s/kv/app: Vault: 400 invalid data'))
    end

    it 'tells that the secrets engine is not of version 2' do
      no_content = lambda do |_request, response|
        response.status = 204
        nil
      end
      expect { write(no_content) }.to(raise_error(Aspera::Secret::Error, 'secret reference secret://s/kv/app: kv is not the mount of a KV v2 secrets engine'))
    end
  end

  describe 'settings of the library' do
    let(:parameters) { Aspera::Rest::Parameters.instance }

    it 'give each request to the check of the application, before it is sent' do
      checked = []
      allow(parameters).to(receive(:egress_cb).and_return(lambda do |**request|
        checked.push(request)
        raise 'refused'
      end))
      with_server(->(_request, _response) { {} }) do |url, requests|
        expect { store(url).get(label: 'app') }.to(raise_error('refused'))
        expect(checked).to(contain_exactly(hash_including(url: url, path: '/v1/secret/data/app', headers: hash_including('X-Vault-Token' => token))))
        expect(requests).to(be_empty)
      end
    end

    # The proxy of this test answers itself
    it 'give the proxy, but neither the debug output nor the validation of certificates' do
      connections = []
      with_server(->(_request, _response) { secret_data({password: password}) }) do |proxy_url, requests|
        proxy = URI.parse(proxy_url)
        allow(parameters).to(receive(:session_cb).and_return(lambda do |http|
          http.proxy_from_env = false
          http.proxy_address = proxy.host
          http.proxy_port = proxy.port
          http.verify_mode = OpenSSL::SSL::VERIFY_NONE
          http.set_debug_output(StringIO.new)
          connections.push(http)
        end))
        expect(store('http://vault.invalid:8200').get(label: 'app')).to(eq({password: password}))
        expect(requests.map { |request| request[:uri] }).to(eq(['http://vault.invalid:8200/v1/secret/data/app']))
        expect(connections.map(&:verify_mode)).to(eq([nil]))
        expect(connections.first.instance_variable_get(:@debug_output)).to(be_nil)
      end
    end

    it 'use the proxy of the environment' do
      saved = ENV.to_h
      with_server(->(_request, _response) { secret_data({password: password}) }) do |proxy_url, requests|
        ENV.delete('no_proxy')
        ENV.delete('NO_PROXY')
        ENV['http_proxy'] = proxy_url
        expect(store('http://vault.invalid:8200').get(label: 'app')).to(eq({password: password}))
        expect(requests.size).to(eq(1))
      end
    ensure
      ENV.replace(saved)
    end
  end
end
