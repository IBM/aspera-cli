# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store backends — no server, keychain or `op` needed.

require_relative '../../lib/aspera/environment'
require_relative '../../lib/aspera/secret/store/encrypted_hash'
require_relative '../../lib/aspera/secret/store/macos_security'
require_relative '../../lib/aspera/secret/store/secret_service'
require_relative '../../lib/aspera/secret/store/one_password_cli'
require_relative '../../lib/aspera/secret/store/hashicorp_vault'
require 'tmpdir'
require 'yaml'
require 'json'
require 'securerandom'

RSpec.describe(Aspera::Secret::Store) do
  let(:success) { instance_double(Process::Status, success?: true, exitstatus: 0) }
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(12) }
  let(:other) { SecureRandom.alphanumeric(12) }
  let(:vault_password) { SecureRandom.alphanumeric(12) }

  def failure(code) = instance_double(Process::Status, success?: false, exitstatus: code)

  # Simulates a failed command, raising like `secure_execute` unless `exception: false`
  def stub_failed_execute(stderr, code)
    allow(Aspera::Environment).to(receive(:secure_execute)) do |*_args, exception: true, **|
      raise "Process failed: #{code} (#{stderr})" if exception
      ['', stderr, failure(code)]
    end
  end

  describe Aspera::Secret::Store::EncryptedHash do
    it 'migrates a legacy vault (no kdf) to PBKDF2 on password change' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        # v4.26.0 format: key is the password zero-padded, no kdf field
        legacy_key = "#{vault_password}#{"\x00" * 32}"[0, 32]
        data = described_class::OsslCipher.new('aes-256-cbc', legacy_key).encrypt(YAML.dump({'my_label' => {password: secret}}))
        File.write(path, YAML.dump({'version' => '1.0.0', 'type' => 'encrypted_hash_vault', 'cipher' => 'aes-256-cbc', 'data' => data}))
        described_class.new(file: path, password: vault_password).change_password(other)
        expect(YAML.load_file(path)['kdf']).to(include('algo' => 'PBKDF2'))
        expect(described_class.new(file: path, password: other).get(label: 'my_label')[:password]).to(eq(secret))
      end
    end

    it 'keeps the mode of the vault file, replaced atomically, without temporary file', if: !Gem.win_platform? do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        vault = described_class.new(file: path, password: vault_password)
        vault.set({label: 'one', password: secret}) # HashiCorpIgnore
        expect(File.stat(path).mode & 0o777).to(eq(0o600))
        File.chmod(0o640, path)
        vault.set({label: 'two', password: other}) # HashiCorpIgnore
        vault.delete(label: 'one')
        vault.change_password(other)
        expect(File.stat(path).mode & 0o777).to(eq(0o640))
        expect(Dir.children(dir).sort).to(eq(['vault.bin', 'vault.bin.lock']))
        expect(described_class.new(file: path, password: other).get(label: 'two')[:password]).to(eq(other))
      end
    end

    it 'keeps the owner of the vault file and of its lock file, when changed by root', if: Process.uid.zero? && !Gem.win_platform? do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        vault = described_class.new(file: path, password: vault_password)
        vault.set({label: 'one', password: secret}) # HashiCorpIgnore
        # nobody: owner of the file, root changes it
        File.chown(65_534, 65_534, path)
        vault.set({label: 'two', password: other}) # HashiCorpIgnore
        [path, "#{path}.lock"].each do |file|
          expect(File.stat(file).uid).to(eq(65_534))
          expect(File.stat(file).gid).to(eq(65_534))
        end
      end
    end

    it 'does not create the vault file when the first change fails' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        vault = described_class.new(file: path, password: vault_password)
        expect { vault.delete(label: 'missing') }.to(raise_error(/Label not found/))
        expect(File.exist?(path)).to(be(false))
      end
    end

    it 'refuses a vault file with Ruby objects, when used' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        File.write(path, "--- !ruby/object:OpenStruct\ntable: {}\n")
        expect { described_class.new(file: path, password: vault_password).get(label: 'my_label') }.to(raise_error(Psych::DisallowedClass))
        File.write(path, "--- just a string\n")
        expect { described_class.new(file: path, password: vault_password).get(label: 'my_label') }.to(raise_error(/Invalid vault file/))
      end
    end

    it 'decrypts the file once for several changes, and again when modified by another process' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        vault = described_class.new(file: path, password: vault_password)
        # with_lock reloads inside the lock before each write (to detect concurrent changes)
        expect(vault).to(receive(:load_file).exactly(3).times.and_call_original)
        vault.set({label: 'one', password: secret}) # HashiCorpIgnore
        vault.set({label: 'two', password: other}) # HashiCorpIgnore
        expect(vault.get(label: 'two')[:password]).to(eq(other))
        mtime = File.mtime(path)
        described_class.new(file: path, password: vault_password).delete(label: 'one')
        File.utime(mtime + 1, mtime + 1, path)
        expect(vault.get(label: 'one', exception: false)).to(be_nil)
      end
    end

    it 'reads secrets after a password change' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'vault.bin')
        vault = described_class.new(file: path, password: vault_password)
        vault.set({label: 'my_label', password: secret}) # HashiCorpIgnore
        vault.change_password(other)
        expect(vault.get(label: 'my_label')[:password]).to(eq(secret))
        expect(described_class.new(file: path, password: other).get(label: 'my_label')[:password]).to(eq(secret))
        expect { described_class.new(file: path, password: vault_password).get(label: 'my_label') }.to(raise_error(Aspera::Secret::Error, /cannot decrypt/))
      end
    end

    it 'refuses a value that is not a text, without the value in the error' do
      Dir.mktmpdir do |dir|
        vault = described_class.new(file: File.join(dir, 'vault.bin'), password: vault_password)
        expect { vault.set({label: 'pin', password: 1234}) }.to(raise_error(Aspera::Secret::Error, 'password: expecting a text, but have Integer'))
      end
    end

    it 'refuses to overwrite a secret and to delete a missing one' do
      Dir.mktmpdir do |dir|
        vault = described_class.new(file: File.join(dir, 'vault.bin'), password: vault_password)
        vault.set({label: 'my_label', password: secret}) # HashiCorpIgnore
        expect { vault.set({label: 'my_label', password: other}) }.to(raise_error(/already exist/)) # HashiCorpIgnore
        expect { vault.delete(label: 'missing') }.to(raise_error(/not found/))
      end
    end
  end

  describe Aspera::Secret::Store::MacosSystem do
    let(:keychain) { Aspera::Secret::Store::MacosSecurity::Keychain.new('/tmp/test.keychain-db') }
    let(:system_vault) { described_class.allocate.tap { |v| v.instance_variable_set(:@keychain, keychain) } }

    it 'reads the password printed on stderr' do
      spaced = "#{SecureRandom.alphanumeric(6)} #{SecureRandom.alphanumeric(6)}"
      allow(Aspera::Environment).to(receive(:secure_execute).and_return([
        "keychain: \"/tmp/test.keychain-db\"\nattributes:\n    0x00000007 <blob>=\"my_label\"\n    \"acct\"<blob>=\"bob\"\n    \"icmt\"<blob>=\"my comment\"\n",
        "password: \"#{spaced}\"\n",
        success
      ]))
      expect(system_vault.get(label: 'my_label')).to(eq({label: 'my_label', username: 'bob', password: spaced, description: 'my comment'}))
    end

    it 'returns nil for a missing secret when exception is false' do
      stub_failed_execute("security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.\n", 44)
      expect(system_vault.get(label: 'missing', exception: false)).to(be_nil)
      expect { system_vault.get(label: 'missing') }.to(raise_error(Aspera::Secret::NotFound, /not found/))
    end

    it 'passes values unescaped (no shell)' do
      special = "#{SecureRandom.alphanumeric(4)} #{SecureRandom.alphanumeric(4)}$#{SecureRandom.alphanumeric(4)}"
      # No secret with this label
      stub_failed_execute('', 44)
      expect(Aspera::Environment).to(receive(:secure_execute)
        .with('security', 'add-generic-password', '-s', 'my_label', '-a', 'none', '-w', special, '/tmp/test.keychain-db', mode: :capture, exception: false, hide_args: [special], log_output: false)
        .and_return(['', '', success]))
      system_vault.set({label: 'my_label', password: special})
    end
  end

  describe Aspera::Secret::Store::SecretService do
    let(:store) do
      allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_LINUX))
      described_class.new(name: 'ops')
    end

    it 'reads the password and the attributes' do
      # `secret-tool search` writes label and secret on stdout, and attributes on stderr
      found = ["[/1]\nlabel = my_label\nsecret = hidden\n", "attribute.service = ops\nattribute.label = my_label\nattribute.username = bob\n", success]
      allow(Aspera::Environment).to(receive(:secure_execute)) do |_cmd, *args, **|
        args.first.eql?('lookup') ? [secret, '', success] : found
      end
      expect(store.get(label: 'my_label')).to(eq({label: 'my_label', username: 'bob', password: secret}))
      expect(store.ids).to(eq([{label: 'my_label'}]))
    end

    it 'returns nil for a missing secret when exception is false' do
      allow(Aspera::Environment).to(receive(:secure_execute).and_return(['', '', failure(1)]))
      expect(store.get(label: 'missing', exception: false)).to(be_nil)
      expect { store.get(label: 'missing') }.to(raise_error(Aspera::Secret::NotFound, /not found/))
    end

    it 'sends the password on stdin, not in arguments' do
      allow(store).to(receive(:get).and_return(nil))
      expect(Aspera::Environment).to(receive(:secure_execute)
        .with('secret-tool', 'store', '--label=my_label', 'service', 'ops', 'label', 'my_label', 'username', 'bob', mode: :capture, exception: false, log_output: false, stdin_data: secret)
        .and_return(['', '', success]))
      store.set({label: 'my_label', username: 'bob', password: secret})
    end

    it 'explains that secret-tool is missing' do
      allow(Aspera::Environment).to(receive(:secure_execute).and_raise(Errno::ENOENT))
      expect { store.ids }.to(raise_error(Aspera::Secret::Error, /secret-tool not found/))
    end
  end

  describe Aspera::Secret::Store::OnePasswordCli do
    it 'returns nil for a missing secret when exception is false' do
      stub_failed_execute('[ERROR] item not found', 1)
      vault = described_class.new
      expect(vault.get(label: 'missing', exception: false)).to(be_nil)
      expect { vault.get(label: 'missing') }.to(raise_error(Aspera::Secret::NotFound, /not found/))
    end

    it 'does not report a missing secret when op is not signed in' do
      stub_failed_execute('[ERROR] 2026/11/15 14:47:58 error initializing client: You are not currently signed in.', 1)
      vault = described_class.new
      expect { vault.get(label: 'my_label') }.to(raise_error(Aspera::Secret::Error, /\A1Password CLI failed for 'my_label': error initializing client: You are not currently signed in/) { |e| expect(e).not_to(be_a(Aspera::Secret::NotFound)) })
      expect { vault.get(label: 'my_label', exception: false) }.to(raise_error(/not currently signed in/))
    end

    it 'asks for an id when several items share the same label' do
      stub_failed_execute('[ERROR] More than one item matches "my_label". Try again and specify the item by its ID', 1)
      expect { described_class.new.get(label: 'my_label') }.to(raise_error(Aspera::Secret::NotFound, /Multiple secrets found.*use id/))
    end

    it 'reads url from the website or from a custom field found by label' do
      item = {
        'id' => 'abc', 'title' => 'my_label',
        'fields' => [
          {'id' => 'password', 'label' => 'password', 'value' => secret},
          {'id' => 'x7generated', 'label' => 'url', 'value' => 'https://custom.example.com'}
        ]
      }
      allow(Aspera::Environment).to(receive(:secure_execute).and_return([JSON.generate(item), '', success]))
      expect(described_class.new.get(label: 'my_label')).to(eq({label: 'my_label', password: secret, url: 'https://custom.example.com', id: 'abc'}))
      item['urls'] = [{'href' => 'https://other.example.com'}, {'href' => 'https://site.example.com', 'primary' => true}]
      allow(Aspera::Environment).to(receive(:secure_execute).and_return([JSON.generate(item), '', success]))
      expect(described_class.new.get(label: 'my_label')[:url]).to(eq('https://site.example.com'))
    end

    it 'creates a new item with the website' do
      stub_failed_execute('[ERROR] item not found', 1)
      expect(Aspera::Environment).to(receive(:secure_execute)
        .with(
          'op', 'item', 'create', '--category', 'Login', '--title=my_label', '--url=https://site.example.com',
          mode: :capture, exception: true, log_output: false,
          stdin_data: JSON.generate({fields: [{id: 'password', type: 'CONCEALED', purpose: 'PASSWORD', label: 'password', value: secret}]})
        )
        .and_return(['', '', success]))
      described_class.new.set({label: 'my_label', password: secret, url: 'https://site.example.com'})
    end

    it 'refuses to create a second item with the same label' do
      allow(Aspera::Environment).to(receive(:secure_execute).and_return([JSON.generate({'id' => 'abc', 'title' => 'my_label'}), '', success]))
      expect { described_class.new.set({label: 'my_label', password: secret}) }.to(raise_error(/already exist/))
    end
  end

  describe Aspera::Secret::Store::HashicorpVault do
    it 'skips secrets deleted but still listed in metadata (KV v2)' do
      logical = double('logical')
      allow(Vault::Client).to(receive(:new).and_return(instance_double(Vault::Client, logical: logical, token: nil)))
      allow(logical).to(receive(:list).with('secret/metadata/').and_return(%w[kept deleted]))
      allow(logical).to(receive(:read).with('secret/data/kept').and_return(Vault::Secret.new(data: {data: {password: secret}})))
      allow(logical).to(receive(:read).with('secret/data/deleted').and_return(nil))
      vault = described_class.new(url: 'http://127.0.0.1:8200', token: SecureRandom.hex(16))
      expect(vault.all).to(eq([{password: secret, label: 'kept'}]))
      expect(vault.get(label: 'deleted', exception: false)).to(be_nil)
      expect { vault.set({label: 'kept', password: other}) }.to(raise_error(/already exist/)) # HashiCorpIgnore
      expect(logical).to(receive(:write).with('secret/data/deleted', data: {password: other}))
      vault.set({label: 'deleted', password: other}) # HashiCorpIgnore
    end

    it 'uses its own client, not the global configuration' do
      address = Vault.address
      vault = described_class.new(url: 'http://127.0.0.1:8201', token: SecureRandom.hex(16), namespace: 'media')
      expect(vault.info).to(eq({url: 'http://127.0.0.1:8201', namespace: 'media', auth: 'token'}))
      expect(Vault.address).to(eq(address))
    end

    it 'requires one authentication' do
      expect { described_class.new(url: 'http://127.0.0.1:8200') }.to(raise_error(Aspera::ParameterError, /one of token/))
      expect { described_class.new(url: 'http://127.0.0.1:8200', token: SecureRandom.hex(16), approle: {'role_id' => 'r'}) }.to(raise_error(Aspera::ParameterError, /one of token/))
      expect { described_class.new(url: 'http://127.0.0.1:8200', approle: {'role_id' => 'r', 'other' => 'x'}) }.to(raise_error(Aspera::ParameterError, /unsupported keys: other/))
    end
  end
end
