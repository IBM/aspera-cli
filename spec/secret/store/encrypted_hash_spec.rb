# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::EncryptedHash: concurrent accesses, failures, and values that would damage the vault file.
# See also `store_spec.rb` and `reference_encrypted_file_spec.rb`.

require_relative '../../../lib/aspera/secret/reference'
require_relative '../../../lib/aspera/secret/store/encrypted_hash'
require 'date'
require 'fileutils'
require 'securerandom'
require 'tmpdir'

RSpec.describe(Aspera::Secret::Store::EncryptedHash) do
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(16) }
  let(:other) { SecureRandom.alphanumeric(16) }
  let(:vault_password) { SecureRandom.alphanumeric(16) }
  let(:folder) { Dir.mktmpdir('encrypted_hash_spec') }
  let(:path) { File.join(folder, 'vault.bin') }
  let(:store) { new_store }

  before { new_store.set({label: 'first', password: secret}) }

  after { FileUtils.rm_rf(folder) }

  # Another process: nothing in memory
  def new_store(file: path, password: vault_password) = described_class.new(file: file, password: password)

  def labels(store) = store.ids.map { |item| item[:label] }

  def reference(label) = Aspera::Secret.parse_reference("secret://s/#{label}")

  it 'gives the secrets to a thread while another one changes the vault' do
    store.ids
    loading = Queue.new
    # Slow derivation of the key, when the file is read again before the change
    allow(store).to(receive(:cipher).and_wrap_original do |original, *args|
      loading.push(true)
      sleep(0.2)
      original.call(*args)
    end)
    writer = Thread.new { store.set({label: 'second', password: other}) }
    loading.pop
    expect(store.get(label: 'first', exception: false)).to(eq({label: 'first', password: secret}))
    expect(store.read_reference(reference('first'))).to(include(value: secret, updated_time: File.mtime(path)))
    writer.join
    expect(labels(store)).to(eq(%w[first second]))
  end

  it 'waits for the end of the change of another process before a change of password' do
    changer = nil
    File.open("#{path}.lock", File::CREAT | File::RDWR) do |lock|
      lock.flock(File::LOCK_EX)
      changer = Thread.new { store.change_password(other) }
      expect(changer.join(1)).to(be_nil)
    end
    changer.join
    expect(labels(new_store(password: other))).to(eq(%w[first]))
  end

  it 'reads the new password from a file' do
    file = File.join(folder, 'password')
    File.write(file, "#{other}\n")
    store.change_password("@file:#{file}")
    expect(labels(store)).to(eq(%w[first]))
    expect(labels(new_store(password: other))).to(eq(%w[first]))
  end

  it 'stores texts of another class as String: this class would be refused when the vault is read' do
    text_class = stub_const('SpecText', Class.new(String))
    store.set({label: text_class.new('second'), password: text_class.new(other)})
    store.write_reference(reference('third'), {'password' => text_class.new(other)})
    expect(new_store.all.map { |entry| entry.slice(:label, :password) }).to(eq([{label: 'first', password: secret}, {label: 'second', password: other}, {label: 'third', password: other}]))
  end

  it 'refuses a value that is not a text in a reference to write, without showing it' do
    [Object, 12, nil, [other]].each do |value|
      expect { store.write_reference(reference('second'), {'password' => value}) }.to(raise_error(Aspera::Secret::Error, 'password: expecting a text'))
    end
    expect(labels(new_store)).to(eq(%w[first]))
  end

  it 'does not modify the parameter of set' do
    options = {label: 'second', password: other}.freeze
    store.set(options)
    expect(labels(store)).to(eq(%w[first second]))
  end

  it 'keeps in memory what is in the file when a change is not saved' do
    store.ids
    allow(File).to(receive(:rename).and_raise(Errno::EACCES))
    expect { store.set({label: 'second', password: other}) }.to(raise_error(Aspera::Secret::Error, /denied/))
    expect(labels(store)).to(eq(%w[first]))
    expect { store.delete(label: 'first') }.to(raise_error(Aspera::Secret::Error, /denied/))
    expect(labels(store)).to(eq(%w[first]))
    expect { store.change_password(other) }.to(raise_error(Aspera::Secret::Error, /denied/))
    allow(File).to(receive(:rename).and_call_original)
    store.set({label: 'second', password: other})
    expect(labels(new_store)).to(eq(%w[first second]))
  end

  it 'keeps a symbolic link, and changes its target', if: !Gem.win_platform? do
    link = File.join(folder, 'link.bin')
    File.symlink('vault.bin', link)
    linked = new_store(file: link)
    linked.set({label: 'second', password: other})
    linked.delete(label: 'first')
    expect(File.symlink?(link)).to(be(true))
    expect(labels(store)).to(eq(%w[second]))
  end
end
