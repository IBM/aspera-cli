# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/vault_actions'
require_relative '../lib/aspera/cli/vault_manager'
require_relative '../lib/aspera/secret/store/encrypted_hash'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(VaultActions) do
      # Values of secrets are generated, none in source
      let(:secret) { SecureRandom.alphanumeric(16) }
      let(:folder) { Dir.mktmpdir }
      let(:store) { Aspera::Secret::Store::EncryptedHash.new(file: File.join(folder, 'v.bin'), password: SecureRandom.alphanumeric(16)) }
      let(:vault) { instance_double(VaultManager, store: store) }
      let(:host) do
        vault_manager = vault
        Class.new do
          include VaultActions

          define_method(:context) { Struct.new(:vault).new(vault_manager) }
          # As the commands with options bulk=yes and bfail=no
          def bulk_result(items, command:, id_result:, &) = Result.bulk(items, is_bulk: true, command: command, id_result: id_result, bfail: false, &)
        end.new
      end

      before { store.set({label: 'a', password: secret}) } # HashiCorpIgnore

      after { FileUtils.rm_rf(folder) }

      it 'refuses an identifier for a store that has none: it would be ignored' do
        [-> { host.action_vault_delete(label: 'a', id: 'x') }, -> { host.action_vault_show(label: 'a', id: 'x') }].each do |action|
          expect(&action).to(raise_error(BadArgument, /no secret identifier/))
        end
        expect(store.ids).to(eq([{label: 'a'}]))
        host.action_vault_delete(label: 'a')
        expect(store.ids).to(eq([]))
      end

      it 'gives the label of a secret that is not imported, not its value' do
        result = host.action_vault_import(secrets: [{'label' => 'a', 'password' => secret}, {'label' => 'b', 'password' => secret}]) # HashiCorpIgnore
        expect(result.data).to(eq([{'label' => 'a', 'status' => 'secret a already exist, delete first'}, {'label' => 'b', 'status' => 'imported'}]))
      end

      it 'refuses an empty label' do
        expect { host.action_vault_import(secrets: [{'label' => ''}]).data }.not_to(change { store.ids })
        expect { store.set({label: '', password: secret}) }.to(raise_error(Aspera::Secret::Error, 'label is required')) # HashiCorpIgnore
      end

      it 'gives the overview without the fields of a secret that cannot be read, but for a problem of authentication' do
        store.set({label: 'b', password: secret}) # HashiCorpIgnore
        allow(vault).to(receive(:fields).with('a').and_raise(Aspera::Secret::Error, 'refused'))
        allow(vault).to(receive(:fields).with('b').and_return(['password']))
        expect(Log.log).to(receive(:warn)) { |&block| expect(block.call).to(eq('a: refused')) }
        expect(host.send(:overview_entry, 'a')).to(eq({'label' => 'a', 'fields' => []}))
        expect(host.send(:overview_entry, 'b')).to(eq({'label' => 'b', 'fields' => ['password']}))
        allow(vault).to(receive(:fields).and_raise(Aspera::Secret::AuthenticationError))
        expect { host.send(:overview_entry, 'a') }.to(raise_error(Aspera::Secret::AuthenticationError))
      end
    end
  end
end
