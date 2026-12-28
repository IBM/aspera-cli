# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::CredentialManager.
# On any OS: with a simulated Windows Credential Manager. On Windows, also with the real one.

require_relative '../../../lib/aspera/environment'
require_relative '../../../lib/aspera/secret/resolver'
require_relative '../../../lib/aspera/secret/store/credential_manager'
require 'securerandom'

RSpec.describe(Aspera::Secret::Store::CredentialManager) do
  # Values of secrets are generated, none in source
  let(:secret) { "é€😀#{SecureRandom.alphanumeric(12)}" }
  let(:name) { "spec-#{SecureRandom.hex(4)}" }
  let(:store) { described_class.new(name: name) }

  shared_examples 'a store of secrets' do
    it 'creates, reads, lists and deletes secrets, with all fields in UTF-8' do
      entry = {label: 'Clé:é*', username: 'zoé', password: secret, url: 'https://example.com/é', description: 'Clé de zoé'}
      store.set(entry)
      store.set({label: 'other', password: secret})
      expect(store.get(label: 'Clé:é*')).to(eq(entry))
      expect(store.get(label: 'Clé:é*').values.map(&:encoding).uniq).to(eq([Encoding::UTF_8]))
      expect(store.ids).to(contain_exactly({label: 'Clé:é*'}, {label: 'other'}))
      expect(store.all).to(contain_exactly(entry, {label: 'other', password: secret}))
      store.delete(label: 'Clé:é*')
      expect(store.ids).to(eq([{label: 'other'}]))
    end

    it 'has no secret at first, and does not list the secrets of another name' do
      expect(store.all).to(eq([]))
      described_class.new(name: "#{name}2").then do |other|
        other.set({label: 'app', password: secret})
        expect(store.ids).to(eq([]))
        other.delete(label: 'app')
      end
    end

    it 'does not replace a secret, also with another case' do
      store.set({label: 'App', password: secret})
      expect { store.set({label: 'app', password: SecureRandom.alphanumeric(12)}) }.to(raise_error(Aspera::Secret::Error, 'secret app already exist, delete first'))
      expect(store.get(label: 'app')).to(eq({label: 'App', password: secret}))
    end

    it 'reports a secret not found' do
      expect(store.get(label: 'none', exception: false)).to(be_nil)
      expect { store.get(label: 'none') }.to(raise_error(Aspera::Secret::NotFound, "Secret 'none' not found"))
      expect { store.delete(label: 'none') }.to(raise_error(Aspera::Secret::NotFound, "Secret 'none' not found"))
    end

    it 'accepts the longest values, and an empty password' do
      # Generated: accents take one character of Windows, and several bytes
      password = "#{SecureRandom.alphanumeric(1279)}é"
      entry = {label: 'long', username: 'u' * 512, password: password, url: 'u' * 256, description: 'é' * 255}
      store.set(entry)
      expect(store.get(label: 'long')).to(eq(entry))
      store.set({label: 'empty', password: ''})
      expect(store.get(label: 'empty')).to(eq({label: 'empty', password: ''}))
    end

    it 'reads the secrets by reference' do
      store.set({label: 'my app', username: 'zoé', password: secret})
      resolver = Aspera::Secret::Resolver.new({stores: {win: {type: 'credential_manager', name: name}}})
      expect(resolver.resolve('secret://win/my%20app')).to(eq(secret))
      expect(resolver.resolve('secret://win/my%20app#username')).to(eq('zoé'))
      expect(resolver.fields('secret://win/my%20app')[:fields]).to(contain_exactly('username', 'password'))
      expect(resolver.list('win')).to(eq([{name: 'my app', folder: false}]))
      expect { resolver.resolve('secret://win/none') }.to(raise_error(Aspera::Secret::NotFound, 'secret reference secret://win/none: no label: none'))
    end
  end

  context 'with a simulated Credential Manager' do
    # Credentials by name in lower case: names are not case-sensitive in Windows
    let(:credentials) { {} }
    let(:api) do
      content = credentials
      instance_double(Aspera::Secret::Store::CredentialApi).tap do |double|
        allow(double).to(receive(:read)) { |target| content[target.downcase] }
        allow(double).to(receive(:write)) { |credential| content[credential[:target].downcase] = credential }
        allow(double).to(receive(:delete)) { |target| !content.delete(target.downcase).nil? }
        allow(double).to(receive(:list)) { |prefix| content.values.select { |credential| credential[:target].downcase.start_with?(prefix.downcase) } }
      end
    end

    before do
      allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_WINDOWS))
      allow(Aspera::Secret::Store::CredentialApi).to(receive(:new).and_return(api))
    end

    it_behaves_like 'a store of secrets'

    it 'gives the name of the group' do
      expect(store.info).to(eq({name: name}))
      expect(described_class.new.info).to(eq({name: 'ascli'}))
    end

    it 'stores the password in UTF-16, like other tools' do
      store.set({label: 'app', password: secret})
      expect(credentials["#{name}:app"][:blob]).to(eq(secret.encode('UTF-16LE').b))
    end

    it 'reports a password written by another tool in another encoding' do
      credentials["#{name}:app"] = {target: "#{name}:app", username: nil, comment: nil, blob: 'abc'.b, attributes: {}}
      expect(store.ids).to(eq([{label: 'app'}]))
      expect { store.get(label: 'app') }.to(raise_error(Aspera::Secret::Error, 'secret app: the password is not text in UTF-16'))
    end

    it 'refuses values too long, without showing them' do
      {
        username:    ['u' * 513, '513 characters, maximum 512'],
        # Generated: outside of the basic plane, a character counts for 2
        password:    ["#{SecureRandom.alphanumeric(1279)}😀", '1281 characters, maximum 1280'],
        url:         ['é' * 129, '258 bytes, maximum 256'],
        description: ['d' * 256, '256 characters, maximum 255']
      }.each do |key, (value, reason)|
        expect { store.set({label: 'app', password: secret}.merge(key => value)) }
          .to(raise_error(Aspera::Secret::Error, "#{key}: too long for Windows Credential Manager: #{reason}"))
      end
      expect(credentials).to(be_empty)
    end

    it 'refuses values that Windows cannot store' do
      expect { store.set({label: 'app'}) }.to(raise_error(Aspera::Secret::Error, /password is required/))
      expect { store.set({label: '', password: secret}) }.to(raise_error(Aspera::Secret::Error, /label is required/))
      expect { store.set({label: "a\0b", password: secret}) }.to(raise_error(Aspera::Secret::Error, 'label: null character not supported'))
      expect { store.set({label: 'app', password: "#{secret}\xFF"}) }.to(raise_error(Aspera::Secret::Error, 'password: invalid characters for encoding UTF-8'))
    end

    it 'does not read nor delete the secret whose label is before a null character' do
      store.set({label: 'app', password: secret})
      [-> { store.get(label: "app\0b", exception: false) }, -> { store.delete(label: "app\0b") }].each do |call|
        expect(&call).to(raise_error(Aspera::Secret::Error, 'label: null character not supported'))
      end
      expect(store.ids).to(eq([{label: 'app'}]))
    end

    it 'refuses a name that does not separate the secrets of stores' do
      ['', 'a:b', 'a*'].each do |invalid|
        expect { described_class.new(name: invalid) }.to(raise_error(Aspera::Secret::Error, 'name: shall not be empty, nor contain : or *'))
      end
    end
  end

  context 'with the real Credential Manager', if: Gem.win_platform? do
    # Not available in some logon sessions (e.g. SSH with a key)
    before do
      store.ids
    rescue Aspera::Secret::Error => e
      skip(e.message)
    end

    after do
      store.ids.each { |item| store.delete(label: item[:label]) }
    rescue Aspera::Secret::Error
      nil
    end

    it_behaves_like 'a store of secrets'

    it 'is seen by Windows' do
      store.set({label: 'app', username: 'me', password: secret})
      expect(IO.popen(['cmdkey', "/list:#{name}:app"], &:read)).to(include("#{name}:app").and(include('me')))
    end
  end

  it 'is only on Windows' do
    allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_LINUX))
    expect { described_class.new }.to(raise_error(Aspera::Secret::Error, 'type credential_manager: only on Windows'))
  end
end
