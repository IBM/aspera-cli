# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::MacosSystem, on any OS: with a simulated `security`, never the real one.

require_relative '../../../lib/aspera/environment'
require_relative '../../../lib/aspera/log'
require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/macos_security'
require 'open3'
require 'securerandom'

RSpec.describe(Aspera::Secret::Store::MacosSystem) do
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(16) }
  let(:keychain) { '/tmp/spec.keychain-db' }
  # Items of the simulated keychains: options of `add-generic-password`, and `keychain`
  let(:items) { [] }
  let(:success) { instance_double(Process::Status, success?: true, exitstatus: 0) }
  let(:not_found) { ['', "security: SecKeychainSearchCopyNext: The specified item could not be found in the keychain.\n", instance_double(Process::Status, success?: false, exitstatus: 44)] }
  let(:store) { Aspera::Secret::Store::Factory.create({type: 'system', name: 'spec'}) }

  before do
    allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_MACOS))
    allow(Open3).to(receive(:capture3)) { |program, command, *arguments| program.eql?('security') ? security(command, arguments) : raise("unexpected: #{program}") }
  end

  # The options are read like `security` does: all have a value, except `-g`
  def security(command, arguments)
    options = {}
    while arguments.first&.start_with?('-')
      option = arguments.shift
      options[option] = option.eql?('-g') ? true : arguments.shift
    end
    case command
    when 'list-keychains' then ["    \"#{keychain}\"\n", '', success]
    when 'add-generic-password'
      items.push(options.merge('keychain' => arguments.first))
      ['', '', success]
    when 'find-generic-password'
      item = items.find { |i| i['-s'].eql?(options['-l']) }
      item.nil? ? not_found : [description(item), "password: \"#{item['-w']}\"\n", success]
    else raise "unexpected: #{command}"
    end
  end

  # @return [String] Attributes of an item as displayed by `security`
  def description(item)
    comment = item['-j'].nil? ? '<NULL>' : "\"#{item['-j']}\""
    "keychain: \"#{item['keychain']}\"\nattributes:\n    0x00000007 <blob>=\"#{item['-s']}\"\n    \"acct\"<blob>=\"#{item['-a']}\"\n    \"icmt\"<blob>=#{comment}\n"
  end

  # @return [String] Logs of the block, at the most detailed level, without the secrets known when they are written
  def logs
    lines = []
    log = Aspera::Log.instance
    level = log.level
    log.level = :trace2
    allow(Aspera::Log.log).to(receive(:add).and_wrap_original { |_, *args, &block| lines << Aspera::Secret::Hider.instance.hide_secrets_in_log([*args, block&.call].join(' ')) })
    yield
    lines.join("\n")
  ensure
    log.level = level
  end

  it 'creates a secret in the keychain, and ignores empty texts, e.g. of a list of type file' do
    store.set({label: 'full', username: 'bob', password: secret, description: 'my text'})
    expect(store.get(label: 'full')).to(eq({label: 'full', username: 'bob', password: secret, description: 'my text'}))
    store.set({label: 'empty', username: '', password: secret, url: '', description: ''})
    expect(store.get(label: 'empty')).to(eq({label: 'empty', password: secret}))
    expect(items.map { |item| item['keychain'] }).to(eq([keychain, keychain]))
  end

  it 'gives an empty value to security as is, not the next option' do
    Aspera::Secret::Store::MacosSecurity::Keychain.new(keychain).password(:add, :generic, {service: 'app', account: 'bob', password: secret, comment: ''})
    expect(items).to(eq([{'-s' => 'app', '-a' => 'bob', '-w' => secret, '-j' => '', 'keychain' => keychain}]))
  end

  it 'refuses a secret without password, or with a url' do
    [{label: 'app'}, {label: 'app', password: ''}].each do |options|
      expect { store.set(options) }.to(raise_error(Aspera::Secret::Error, 'password is required'))
    end
    expect { store.set({label: 'app', password: secret, url: 'https://example.com'}) }.to(raise_error(Aspera::Secret::Error, /\Aurl is not supported by the macOS keychain/))
    expect(items).to(be_empty)
  end

  it 'refuses an existing label, also with another username' do
    store.set({label: 'app', username: 'bob', password: secret})
    expect { store.set({label: 'app', username: 'zoe', password: SecureRandom.alphanumeric(16)}) }.to(raise_error(Aspera::Secret::Error, 'secret app already exist, delete first'))
    expect(items.size).to(eq(1))
  end

  it 'reads values that look like the text displayed by security' do
    quoted = "abcd\"x=\"#{secret}"
    values = {username: 'a="b"', password: quoted, description: '0x00000007 <blob>="x" and "acct"<blob>="y"'}
    store.set({label: 'app'}.merge(values))
    expect(store.get(label: 'app')).to(eq({label: 'app'}.merge(values)))
  end

  it 'does not log the password, also with special characters, or short' do
    special = SecureRandom.alphanumeric(16)
    short = SecureRandom.alphanumeric(7)
    values = [secret, "#{special} it's $#{special}", short]
    text = logs do
      values.each_with_index do |value, index|
        store.set({label: "app#{index}", password: value})
        expect(store.get(label: "app#{index}")[:password]).to(eq(value))
      end
    end
    expect(text).to(include('add-generic-password -s app0', 'add-generic-password -s app1'))
    expect(text).not_to(include(secret))
    expect(text).not_to(include(special))
    expect(text).not_to(include(short))
  end
end
