# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/session_store'
require_relative '../lib/aspera/persistency_folder'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(SessionStore) do
      let(:folder) { Dir.mktmpdir }
      let(:persistency) { PersistencyFolder.new(folder) }
      let(:store) { described_class.new(persistency: persistency, plugin: 'sample') }

      after { FileUtils.rm_rf(folder) }

      # @return [String] Random value, as a credential
      def random_value = SecureRandom.alphanumeric(20)

      # @return [Boolean] The value is hidden in a text (declared secret)
      def hidden?(value) = !Secret::Hider.instance.hide_secrets_in_string("before #{value} after").include?(value)

      it 'saves the session as JSON under the name of the plugin, with the date of the save' do
        saved = store.save({'user' => 'someone'})
        expect(saved['user']).to(eq('someone'))
        expect(Time.iso8601(saved['saved'])).to(be_within(5).of(Time.now))
        expect(JSON.parse(File.read(File.join(folder, 'sample_session.txt')))).to(eq(saved))
      end

      it 'loads the saved session, also from another store of the same plugin' do
        saved = store.save({'user' => 'someone'})
        expect(described_class.new(persistency: PersistencyFolder.new(folder), plugin: 'sample').load).to(eq(saved))
      end

      it 'refuses a missing session, with the command to log in' do
        expect { store.load }.to(raise_error(BadArgument, 'No session of plugin sample: execute: ascli sample login'))
      end

      it 'gives nil for a missing session when not mandatory' do
        expect(store.load(mandatory: false)).to(be_nil)
      end

      it 'takes a saved value that is not a JSON object as no session' do
        persistency.put('sample_session', 'not JSON')
        expect(store.load(mandatory: false)).to(be_nil)
        persistency.put('sample_session', '["a list"]')
        expect { store.load }.to(raise_error(BadArgument))
      end

      it 'deletes the session' do
        store.save({'user' => 'someone'})
        expect(store.delete).to(be_nil)
        expect(store.load(mandatory: false)).to(be_nil)
        expect(File.exist?(File.join(folder, 'sample_session.txt'))).to(be(false))
        expect { store.delete }.not_to(raise_error)
      end

      it 'declares the values of secret keys when saved' do
        token = random_value
        store.save({'access_token' => token, 'user' => 'someone-not-hidden'})
        expect(hidden?(token)).to(be(true))
        expect(hidden?('someone-not-hidden')).to(be(false))
      end

      it 'declares the values of secret keys when loaded by another process' do
        secret = random_value
        persistency.put('sample_session', JSON.generate({'client_secret' => secret}))
        expect(hidden?(secret)).to(be(false))
        store.load
        expect(hidden?(secret)).to(be(true))
      end

      it 'declares a cookie header and its long values' do
        long = random_value
        header = "lang=en_US_short; sid=#{long}"
        store.save({'cookie' => header})
        expect(hidden?(header)).to(be(true))
        expect(hidden?(long)).to(be(true))
        expect(hidden?('en_US_short')).to(be(false))
      end

      it 'declares the values of cookies of a browser and of a Hash of cookies by name, not their other fields' do
        browser = random_value
        by_name = random_value
        domain = "#{SecureRandom.alphanumeric(12).downcase}.example.com"
        store.save({'cookies' => [{'name' => 'sid', 'value' => browser, 'domain' => domain}], 'session_cookies' => {'sid' => by_name}})
        expect(hidden?(browser)).to(be(true))
        expect(hidden?(by_name)).to(be(true))
        expect(hidden?(domain)).to(be(false))
      end

      it 'declares the values of cookies at any depth' do
        long = random_value
        store.save({'headers' => {'Cookie' => "sid=#{long}", 'Accept' => 'application/json'}})
        expect(hidden?(long)).to(be(true))
        expect(hidden?('application/json')).to(be(false))
      end
    end
  end
end
