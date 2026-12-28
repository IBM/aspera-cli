# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::OnePasswordApi — REST client is faked, no 1Password Connect server needed.

require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/one_password_api'
require_relative 'cyberark_helper'
require 'securerandom'
require 'tmpdir'

RSpec.describe(Aspera::Secret::Store::OnePasswordApi) do
  let(:password) { SecureRandom.alphanumeric(12) }
  let(:items_path) { 'v1/vaults/V1/items' }
  let(:item) do
    {
      'id'     => 'I1',
      'title'  => 'my_label',
      'urls'   => [{'href' => 'https://example.com', 'primary' => true}],
      'fields' => [
        {'id' => 'username', 'value' => 'my_user'},
        {'id' => 'password', 'value' => password},
        {'id' => 'notesPlain', 'value' => 'my notes'}
      ]
    }
  end
  let(:expected) { {label: 'my_label', id: 'I1', username: 'my_user', password: password, url: 'https://example.com', description: 'my notes'} }
  let(:api) { instance_double(Aspera::Rest::Client, base_url: 'http://localhost:8080') }
  let(:token) { SecureRandom.hex(16) }
  let(:auth) { {headers: {'Authorization' => "Bearer #{token}"}} }
  let(:store) { described_class.new(url: 'http://localhost:8080', token: token, vault_id: 'V1') }

  before do
    allow(Aspera::Secret::Store::QuietClient).to(receive(:new).and_return(api))
    allow(api).to(receive(:read).with(items_path, **auth).and_return([{'id' => 'I1', 'title' => 'my_label'}]))
    allow(api).to(receive(:read).with("#{items_path}/I1", **auth).and_return(item))
    allow(api).to(receive(:read).with(items_path, {filter: 'title eq "my_label"'}, **auth).and_return([{'id' => 'I1'}]))
    allow(api).to(receive(:read).with(items_path, {filter: 'title eq "I1"'}, **auth).and_return([]))
    allow(api).to(receive(:read).with(items_path, {filter: 'title eq "none"'}, **auth).and_return([]))
    allow(api).to(receive(:read).with(items_path, {filter: 'title eq "dup"'}, **auth).and_return([{'id' => 'I1'}, {'id' => 'I2'}]))
  end

  it 'gives info' do
    expect(store.info).to(eq({url: 'http://localhost:8080', vault_id: 'V1'}))
  end

  it 'lists ids and all secrets' do
    expect(store.ids).to(eq([{id: 'I1', label: 'my_label'}]))
    expect(store.all).to(eq([expected]))
  end

  it 'gets a secret by title, by item id, or by id parameter' do
    expect(store.get(label: 'my_label')).to(eq(expected))
    expect(store.get(label: 'I1')).to(eq(expected))
    expect(store.get(label: nil, id: 'I1')).to(eq(expected))
  end

  it 'reports missing and ambiguous labels' do
    expect(store.get(label: 'none', exception: false)).to(be_nil)
    expect { store.get(label: 'none') }.to(raise_error(/Secret 'none' not found/))
    expect { store.get(label: 'dup') }.to(raise_error(/Multiple secrets found with label 'dup'/))
  end

  it 'creates an item with all fields' do
    allow(api).to(receive(:create))
    expect(store.set({label: 'none', username: 'u', password: password, description: 'd', url: 'https://example.com'})).to(be_nil)
    expect(api).to(have_received(:create).with(items_path, {
      'title'    => 'none',
      'category' => 'LOGIN',
      'vault'    => {'id' => 'V1'},
      'fields'   => [
        {'id' => 'username', 'type' => 'STRING', 'value' => 'u'},
        {'id' => 'password', 'type' => 'CONCEALED', 'value' => password},
        {'id' => 'notesPlain', 'type' => 'STRING', 'value' => 'd'}
      ],
      'urls'     => [{'href' => 'https://example.com', 'primary' => true}]
    }, **auth))
  end

  it 'creates a minimal item, and refuses an existing label' do
    allow(api).to(receive(:create))
    store.set({label: 'none'})
    expect(api).to(have_received(:create).with(items_path, hash_including('fields' => []), **auth))
    expect { store.set({label: 'my_label'}) }.to(raise_error(/already exist/))
  end

  it 'deletes by label or id' do
    allow(api).to(receive(:delete))
    expect(store.delete(label: 'my_label')).to(be_nil)
    store.delete(label: nil, id: 'I2')
    expect(api).to(have_received(:delete).with("#{items_path}/I1", **auth))
    expect(api).to(have_received(:delete).with("#{items_path}/I2", **auth))
    expect { store.delete(label: 'none') }.to(raise_error(/not found/))
  end

  it 'compares the titles itself when a character would change the meaning of the filter' do
    title = 'a" or title co "b'
    allow(api).to(receive(:read).with(items_path, **auth).and_return([{'id' => 'I1', 'title' => title}, {'id' => 'I2', 'title' => 'a'}]))
    expect(store.get(label: title)[:id]).to(eq('I1'))
    expect(store.get(label: 'a\\', exception: false)).to(be_nil)
  end

  describe 'with a server' do
    include CyberarkHelper

    let(:passwords) { (1..10).to_h { |i| ["I#{i}", SecureRandom.alphanumeric(16)] } }
    let(:answer) do
      lambda do |request|
        id = request[:uri][%r{/items/(\w+)\z}, 1]
        data = id.nil? ? passwords.keys.map { |key| {id: key, title: "title #{key}"} } : {id: id, title: "title #{id}", fields: [{id: 'password', value: passwords[id]}]}
        next [404, 'application/json', '{"status":404,"message":"item not found"}'] unless id.nil? || passwords.key?(id)
        [200, 'application/json', JSON.generate(data)]
      end
    end

    def with_store(**params)
      # Use the real client
      allow(Aspera::Secret::Store::QuietClient).to(receive(:new).and_call_original)
      with_server(answer) { |port, requests| yield(described_class.new(url: "http://127.0.0.1:#{port}", token: token, vault_id: 'V1', **params), requests) }
    end

    it 'gives to each thread the secret that it asks' do
      with_store do |store, _|
        found = passwords.keys.map { |id| Thread.new { Array.new(5) { store.get(label: nil, id: id)[:password] }.uniq } }.map(&:value)
        expect(found).to(eq(passwords.values.zip))
      end
    end

    it 'reads the token in a file, again when it changes' do
      Dir.mktmpdir do |folder|
        path = File.join(folder, 'token')
        with_store(token: "@file:#{path}") do |store, requests|
          tokens = Array.new(2) { SecureRandom.hex(16) }
          tokens.each do |text|
            File.write(path, "#{text}\n")
            store.ids
          end
          expect(requests.map { |request| request[:header]['authorization'] }).to(eq(tokens.map { |text| "Bearer #{text}" }))
        end
      end
    end

    it 'has no secret for an unknown id' do
      with_store do |store, _|
        expect(store.get(label: 'a', id: 'none', exception: false)).to(be_nil)
        expect { store.get(label: 'a', id: 'none') }.to(raise_error(Aspera::Secret::NotFound, "Secret 'a' not found"))
      end
    end
  end
end
