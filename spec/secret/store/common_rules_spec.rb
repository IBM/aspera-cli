# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Rules that are the same for all the types of stores concerned: a new type is added to the lists of this file.
# The stores are created without connection: only the methods that read the service are replaced.

require_relative '../../../lib/aspera/secret/store/factory'
require 'json'
require 'securerandom'

RSpec.describe('Common rules of the stores of secrets') do
  let(:password) { SecureRandom.alphanumeric(20) }
  # Type → parameters
  let(:parameters) do
    {
      aws:     {type: 'aws', region: 'eu-west-1'},
      azure:   {type: 'azure', url: 'https://my-vault.vault.azure.net', auth: 'cli'},
      ccp:     {type: 'cyberark', source: 'ccp', url: 'https://ccp.example.com', app_id: 'my_app'},
      conjur:  {type: 'cyberark', source: 'conjur', url: 'https://conjur.example.com', account: 'my_org', login: 'my_login', api_key: password},
      keepass: {type: 'keepass', file: 'my.kdbx', password: password},
      command: {type: 'command', get: ['my_tool', '{path}']}
    }
  end

  def create(type, changes = {})
    Aspera::Secret::Store::Factory.create(parameters.fetch(type).merge(changes))
  rescue Aspera::Secret::Error => e
    raise unless e.message.include?('requires gem')
    # Optional gem not installed, e.g. in CI
    skip(e.message)
  end

  def reference(text) = Aspera::Secret.parse_reference("secret://s/#{text}")

  %i[aws azure ccp conjur keepass command].each do |type|
    it "#{type} is read only, and tells what to use instead" do
      store = create(type)
      expect(store.read_only?).to(be(true))
      [-> { store.set({label: 'a'}) }, -> { store.delete(label: 'a') }, -> { store.write_reference(reference('a'), {}) }].each do |write|
        expect(&write).to(raise_error(Aspera::Secret::Error, /\Atype \w+ is read only: change /))
      end
    end
  end

  # Stores where a secret is a text
  %i[aws azure conjur].each do |type|
    describe "value of a secret of #{type}" do
      let(:store) { create(type) }

      def value_is(text)
        allow(store).to(receive(:read_secret).and_return({value: text, version: 'v', updated_time: nil}))
      end

      it 'has the fields of a JSON object that a reference can read, and never changes the label' do
        value_is(JSON.generate(label: 'other', password: password, port: 33_001, active: false, empty: '', none: nil, nested: {a: 1}))
        expect(store.get(label: 'my_label')).to(eq({label: 'my_label', password: password, port: '33001', active: 'false'}))
        expect(store.read_fields(reference('a'))).to(eq({fields: %w[label password port active], version: 'v', updated_time: nil}))
        expect(store.read_reference(reference('a'))).to(eq({value: password, version: 'v', updated_time: nil}))
        expect(store.read_reference(reference('a#port'))[:value]).to(eq('33001'))
        expect { store.read_reference(reference('a#none')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: none'))
        expect { store.read_reference(reference('a#nested')) }.to(raise_error(Aspera::Secret::Error, 'field nested is not a string'))
      end

      it 'has the field password for another text, also when it is JSON but not an object' do
        [password, "{#{password}", '[1]', '12', '"a"'].each do |text|
          value_is(text)
          expect(store.read_reference(reference('a'))[:value]).to(eq(text))
          expect(store.read_reference(reference('a#password'))[:value]).to(eq(text))
          expect { store.read_reference(reference('a#username')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: username'))
        end
      end

      it 'is not a value to use when it is empty' do
        value_is('')
        expect(store.read_fields(reference('a'))[:fields]).to(eq([]))
        expect { store.read_reference(reference('a')) }.to(raise_error(Aspera::Secret::NotFound, 'field password is empty'))
      end

      it 'is not read when it is binary' do
        value_is(nil)
        expect(store.read_fields(reference('a'))[:fields]).to(eq([]))
        [-> { store.get(label: 'a', exception: false) }, -> { store.read_reference(reference('a')) }].each do |read|
          expect(&read).to(raise_error(Aspera::Secret::Error, /binary value: not supported/))
        end
      end

      it 'is read by label with the same fields as a reference' do
        value_is(JSON.generate(id: 'my_id', label: 'other', password: password))
        expect(store.get_field(label: 'a', field: 'id')).to(eq('my_id'))
        expect(store.get_field(label: 'a', field: 'label')).to(eq('other'))
        value_is(password)
        expect(store.get_field(label: 'a', field: 'password')).to(eq(password))
        expect(store.get_field(label: 'a', field: 'label')).to(be_nil)
      end

      it 'is skipped in the list of all with a warning when only this one cannot be read' do
        allow(store).to(receive(:ids).and_return([{label: 'ok'}, {label: 'binary'}, {label: 'denied'}, {label: 'deleted'}]))
        allow(store).to(receive(:read_secret)) do |label, *|
          case label
          when 'denied' then raise Aspera::Secret::Store::TextSecrets::Unreadable, 'no permission'
          when 'deleted' then raise Aspera::Secret::NotFound, 'none'
          else {value: (password unless label.eql?('binary')), version: nil, updated_time: nil}
          end
        end
        warnings = []
        allow(Aspera::Log.log).to(receive(:warn)) { |&block| warnings.push(block.call) }
        expect(store.all).to(eq([{label: 'ok', password: password}]))
        expect(warnings).to(eq(['binary: the secret has a binary value: not supported', 'denied: no permission']))
        # For all secrets
        [Aspera::Secret::AuthenticationError, Aspera::Secret::Error].each do |error|
          allow(store).to(receive(:read_secret).and_raise(error, 'refused'))
          expect { store.all }.to(raise_error(error, 'refused'))
        end
      end

      it 'is nil when there is no secret, only if asked' do
        allow(store).to(receive(:read_secret).and_raise(Aspera::Secret::NotFound, 'none'))
        expect(store.get(label: 'a', exception: false)).to(be_nil)
        expect { store.get(label: 'a') }.to(raise_error(Aspera::Secret::NotFound))
      end
    end
  end

  # Stores without folders, where names contain `/`: list of all names
  {
    aws:    ->(names) { [:list_secrets, names.map { |name| Struct.new(:name).new(name) }] },
    conjur: ->(names) { [:ids, names.map { |name| {label: name} }] }
  }.each do |type, listing|
    it "#{type} lists the parts of the names as folders, a folder before a secret of same name" do
      store = create(type)
      method, result = listing.call(%w[top a/b a a/c/d a/c/e ab])
      allow(store).to(receive(method).and_return(result))
      expect(store.list_folder('')).to(eq([{name: 'a', folder: true}, {name: 'a', folder: false}, {name: 'ab', folder: false}, {name: 'top', folder: false}]))
      expect(store.list_folder('a')).to(eq([{name: 'b', folder: false}, {name: 'c', folder: true}]))
      expect(store.list_folder('a/c/')).to(eq([{name: 'd', folder: false}, {name: 'e', folder: false}]))
      expect(store.list_folder('none')).to(eq([]))
    end
  end

  describe 'URL of a server' do
    let(:secure_urls) do
      %w[https://vault.example.com https://vault.example.com:8443/ http://localhost:5000 http://LOCALHOST http://127.0.0.1:5000 http://127.0.0.2 http://[::1]:5000]
    end
    let(:refused_urls) do
      [
        'http://vault.example.com', 'http://localhost.example.com', 'http://127.0.0.1.example.com', 'http://10.0.0.1', 'ftp://localhost', 'vault.example.com',
        'https://', 'https://a b', 'https://user@vault.example.com', 'https://vault.example.com?a=b', 'https://vault.example.com#a', '', 1
      ]
    end

    # Type → parameter that is a URL, others that are required with this URL
    {
      aws:    [:endpoint, {}],
      azure:  [:url, {scope: 'https://vault.azure.net/.default'}],
      ccp:    [:url, {}],
      conjur: [:url, {}]
    }.each do |type, (name, others)|
      it "of #{type} is HTTPS, or this computer" do
        secure_urls.each { |url| expect { create(type, others.merge(name => url)) }.not_to(raise_error, url) }
        refused_urls.each { |url| expect { create(type, others.merge(name => url)) }.to(raise_error(Aspera::ParameterError, /\b#{name}: expecting/), url.to_s) }
      end
    end
  end
end
