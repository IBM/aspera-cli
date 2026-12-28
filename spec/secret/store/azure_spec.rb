# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::Azure — local server for Key Vault, the login server and the metadata service, and a local command `az`.

require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/azure'
require_relative '../../../lib/aspera/secret/resolver'
require_relative '../../../lib/aspera/cli/vault_manager'
require_relative '../../../lib/aspera/line_logger'
require 'json'
require 'rbconfig'
require 'securerandom'
require 'stringio'
require 'tmpdir'
require 'webrick'

RSpec.describe(Aspera::Secret::Store::Azure) do
  # Values of secrets are generated, none in source
  let(:client_secret) { SecureRandom.alphanumeric(20) }
  let(:value) { SecureRandom.alphanumeric(20) }
  let(:field_secret) { "#{SecureRandom.alphanumeric(20)}\"é" }
  let(:scope) { 'https://vault.azure.net/.default' }
  let(:version) { SecureRandom.hex(16) }
  # Name => value, attributes
  let(:secrets) do
    {
      'plain'    => {value: value},
      'account'  => {value: JSON.generate({username: 'my_user', password: field_secret, port: 33_001, nested: {a: 1}})},
      'disabled' => {value: value, attributes: {'enabled' => false}},
      'old'      => {value: value, attributes: {'exp' => Time.now.to_i - 60}}
    }
  end
  let(:params) { {url: @base_url, tenant_id: 'my-tenant', client_id: 'my-client', client_secret: client_secret, authority: @base_url, scope: scope} }
  let(:store) { described_class.new(**params) }

  def reference(text) = Aspera::Secret.parse_reference("secret://az/#{text}")

  def reply(res, code, data)
    res.status = code
    res['Content-Type'] = 'application/json; charset=utf-8'
    res.body = JSON.generate(data)
    # A kept-alive connection delays the shutdown of the server by 0.5 s
    res.keep_alive = false
  end

  def vault_error(res, code, name, message, inner: nil)
    reply(res, code, {'error' => {'code' => name, 'message' => message, 'innererror' => inner && {'code' => inner}}.compact})
  end

  def new_token
    SecureRandom.alphanumeric(32).tap { |token| @tokens.push(token) }
  end

  # Login server: client credentials flow
  def login(req, res)
    form = URI.decode_www_form(req.body).to_h
    @logins.push(form.merge('path' => req.path))
    return reply(res, 401, {'error' => 'invalid_client', 'error_description' => "AADSTS7000215: Invalid client secret provided. Ensure the value is sent.\r\nTrace ID: 1", 'error_codes' => [7_000_215]}) unless form['client_secret'].eql?(@accepted_secret || client_secret)
    reply(res, 200, {'token_type' => 'Bearer', 'expires_in' => @lifetime, 'access_token' => new_token})
  end

  # Metadata service of a VM: numbers are texts
  def metadata(req, res)
    @logins.push(req.query.merge('header' => req['Metadata']))
    return reply(res, 400, {'error' => 'invalid_request', 'error_description' => 'Identity not found'}) if req.query['client_id'].eql?('none')
    reply(res, 200, {'access_token' => new_token, 'expires_in' => @lifetime.to_s, 'token_type' => 'Bearer'})
  end

  def key_vault(req, res)
    @requests.push(req.unparsed_uri)
    return vault_error(res, 401, 'Unauthorized', 'AKV10032: Invalid issuer. Expected one of x.') unless @tokens.last && req['Authorization'].eql?("Bearer #{@tokens.last}")
    _, _, name, requested = req.path.split('/')
    return list(req, res) if name.nil?
    secret = secrets[name]
    if secret.nil? || ![nil, version].include?(requested)
      vault_error(res, 404, 'SecretNotFound', "A secret with (name/id) #{name} was not found in this key vault. If you recently deleted this secret you may be able to recover it.")
    elsif secret.dig(:attributes, 'enabled').eql?(false)
      vault_error(res, 403, 'Forbidden', 'Operation get is not allowed on a disabled secret.', inner: 'SecretDisabled')
    else
      reply(res, 200, {'value' => secret[:value], 'id' => "#{@base_url}/secrets/#{name}/#{version}", 'attributes' => {'enabled' => true, 'updated' => 1_700_000_000}.merge(secret[:attributes] || {})})
    end
  end

  # One secret per page
  def list(req, res)
    index = req.query['$skiptoken'].to_i
    name, secret = secrets.to_a[index]
    data = {'value' => [{'id' => "#{@base_url}/secrets/#{name}", 'attributes' => {'enabled' => true}.merge(secret[:attributes] || {})}], 'nextLink' => nil}
    data['nextLink'] = "#{@next_host || @base_url}/secrets?api-version=#{req.query['api-version']}&$skiptoken=#{index + 1}" if index + 1 < secrets.size
    reply(res, 200, data)
  end

  around do |example|
    @tokens = []
    @logins = []
    @requests = []
    @lifetime = 3600
    server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    server.mount_proc('/my-tenant/oauth2/v2.0/token') { |req, res| login(req, res) }
    server.mount_proc('/metadata/identity/oauth2/token') { |req, res| metadata(req, res) }
    server.mount_proc('/secrets') { |req, res| key_vault(req, res) }
    thread = Thread.new { server.start }
    sleep(0.01) until server.status.eql?(:Running)
    @base_url = "http://127.0.0.1:#{server.config[:Port]}"
    example.run
  ensure
    server&.shutdown
    thread&.join
  end

  describe 'parameters' do
    let(:vault_url) { 'https://my-vault.vault.azure.net' }
    let(:application) { params.merge(url: vault_url).except(:authority, :scope) }

    it 'finds the login server and the scope of the Azure cloud from the URL' do
      expect(described_class.new(**application).info).to(eq({
        url: vault_url, auth: 'client_credentials', tenant_id: 'my-tenant', client_id: 'my-client', authority: 'https://login.microsoftonline.com', scope: scope
      }))
      expect(described_class.new(**application, url: 'https://my-vault.vault.usgovcloudapi.net/').info)
        .to(include(url: 'https://my-vault.vault.usgovcloudapi.net', authority: 'https://login.microsoftonline.us', scope: 'https://vault.usgovcloudapi.net/.default'))
      expect(described_class.new(**application, url: 'https://my-vault.vault.azure.cn').info)
        .to(include(authority: 'https://login.partner.microsoftonline.cn', scope: 'https://vault.azure.cn/.default'))
    end

    it 'requires authority and scope for another domain: a token is not sent to an unknown server by default' do
      other = application.merge(url: 'https://vault.azure.net.example.com')
      expect { described_class.new(**other) }.to(raise_error(Aspera::ParameterError, /\Aazure scope: required/))
      expect { described_class.new(**other, scope: scope) }.to(raise_error(Aspera::ParameterError, /\Aazure authority: required/))
      expect(described_class.new(url: other[:url], auth: 'cli', scope: scope).info).to(eq({url: other[:url], auth: 'cli', scope: scope}))
    end

    it 'refuses a URL that is not HTTPS, but for the local host' do
      ['http://my-vault.vault.azure.net', 'my-vault.vault.azure.net', "#{vault_url}/secrets", 'https://a@my-vault.vault.azure.net', 'https://my vault', nil].each do |url|
        expect { described_class.new(**application, url: url) }.to(raise_error(Aspera::ParameterError, 'azure url: expecting https://<host>[:<port>] (http:// only for localhost)'))
      end
      expect { described_class.new(**application, authority: 'http://login.example.com') }.to(raise_error(Aspera::ParameterError, 'azure authority: expecting https://<host>[:<port>] (http:// only for localhost)'))
    end

    it 'checks the parameters of each authentication' do
      expect { described_class.new(url: vault_url) }.to(raise_error(Aspera::ParameterError, 'azure auth client_credentials: missing parameters: tenant_id, client_id, client_secret'))
      expect { described_class.new(**application, auth: 'cli') }.to(raise_error(Aspera::ParameterError, 'azure auth cli: unsupported parameters: client_id, client_secret'))
      expect { described_class.new(url: vault_url, auth: 'managed_identity', tenant_id: 't') }.to(raise_error(Aspera::ParameterError, 'azure auth managed_identity: unsupported parameters: tenant_id'))
      expect { described_class.new(url: vault_url, auth: 'none') }.to(raise_error(Aspera::ParameterError, /azure auth/))
      expect { described_class.new(url: vault_url, auth: 'cli', tenant_id: 'a&b') }.to(raise_error(Aspera::ParameterError, /\Aazure tenant_id/))
      expect { described_class.new(url: vault_url, auth: 'cli', scope: 'https://a/.default&b') }.to(raise_error(Aspera::ParameterError, /\Aazure scope/))
    end

    it 'is created by the factory, without secret in inspect' do
      created = Aspera::Secret::Store::Factory.create({'type' => 'azure', 'url' => vault_url, 'auth' => 'cli'})
      expect(created).to(be_a(described_class))
      expect(store.inspect).not_to(include(client_secret))
      expect { Aspera::Secret::Store::Factory.check({type: 'azure', token: 't'}) }.to(raise_error(Aspera::Secret::Error, 'unsupported keys: token'))
    end
  end

  describe 'references' do
    it 'reads the value, its version and time, with one token' do
      expect(store.read_reference(reference('plain'))).to(eq({value: value, version: version, updated_time: Time.at(1_700_000_000).utc}))
      expect(store.read_reference(reference("plain?version=#{version}#password"))[:value]).to(eq(value))
      expect(@requests).to(eq(['/secrets/plain?api-version=2025-07-01', "/secrets/plain/#{version}?api-version=2025-07-01"]))
      expect(@logins).to(eq([{
        'path' => '/my-tenant/oauth2/v2.0/token', 'grant_type' => 'client_credentials', 'client_id' => 'my-client', 'client_secret' => client_secret, 'scope' => scope
      }]))
    end

    it 'reads a field of a JSON object, `password` by default' do
      expect(store.read_reference(reference('account#password'))[:value]).to(eq(field_secret))
      expect(store.read_reference(reference('account#port'))[:value]).to(eq('33001'))
      expect(store.read_reference(reference('account'))[:value]).to(eq(field_secret))
      expect { store.read_reference(reference('account#none')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: none'))
      expect { store.read_reference(reference('account#nested')) }.to(raise_error(Aspera::Secret::Error, 'field nested is not a string'))
      expect { store.read_reference(reference('plain#username')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: username'))
    end

    it 'takes a value that looks like JSON, but is not, as a text' do
      secrets['plain'][:value] = "{#{value}"
      expect(store.read_reference(reference('plain#password'))[:value]).to(eq("{#{value}"))
    end

    it 'gives the names of fields' do
      expect(store.read_fields(reference('plain'))).to(eq({fields: ['password'], version: version, updated_time: Time.at(1_700_000_000).utc}))
      expect(store.read_fields(reference('account'))[:fields]).to(eq(%w[username password port]))
    end

    it 'refuses invalid names, versions and options, without request' do
      ['a/b', '..', 'my_secret', 'plain?version=1/2', 'plain?mount=x'].each do |text|
        expect { store.check_reference(reference(text)) }.to(raise_error(Aspera::Secret::Error, /invalid name|invalid version|unsupported options/))
      end
      expect(@logins).to(be_empty)
    end

    it 'warns when the secret is expired: Key Vault gives its value' do
      allow(Aspera::Log.log).to(receive(:warn)) { |&block| expect(block.call).to(match(/\AKey Vault: old: expired since /)) }
      expect(store.read_reference(reference('old'))[:value]).to(eq(value))
      expect(Aspera::Log.log).to(have_received(:warn).once)
    end

    it 'gives short reasons, without secret, with the resolver' do
      resolver = Aspera::Secret::Resolver.new({stores: {az: params.merge(type: 'azure')}})
      expect(resolver.resolve('secret://az/plain')).to(eq(value))
      expect { resolver.resolve('secret://az/none') }
        .to(raise_error(Aspera::Secret::NotFound, 'secret reference secret://az/none: Key Vault: 404 SecretNotFound: A secret with (name/id) none was not found in this key vault.'))
      expect { resolver.resolve('secret://az/disabled') }
        .to(raise_error(Aspera::Secret::Error, 'secret reference secret://az/disabled: Key Vault: 403 SecretDisabled: Operation get is not allowed on a disabled secret.'))
    end
  end

  describe 'labels' do
    it 'lists the secrets of all pages, without the disabled ones' do
      expect(store.ids).to(eq([{label: 'plain'}, {label: 'account'}, {label: 'old'}]))
      expect(@requests.size).to(eq(4))
      expect(store.list_folder('')).to(eq([{name: 'account', folder: false}, {name: 'old', folder: false}, {name: 'plain', folder: false}]))
      expect { store.list_folder('', {'version' => '1'}) }.to(raise_error(Aspera::Secret::Error, 'unsupported options: version'))
    end

    it 'skips a secret that is refused, with a warning' do
      # Disabled since the listing
      allow(store).to(receive(:ids).and_return([{label: 'plain'}, {label: 'disabled'}]))
      warnings = []
      allow(Aspera::Log.log).to(receive(:warn)) { |&block| warnings.push(block.call) }
      expect(store.all).to(eq([{label: 'plain', password: value}]))
      expect(warnings).to(eq(['disabled: Key Vault: 403 SecretDisabled: Operation get is not allowed on a disabled secret.']))
    end

    it 'does not follow a page on another server' do
      @next_host = 'https://example.com'
      expect { store.ids }.to(raise_error(Aspera::Secret::Error, 'Key Vault: the next page is on another server'))
    end

    it 'gets a value, or the fields of a JSON object' do
      expect(store.get(label: 'plain')).to(eq({label: 'plain', password: value}))
      expect(store.get(label: 'account')).to(include(label: 'account', username: 'my_user', password: field_secret))
      expect(store.get(label: 'none', exception: false)).to(be_nil)
      expect { store.get(label: 'none') }.to(raise_error(Aspera::Secret::NotFound))
      secrets.delete('disabled')
      expect(store.all.map { |entry| entry[:label] }).to(eq(%w[plain account old]))
    end
  end

  describe 'token' do
    it 'is requested again shortly before its expiry' do
      @lifetime = 30
      2.times { store.get(label: 'plain') }
      expect(@logins.size).to(eq(2))
    end

    it 'is requested again once when refused' do
      store.get(label: 'plain')
      @tokens.push('revoked')
      expect(store.get(label: 'plain')[:password]).to(eq(value))
      expect(@logins.size).to(eq(2))
      allow(self).to(receive(:new_token).and_return('refused'))
      @tokens.push('other')
      expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::AuthenticationError, 'Key Vault: 401 Unauthorized: AKV10032: Invalid issuer.'))
      expect(@logins.size).to(eq(3))
    end

    it 'gives the reason of the login server, without request to the vault' do
      @accepted_secret = 'other'
      expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::AuthenticationError, 'access token refused: 401 invalid_client: AADSTS7000215: Invalid client secret provided.'))
      expect(@logins.size).to(eq(1))
      expect(@requests).to(be_empty)
    end

    it 'uses the secret in a file, read again' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'client_secret')
        File.write(path, "#{SecureRandom.alphanumeric(20)}\n")
        store = described_class.new(**params, client_secret: "@file:#{path}")
        expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::AuthenticationError))
        File.write(path, "#{client_secret}\n")
        expect(store.get(label: 'plain')[:password]).to(eq(value))
      end
    end

    it 'gives a short reason when the server is not reachable' do
      port = TCPServer.open('127.0.0.1', 0) { |server| server.addr[1] }
      allow(Aspera::Rest::Parameters.instance).to(receive(:retry_max).and_return(0))
      expect { described_class.new(**params, authority: "http://127.0.0.1:#{port}").get(label: 'plain') }.to(raise_error(Aspera::Secret::Error, /\Acannot connect: /))
    end
  end

  describe 'managed identity' do
    let(:params) { {url: @base_url, auth: 'managed_identity', scope: scope} }

    before { stub_const("#{described_class}::METADATA_URL", @base_url) }

    it 'uses the metadata service, without proxy' do
      # As option `http.proxy` of `ascli`
      proxy = lambda do |http|
        http.proxy_from_env = false
        http.proxy_address = '127.0.0.1'
        http.proxy_port = 1
      end
      allow(Aspera::Rest::Parameters.instance).to(receive(:session_cb).and_return(proxy))
      expect(described_class.new(**params, client_id: 'my-identity').send(:managed_identity_token)).to(eq([@tokens.last, 3600]))
      expect(@logins).to(eq([{'api-version' => '2018-02-01', 'resource' => 'https://vault.azure.net', 'client_id' => 'my-identity', 'header' => 'true'}]))
    end

    it 'reads a secret, or gives the reason' do
      expect(store.get(label: 'plain')[:password]).to(eq(value))
      expect { described_class.new(**params, client_id: 'none').get(label: 'plain') }
        .to(raise_error(Aspera::Secret::AuthenticationError, 'access token refused: 400 invalid_request: Identity not found'))
    end
  end

  # A program `az` in the PATH: on Windows, it is a file `.cmd`, as the one of Azure CLI
  describe 'Azure CLI' do
    let(:params) { {url: @base_url, auth: 'cli', scope: scope, tenant_id: 'my-tenant'} }
    let(:folder) { Dir.mktmpdir }
    let(:arguments_file) { File.join(folder, 'arguments.json') }

    around do |example|
      path = ENV.fetch('PATH')
      example.run
    ensure
      ENV['PATH'] = path
      FileUtils.rm_rf(folder)
    end

    # @param code [String] Ruby code of the program
    def install_az(code)
      script = File.join(folder, 'az.rb')
      File.write(script, "require 'json'\nFile.write(#{arguments_file.inspect}, JSON.generate(ARGV))\n#{code}\n")
      if Gem.win_platform?
        File.write(File.join(folder, 'az.cmd'), "@\"#{RbConfig.ruby}\" \"#{script}\" %*\r\n")
      else
        program = File.join(folder, 'az')
        File.write(program, "#!/bin/sh\nexec \"#{RbConfig.ruby}\" \"#{script}\" \"$@\"\n")
        File.chmod(0o755, program)
      end
      ENV['PATH'] = [folder, ENV.fetch('PATH')].join(File::PATH_SEPARATOR)
    end

    it 'uses the token of the user signed in' do
      token = new_token
      allow(Aspera::Environment).to(receive(:secure_execute).and_call_original)
      install_az("puts JSON.generate({accessToken: #{token.inspect}, expiresOn: 'ignored', expires_on: Time.now.to_i + 3600, tokenType: 'Bearer'})")
      expect(store.get(label: 'plain')[:password]).to(eq(value))
      expect(JSON.parse(File.read(arguments_file))).to(eq(%W[account get-access-token --scope #{scope} --output json --tenant my-tenant]))
      # The output has the token
      expect(Aspera::Environment).to(have_received(:secure_execute).with(any_args, hash_including(log_output: false)))
    end

    it 'reads the local time of expiry of former versions' do
      install_az("puts JSON.generate({accessToken: #{new_token.inspect}, expiresOn: (Time.now + 3600).strftime('%Y-%m-%d %H:%M:%S.000000')})")
      expect(store.send(:cli_token).last).to(be_within(60).of(3600))
    end

    it 'gives the reason when not signed in, or with an unexpected output' do
      install_az(%q{$stderr.puts("WARNING: a warning\nERROR: Please run 'az login' to setup account."); exit(1)})
      expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::AuthenticationError, "command az: Please run 'az login' to setup account."))
      install_az(%q{$stderr.puts("ERROR: AADSTS700082: The refresh token has expired due to inactivity. Interactive authentication is needed. Please run:\naz login"); exit(1)})
      expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::AuthenticationError, 'command az: AADSTS700082: The refresh token has expired due to inactivity. Sign in with az login.'))
      install_az("puts('text')")
      expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::Error, 'command az: unexpected output'))
    end

    it 'gives the reason when the command is missing' do
      ENV['PATH'] = folder
      expect { store.get(label: 'plain') }.to(raise_error(Aspera::Secret::Error, /\Acommand az not found/))
    end
  end

  describe 'logs' do
    around do |example|
      log = Aspera::Log.instance
      logger = log.logger
      session_cb = Aspera::Rest::Parameters.instance.session_cb
      @output = StringIO.new
      log.instance_variable_set(:@logger, Logger.new(@output).extend(Aspera::Log::TraceLevels))
      log.formatter = ->(_severity, _date, _program, message) { "#{message}\n" }
      log.level = :trace2
      # As `ascli` at level trace2: debug output of Net::HTTP
      Aspera::Rest::Parameters.instance.session_cb = ->(http) { http.set_debug_output(Aspera::LineLogger.new(:trace2)) }
      example.run
    ensure
      Aspera::Rest::Parameters.instance.session_cb = session_cb
      log.instance_variable_set(:@logger, logger)
    end

    it 'have no secret, at all levels' do
      store.get(label: 'plain')
      store.get(label: 'account')
      expect(@output.string).to(include('/secrets/plain'))
      [value, client_secret, @tokens.last, field_secret[0..19]].each { |secret| expect(@output.string).not_to(include(secret)) }
    end
  end

  describe Aspera::Cli::VaultManager do
    after { Aspera::Cli::Security.instance.reset }

    let(:manager) do
      values = {vault: {'default' => 'az', 'stores' => {'az' => params.except(:client_secret).merge(type: 'azure').transform_keys(&:to_s)}}, vault_password: client_secret} # HashiCorpIgnore
      options = Object.new
      options.define_singleton_method(:get_option) { |name, **| values[name] }
      described_class.new(options, Dir.tmpdir)
    end

    it 'uses vault_password as client_secret of the default store' do
      expect(manager.value('plain.password')).to(eq(value))
      expect(manager.value('account.username')).to(eq('my_user'))
      expect(manager.value('//az/account#password')).to(eq(field_secret))
      expect(manager.fields('account')).to(eq(%w[username password port]))
      expect(manager.metadata('//az/plain')).to(eq({store: 'az', version: version, updated_time: Time.at(1_700_000_000).utc}))
    end

    it 'does not use vault_password for another authentication' do
      params.replace({url: @base_url, auth: 'managed_identity', scope: scope})
      expect(manager.store.info[:auth]).to(eq('managed_identity'))
    end

    it 'declares the login server of the Azure cloud, which receives a secret of the configuration' do
      security = Aspera::Cli::Security.instance
      security.options = {'level' => 'high'}
      security.add_configured(client_secret, key: 'client_secret')
      request = {url: 'https://login.microsoftonline.com', body: {'client_secret' => client_secret}}
      expect { security.check_egress(**request) }.to(raise_error(Aspera::Cli::BadArgument))
      params[:url] = 'https://my-vault.vault.azure.net'
      manager.store
      expect(security.check_egress(**request)).to(be_nil)
    end
  end
end
