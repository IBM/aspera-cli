# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::Aws — responses of the SDK are stubbed, no AWS account needed.

begin
  require 'aws-sdk-secretsmanager'
rescue LoadError => e
  # optional gem aws-sdk-secretsmanager not installed (e.g. in CI)
  RSpec.describe('Aspera::Secret::Store::Aws') { it('requires gem aws-sdk-secretsmanager') { skip(e.message) } }
  return
end
require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/aws'
require_relative '../../../lib/aspera/secret/resolver'
require 'securerandom'
require 'tmpdir'
require 'json'

RSpec.describe(Aspera::Secret::Store::Aws) do
  let(:password) { SecureRandom.alphanumeric(12) }
  let(:version_id) { SecureRandom.uuid }
  let(:created) { Time.utc(2026, 1, 2) }
  let(:client) { Aws::SecretsManager::Client.new(stub_responses: true, region: 'eu-west-1') }
  let(:secrets) do
    {
      'prod/db'  => {secret_string: JSON.generate('username' => 'my_user', 'password' => password, 'port' => 5432, 'none' => nil)},
      'prod/api' => {secret_string: password},
      'bin'      => {secret_binary: 'x'}
    }
  end
  let(:store) { Aspera::Secret::Store::Factory.create({type: 'aws', region: 'eu-west-1'}) }

  around do |example|
    # Never read the AWS files and variables of the user
    Dir.mktmpdir do |dir|
      saved = ENV.to_h
      ENV.delete_if { |name, _| name.start_with?('AWS_') }
      File.write(File.join(dir, 'config'), "[profile my_profile]\nregion = eu-west-2\n")
      File.write(File.join(dir, 'credentials'), '')
      ENV['AWS_CONFIG_FILE'] = File.join(dir, 'config')
      ENV['AWS_SHARED_CREDENTIALS_FILE'] = File.join(dir, 'credentials')
      ENV['AWS_EC2_METADATA_DISABLED'] = 'true'
      Aws.shared_config.fresh(config_enabled: true)
      example.run
    ensure
      ENV.replace(saved)
      Aws.shared_config.fresh(config_enabled: true)
    end
  end

  before do
    client.stub_responses(:get_secret_value, lambda do |context|
      name = context.params[:secret_id].sub(/\A.*:secret:/, '')
      next 'ResourceNotFoundException' unless secrets.key?(name)
      next secrets[name] if secrets[name].is_a?(String)
      secrets[name].merge(name: name, arn: arn(name), version_id: version_id, created_date: created)
    end)
    # Two pages
    client.stub_responses(:list_secrets, lambda do |context|
      names = secrets.keys
      page = context.params[:next_token] ? names.drop(2) : names.take(2)
      {secret_list: page.map { |name| {name: name, arn: arn(name)} }, next_token: context.params[:next_token] ? nil : 'n'}
    end)
    allow(Aws::SecretsManager::Client).to(receive(:new).and_return(client))
  end

  def arn(name) = "arn:aws:secretsmanager:eu-west-1:000000000000:secret:#{name}"
  def ref(text) = Aspera::Secret.parse_reference("secret://s/#{text}")

  it 'is created by the factory, with checked parameters' do
    expect(store).to(be_a(described_class))
    expect { Aspera::Secret::Store::Factory.create({type: 'aws', token: 'x'}) }.to(raise_error(Aspera::Secret::Error, 'unsupported keys: token'))
    expect { Aspera::Secret::Store::Factory.create({type: 'aws', region: 1}) }.to(raise_error(/aws region: expecting a text/))
    expect { Aspera::Secret::Store::Factory.create({type: 'aws', profile: 'none'}) }.to(raise_error(/AWS: .*none.*not found/))
    expect(Aspera::Secret::Store::Factory.create({type: 'aws', profile: 'my_profile'}).info).to(include(profile: 'my_profile'))
  end

  it 'reads a field of a JSON object, password by default' do
    expect(store.read_reference(ref('prod/db'))).to(eq({value: password, version: version_id, updated_time: created}))
    expect(store.read_reference(ref('prod/db#port'))[:value]).to(eq('5432'))
    expect(store.read_reference(ref("#{arn('prod/db')}#username"))[:value]).to(eq('my_user'))
    expect { store.read_reference(ref('prod/db#missing')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: missing'))
    expect(store.read_fields(ref('prod/db'))[:fields]).to(eq(%w[username password port]))
  end

  it 'reads a plain text as the value' do
    expect(store.read_reference(ref('prod/api'))[:value]).to(eq(password))
    expect(store.read_reference(ref('prod/api#password'))[:value]).to(eq(password))
    expect { store.read_reference(ref('prod/api#username')) }.to(raise_error(Aspera::Secret::NotFound, /no field: username/))
    expect(store.read_fields(ref('prod/api'))[:fields]).to(eq(['password']))
  end

  it 'gives the version options to the service' do
    store.read_reference(ref("prod/db?version_stage=AWSPREVIOUS&version_id=#{version_id}"))
    expect(client.api_requests.last[:params]).to(eq({secret_id: 'prod/db', version_id: version_id, version_stage: 'AWSPREVIOUS'}))
    expect { store.check_reference(ref('prod/db?version=1')) }.to(raise_error(Aspera::Secret::Error, 'unsupported options: version'))
  end

  it 'refuses a binary value' do
    expect { store.read_reference(ref('bin')) }.to(raise_error(Aspera::Secret::Error, /binary value: not supported/))
    expect { store.get(label: 'bin') }.to(raise_error(Aspera::Secret::Error, /binary value: not supported/))
    expect(store.read_fields(ref('bin'))[:fields]).to(eq([]))
  end

  it 'manages secrets by label, from all pages' do
    expect(store.ids.map { |item| item[:label] }).to(eq(%w[prod/db prod/api bin]))
    expect(store.get(label: 'prod/db')).to(eq({username: 'my_user', password: password, port: '5432', label: 'prod/db', id: arn('prod/db')}))
    expect(store.get(label: 'prod/api')[:password]).to(eq(password))
    expect(store.get(label: 'none', exception: false)).to(be_nil)
    expect { store.get(label: 'none') }.to(raise_error(Aspera::Secret::NotFound, 'no secret: none'))
  end

  it 'lists all secrets, with a warning for those that cannot be read' do
    secrets['denied'] = 'AccessDeniedException'
    warnings = []
    allow(Aspera::Log.log).to(receive(:warn)) { |&block| warnings.push(block.call) }
    expect(store.all.map { |entry| entry[:label] }).to(eq(%w[prod/db prod/api]))
    expect(warnings).to(eq(['bin: the secret has a binary value: not supported', 'denied: AWS: access denied']))
    client.stub_responses(:get_secret_value, 'ExpiredTokenException')
    expect { store.all }.to(raise_error(Aws::SecretsManager::Errors::ExpiredTokenException))
  end

  it 'reads the field id of the value, not the ARN' do
    secrets['prod/db'] = {secret_string: JSON.generate(id: 'my_id')}
    expect(store.get_field(label: 'prod/db', field: 'id')).to(eq('my_id'))
    expect(store.get_field(label: 'prod/api', field: 'id')).to(be_nil)
  end

  it 'gives the requests to the check of the application, before they are sent' do
    checked = []
    allow(Aspera::Rest::Parameters.instance).to(receive(:egress_cb).and_return(lambda do |**request|
      checked.push(request)
      raise 'refused'
    end))
    expect { store.get(label: 'prod/db') }.to(raise_error('refused'))
    expect { store.ids }.to(raise_error('refused'))
    expect(checked).to(eq([
      {url: client.config.endpoint.to_s, body: {secret_id: 'prod/db'}},
      {url: client.config.endpoint.to_s, body: {max_results: 100}}
    ]))
    expect(client.api_requests).to(be_empty)
  end

  it 'lists names with / as folders' do
    expect(store.list_folder('')).to(eq([{name: 'bin', folder: false}, {name: 'prod', folder: true}]))
    expect(store.list_folder('prod/')).to(eq([{name: 'api', folder: false}, {name: 'db', folder: false}]))
    expect(client.api_requests.last[:params]).to(include(filters: [{key: 'name', values: ['prod/']}]))
    expect { store.list_folder('', {'version_id' => 'x'}) }.to(raise_error(Aspera::Secret::Error, 'unsupported options: version_id'))
  end

  it 'gives short reasons for errors of the SDK' do
    resolver = Aspera::Secret::Resolver.new({stores: {s: {type: 'aws'}}})
    {
      'AccessDeniedException'       => 'AWS: access denied',
      'ExpiredTokenException'       => 'AWS: credentials expired',
      'UnrecognizedClientException' => 'AWS: credentials refused',
      'DecryptionFailure'           => 'AWS: cannot decrypt the secret (KMS key)'
    }.each do |code, reason|
      client.stub_responses(:get_secret_value, code)
      expect { resolver.resolve('secret://s/a') }.to(raise_error(Aspera::Secret::Error, "secret reference secret://s/a: #{reason}"))
    end
    client.stub_responses(:get_secret_value, Aws::Errors::MissingCredentialsError.new)
    expect { resolver.resolve('secret://s/a') }.to(raise_error(/AWS: no credentials found/))
    client.stub_responses(:get_secret_value, 'ResourceNotFoundException')
    expect { resolver.resolve('secret://s/a') }.to(raise_error(Aspera::Secret::NotFound, 'secret reference secret://s/a: no secret: a'))
  end

  it 'gives a short reason without region' do
    allow(Aws::SecretsManager::Client).to(receive(:new).and_call_original)
    expect { described_class.new }.to(raise_error(/AWS: no region/))
  end

  it 'accepts an endpoint in clear only on this computer' do
    create = ->(url) { Aspera::Secret::Store::Factory.create({type: 'aws', region: 'eu-west-1', endpoint: url}) }
    %w[https://vpce.example.com http://localhost:5000 http://127.0.0.1:5000 http://[::1]:5000].each do |url|
      create.call(url)
      expect(Aws::SecretsManager::Client).to(have_received(:new).with(hash_including(endpoint: url)))
    end
    ['http://vpce.example.com', 'http://localhost.example.com', 'http://127.0.0.1.example.com', 'ftp://localhost', 'vpce.example.com', 'https://', 'not a url'].each do |url|
      expect { create.call(url) }.to(raise_error(Aspera::ParameterError, /aws endpoint/), url)
    end
  end
end
