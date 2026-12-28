# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::CredentialApi: structures in memory and errors, on any OS.
# The functions of Windows are replaced by Ruby code, which reads and writes the same memory.

require_relative '../../../lib/aspera/secret/store/credential_api'
require 'securerandom'

RSpec.describe(Aspera::Secret::Store::CredentialApi) do
  it 'reports that fiddle is missing' do
    allow(described_class).to(receive(:require).with('fiddle').and_raise(LoadError))
    expect { described_class.new }.to(raise_error(Aspera::Secret::Error, /\Atype credential_manager requires gem fiddle: gem install fiddle/))
  end

  context 'with functions in Ruby' do
    let(:blob) { SecureRandom.random_bytes(20) }
    let(:credential) { {target: 'app:é', username: 'zoé', comment: '😀', blob: blob, attributes: {'one' => 'é'.b, 'two' => "\0\x01".b}} }
    # Copy of the structure given to `CredWriteW`, and the buffers it refers to
    let(:written) { {} }
    # Addresses given to `CredFree`
    let(:freed) { [] }
    let(:last_error) { [0] }
    let(:functions) do
      content = written
      released = freed
      {
        write:     lambda do |structure, flags|
          expect(flags).to(eq(0))
          content[:structure] = structure
          1
        end,
        read:      lambda do |_target, type, _flags, result|
          expect(type).to(eq(1))
          next 0 unless content.key?(:structure)
          content[:address] = Fiddle::Pointer[content[:structure]]
          result[0, 8] = [content[:address].to_i].pack('J')
          1
        end,
        enumerate: lambda do |_filter, _flags, count, result|
          next 0 unless content.key?(:structure)
          content[:address] = Fiddle::Pointer[content[:structure]]
          # The second one is not a generic credential
          content[:domain] = Fiddle::Pointer[content[:structure].dup.tap { |copy| copy[4, 4] = [2].pack('L') }]
          content[:array] = Fiddle::Pointer[[content[:address].to_i, content[:domain].to_i].pack('J2')]
          count[0, 4] = [2].pack('L')
          result[0, 8] = [content[:array].to_i].pack('J')
          1
        end,
        delete:    ->(_target, _type, _flags) { content.delete(:structure).nil? ? 0 : 1 },
        free:      ->(address) { released.push(address) }
      }
    end
    let(:api) { described_class.new }

    before do
      described_class.load_fiddle
      allow(described_class).to(receive(:native_functions).and_return(functions))
      allow(described_class).to(receive(:last_error)) { last_error.first }
      # Buffers of a written credential: kept until the end of the example, as Windows does
      buffers = written
      allow(Fiddle::Pointer).to(receive(:[]).and_wrap_original do |original, data|
        original.call(data).tap { |pointer| (buffers[:pointers] ||= []).push(pointer) }
      end)
    rescue Aspera::Secret::Error => e
      # Bundler with Ruby 4.0 or later: declared in the Gemfile only for Windows
      skip(e.message)
    end

    it 'has the layout of the structure of Windows' do
      api.write(credential)
      expect(written[:structure].bytesize).to(eq(80))
      expect(written[:structure][32, 4].unpack1('L')).to(eq(blob.bytesize))
      expect(Fiddle::Pointer.new(written[:structure][40, 8].unpack1('J'))[0, blob.bytesize]).to(eq(blob))
      # Persistence, and number of attributes
      expect(written[:structure][48, 8].unpack('L2')).to(eq([2, 2]))
    end

    it 'reads what it writes, and releases the memory' do
      api.write(credential)
      expect(api.read('app:é')).to(eq(credential))
      expect(freed.shift).to(eq(written[:address].to_i))
      expect(api.list('app:')).to(eq([credential]))
      expect(freed).to(eq([written[:array].to_i]))
      expect(api.delete('app:é')).to(be(true))
    end

    it 'keeps absent values' do
      credential.merge!(username: nil, comment: nil, blob: ''.b, attributes: {})
      api.write(credential)
      expect(api.read('app:é')).to(eq(credential))
    end

    it 'releases the memory when the credential cannot be read' do
      api.write(credential)
      allow(api).to(receive(:credential).and_raise(Aspera::Secret::Error, 'failure'))
      expect { api.read('app:é') }.to(raise_error(Aspera::Secret::Error, 'failure'))
      expect(freed.length).to(eq(1))
    end

    it 'has no credential when Windows finds none' do
      last_error[0] = 1168
      expect(api.read('none')).to(be_nil)
      expect(api.list('none')).to(eq([]))
      expect(api.delete('none')).to(be(false))
      expect(freed).to(be_empty)
    end

    it 'reports the errors of Windows' do
      last_error[0] = 1312
      expect { api.read('app') }.to(raise_error(Aspera::Secret::Error, /\AWindows Credential Manager is not available in this logon session/))
      last_error[0] = 5
      expect { api.list('app') }.to(raise_error(Aspera::Secret::Error, 'CredEnumerateW: Windows error 5 (see: net helpmsg 5)'))
    end
  end
end
