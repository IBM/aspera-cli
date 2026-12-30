# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../build/lib/test_vault'
require 'securerandom'
require 'tmpdir'

# Copy of the secrets of the test configuration, see tests/README.md
RSpec.describe(TestVault) do
  let(:config) do
    {
      'cli_default' => {'vault' => {'default' => 'op'}},
      'console'     => {'username' => '@vault:My Console.v4.username', 'password' => '@vault:My Console.v4.password'},
      'ats'         => {'key' => '@json:@vault:my_key.password', 'list' => ['user@vault:not_a_reference.password', '@preset:console']}
    }
  end
  let(:value) { SecureRandom.hex }

  let(:folder) { Dir.mktmpdir }

  before do
    @saved = ENV.fetch('TEST_VAULT_PASSWORD', nil)
    ENV['TEST_VAULT_PASSWORD'] = SecureRandom.hex
    stub_const('TestVault::FILE', Pathname.new(folder) / 'copy.bin')
  end

  after do
    ENV['TEST_VAULT_PASSWORD'] = @saved
    FileUtils.remove_entry(folder)
  end

  def copy
    described_class.create(config) { |label| {'label' => 'title', 'username' => label, 'password' => value, 'id' => 'abc', 'url' => nil} }
  end

  it 'finds the labels, which may contain dots' do
    expect(described_class.labels(config)).to(eq(['My Console.v4', 'my_key']))
  end

  it 'refuses a reference to another store' do
    expect { described_class.labels({'a' => {'b' => '@vault://other/label'}}) }.to(raise_error(/default store.*other/))
  end

  it 'copies each secret once, encrypted, and gives the options to read it' do
    expect(copy).to(eq(['My Console.v4', 'my_key']))
    expect(described_class::FILE.binread).not_to(include(value))
    options = described_class.environment('ascli', %w[console health], %i[console])
    store = JSON.parse(options['ASCLI_VAULT'].delete_prefix('@json:'))['stores'].values.first
    read = Aspera::Secret::Store::EncryptedHash.new(file: store['file'], password: options['ASCLI_VAULT_PASSWORD'])
    expect(read.get(label: 'My Console.v4')).to(eq({label: 'My Console.v4', username: 'My Console.v4', password: value}))
  end

  it 'leaves the vault of the tests that set their own' do
    copy
    none = {'ASCLI_VAULT' => nil, 'ASCLI_VAULT_PASSWORD' => nil}
    expect(described_class.environment('ascli', ['--vault.type=system'], [])).to(eq(none))
    expect(described_class.environment('ascli', [], %i[tmp_conf])).to(eq(none))
    # Test `unit`: the specs
    expect(described_class.environment(nil, [], [])).to(eq(none))
  end

  it 'changes nothing without copy, or without its password' do
    expect(described_class.environment('ascli', [], [])).to(eq({}))
    copy
    ENV.delete('TEST_VAULT_PASSWORD')
    expect(described_class.environment('ascli', [], [])).to(eq({}))
    expect { copy }.to(raise_error(/TEST_VAULT_PASSWORD/))
  end

  it 'leaves no file when a secret cannot be read' do
    copy
    expect { described_class.create(config) { |_| raise 'locked' } }.to(raise_error('locked'))
    expect(described_class::FILE).not_to(exist)
    expect(described_class.delete).to(be(false))
  end
end
