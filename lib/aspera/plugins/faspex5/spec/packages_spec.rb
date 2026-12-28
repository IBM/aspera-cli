# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../packages'
require 'securerandom'

# Functions on packages, with a double of the API: no Faspex server needed
RSpec.describe(Aspera::Plugins::Faspex5::Packages) do
  subject(:packages) { described_class.new(api) }

  let(:link) { nil }
  let(:api) { instance_double(Aspera::Plugins::Faspex5::Api, pub_link_context: link) }

  describe '#create' do
    before do
      allow(api).to(receive(:create)) { |_path, package| package.merge('id' => 'p1') }
      allow(api).to(receive(:lookup_with_q)) { |_entity, value:, **| {'name' => value, 'type' => 'user'} }
    end

    it 'finds the recipients given by name in all lists, only in the types requested, and does not modify the parameters' do
      parameters = {'title' => 'T', 'recipient_types' => 'user', 'recipients' => ['a@example.com', {'name' => 'b'}], 'private_recipients' => ['c@example.com']}.freeze
      expect(packages.create(parameters)).to(eq({
        'id'                 => 'p1',
        'title'              => 'T',
        'recipients'         => [{name: 'a@example.com', recipient_type: 'user'}, {'name' => 'b'}],
        'private_recipients' => [{name: 'c@example.com', recipient_type: 'user'}]
      }))
      query = Aspera::Rest.php_style({context: 'packages', type: ['user']})
      expect(api).to(have_received(:lookup_with_q).with('contacts', value: 'a@example.com', field: %w[name email], query: query))
      expect(api).to(have_received(:lookup_with_q).with('contacts', value: 'c@example.com', field: %w[name email], query: query))
      expect(parameters['recipients'].first).to(eq('a@example.com'))
    end

    context 'with the search of the API, a "contains" filter' do
      let(:contacts) do
        [
          {'name' => 'john', 'email' => 'john.smith@example.com', 'type' => 'user'},
          {'name' => 'Sales Europe', 'type' => 'workgroup'}
        ]
      end

      let(:api) { Aspera::Plugins::Faspex5::Api.allocate }

      before do
        allow(api).to(receive(:pub_link_context))
        allow(api).to(receive(:lookup_with_q).and_call_original)
        allow(api).to(receive(:read_list)) do |entity, query:|
          expect(entity).to(eq('contacts'))
          found = contacts.select { |contact| contact.values.any? { |value| value.downcase.include?(query['q'].downcase) } }
          [found, found.length]
        end
      end

      # @return [Array<Hash>] Recipients of the package created
      def recipients(*names) = packages.create({'recipients' => names})['recipients']

      it 'finds a recipient by its name or email, without regard to case' do
        expect(recipients('JOHN', 'John.Smith@example.com', 'sales europe')).to(eq([{name: 'john', recipient_type: 'user'}] * 2 + [{name: 'Sales Europe', recipient_type: 'workgroup'}]))
      end

      it 'does not send to a contact whose name or email contains the text' do
        expect { recipients('smith@example.com') }.to(raise_error(Aspera::EntityNotFound, /partial matches: john \(john.smith@example.com\)/))
        expect { recipients('Sales') }.to(raise_error(Aspera::EntityNotFound, /partial matches: Sales Europe/))
        expect(api).not_to(have_received(:create))
      end

      it 'prefers the name, that identifies a recipient, to the email, that several users may have' do
        contacts.push({'name' => 'john.smith@example.com', 'email' => 'john.smith@example.com', 'type' => 'external_user'})
        expect(recipients('john.smith@example.com')).to(eq([{name: 'john.smith@example.com', recipient_type: 'external_user'}]))
      end
    end

    it 'refuses parameters that are not valid, before any request' do
      expect { packages.create({'recipients' => 'a@example.com'}) }.to(raise_error(Aspera::ParameterError, /recipients/))
      expect { packages.create({'recipients' => [], 'recipient_types' => [1]}) }.to(raise_error(Aspera::ParameterError, /recipient_types/))
      expect(api).not_to(have_received(:create))
    end

    context 'with a public link to a recipient' do
      let(:link) { {'name' => 'inbox', 'recipient_type' => 'shared_inbox'} }

      it 'uses this recipient if none is given' do
        expect(packages.create({'title' => 'T'})['recipients']).to(eq([{name: 'inbox', recipient_type: 'shared_inbox'}]))
        expect(packages.create({'recipients' => [{'name' => 'b'}]})['recipients']).to(eq([{'name' => 'b'}]))
      end
    end
  end

  describe 'transfer specs' do
    it 'are for any agent, to send and to receive' do
      allow(api).to(receive(:create).and_return({'token' => 't', 'authentication' => 'token'}))
      expect(packages.upload_spec('p1', ['/a'])).to(eq({'token' => 't'}))
      expect(api).to(have_received(:create).with('packages/p1/transfer_spec/upload', {paths: ['/a']}, query: {transfer_type: 'connect'}))
      allow(api).to(receive_messages(recipient_query: {'recipient_user_id' => '1'}, call: {'token' => 't', 'authentication' => 'token'}))
      expect(packages.download_spec('p1', group_name: 'inbox')).to(eq({'token' => 't'}))
      packages.download_spec('p1', paths: [{'path' => '/a'}], type: :sent)
      expect(api).to(have_received(:recipient_query).with('p1', group_name: 'inbox'))
      expect(api).to(have_received(:call).with(hash_including(body: {}, query: {type: :received, transfer_type: 'connect', 'recipient_user_id' => '1'})))
      expect(api).to(have_received(:call).with(hash_including(body: {'paths' => [{'path' => '/a'}]}, query: hash_including(type: :sent))))
    end
  end

  describe '#send_from_shared_folder' do
    let(:passphrase) { SecureRandom.alphanumeric(12) }

    before { allow(api).to(receive(:create)) { |path, _| path.eql?('packages') ? {'id' => 'p1'} : {'status' => 'submitted'} } }

    it 'creates the package, and starts the transfer' do
      result = packages.send_from_shared_folder({'title' => 'T'}, shared_folder_id: 'sf1', paths: ['/a'], passphrase: passphrase)
      expect(result).to(eq({'status' => 'submitted', 'id' => 'p1'}))
      expect(api).to(have_received(:create).with('packages', {'title' => 'T', 'ear_enabled' => true}).ordered)
      expect(api).to(have_received(:create).with('packages/p1/remote_transfer', {shared_folder_id: 'sf1', paths: ['/a'], content_protection_passphrase: passphrase}).ordered)
    end

    it 'gives the package created, also when its transfer is refused' do
      allow(api).to(receive(:create).with('packages/p1/remote_transfer', anything).and_raise(Aspera::Rest::CallError, 'no such folder'))
      created = nil
      expect { packages.send_from_shared_folder({'title' => 'T'}, shared_folder_id: 'sf1', paths: ['/a']) { |package| created = package } }.to(raise_error(Aspera::Rest::CallError))
      expect(created).to(eq({'id' => 'p1'}))
    end

    it 'creates no package whose files would be stored in clear' do
      expect { packages.send_from_shared_folder({'ear_enabled' => true}, shared_folder_id: 'sf1', paths: ['/a']) }.to(raise_error(Aspera::ParameterError))
      expect { packages.send_from_shared_folder({'ear_enabled' => false}, shared_folder_id: 'sf1', paths: ['/a'], passphrase: passphrase) }.to(raise_error(Aspera::ParameterError))
      expect(api).not_to(have_received(:create))
    end
  end

  describe '#missing_files' do
    it 'gives the paths that do not exist, not those that cannot be browsed' do
      # HTTP code, and code of the error
      answers = {'/a' => nil, '/missing' => ['200', 404], '/private' => ['200', 403], '/refused' => %w[403 9], '/down' => ['500', nil], '/route' => %w[404 1002]}
      allow(api).to(receive(:create)) do |_, body|
        http, code = answers.fetch(body[:path])
        raise Aspera::Rest::CallError, {messages: ['error'], code: code, response: Struct.new(:code).new(http)} unless http.nil?
        {'items' => []}
      end
      folder = {'id' => '2', 'node_id' => '3'}
      expect(packages.missing_files(folder, %w[/a /missing /private /refused])).to(eq(%w[/missing]))
      expect(api).to(have_received(:create).with('nodes/3/shared_folders/2/browse', {path: '/a'}))
      %w[/down /route].each { |path| expect { packages.missing_files(folder, [path]) }.to(raise_error(Aspera::Rest::CallError)) }
    end
  end

  describe '#status' do
    # @return [Array] State and error of the package for an event
    def situation(data, event, **options)
      allow(api).to(receive(:read).and_return(data))
      packages.status('p1', event, **options).then { |status| [status.state, status.error] }
    end

    it 'gives the situation of the upload, with one request' do
      expect(situation({'upload_status' => 'transferring'}, :uploaded)).to(eq([:waiting, nil]))
      expect(situation({'upload_status' => 'completed'}, :uploaded)).to(eq([:reached, nil]))
      expect(situation({'upload_status' => 'will_retry'}, :uploaded)).to(eq([:waiting, nil]))
      expect(situation({'upload_status' => 'error'}, :uploaded)).to(eq([:in_error, 'error']))
      expect(situation({'upload_status' => 'timed_out'}, :uploaded)).to(eq([:failed, 'timed_out']))
      expect(situation({'upload_status' => 'timed_out'}, :uploaded, upload_statuses: %w[timed_out])).to(eq([:reached, nil]))
      expect(api).to(have_received(:read).with('packages/p1/upload_details').exactly(6).times)
    end

    it 'gives the situation of the package' do
      expect(situation({'status' => 'completed', 'upload_status' => 'completed'}, :completed)).to(eq([:reached, nil]))
      expect(situation({'status' => 'paused', 'upload_status' => 'stopped'}, :completed)).to(eq([:failed, 'stopped']))
      allow(api).to(receive(:package_downloaded?)) { |_, by_all: false| !by_all }
      expect(situation({'status' => 'completed'}, :downloaded)).to(eq([:reached, nil]))
      expect(situation({'status' => 'completed'}, :downloaded_by_all)).to(eq([:waiting, nil]))
      expect(situation({'status' => 'deleted'}, :downloaded_by_all)).to(eq([:failed, 'deleted']))
    end

    it 'gives the answer of the API, and has a method for each state' do
      allow(api).to(receive(:read).and_return({'upload_status' => 'transferring', 'bytes_written' => 5}))
      status = packages.status('p1', :uploaded)
      expect(status.data).to(eq({'upload_status' => 'transferring', 'bytes_written' => 5, 'id' => 'p1'}))
      expect([status.waiting?, status.reached?, status.in_error?, status.failed?]).to(eq([true, false, false, false]))
    end

    it 'refuses an unknown event' do
      expect { packages.status('p1', :other) }.to(raise_error(Aspera::ParameterError, /event/))
    end
  end

  describe '#wait' do
    before { allow(packages).to(receive(:sleep)) }

    it 'gives each status read, and returns the last one' do
      allow(api).to(receive(:read).and_return({'status' => 'transferring'}, {'status' => 'completed'}))
      states = []
      expect(packages.wait('p1') { |status| states.push(status.state) }).to(be_reached)
      expect(states).to(eq(%i[waiting reached]))
    end

    it 'raises an error if the event will not happen' do
      allow(api).to(receive(:read).and_return({'status' => 'file_processing_failed'}))
      expect { packages.wait('p1') }.to(raise_error(Aspera::Transfer::Error, 'Package p1: file_processing_failed'))
    end
  end

  describe '#list' do
    it 'reads the packages of a box, of a group, or of all users' do
      allow(api).to(receive_messages(list_entities_limit_offset_total_count: [[{'id' => 'p1'}], 1], lookup_entity_by_field: {'id' => 'g1'}))
      expect(packages.list(query: {'max' => 1})).to(eq([[{'id' => 'p1'}], 1]))
      packages.list(box: 'ALL')
      packages.list(box: 'my group', group_type: :workgroups)
      expect(api).to(have_received(:list_entities_limit_offset_total_count).with(entity: 'inbox_all/packages', query: {'max' => 1}))
      expect(api).to(have_received(:list_entities_limit_offset_total_count).with(entity: 'packages', query: {}))
      expect(api).to(have_received(:list_entities_limit_offset_total_count).with(entity: 'workgroups/g1/packages', query: {}))
      expect(api).to(have_received(:lookup_entity_by_field).with(entity: :workgroups, value: 'my group'))
    end
  end

  it 'deletes packages in one request' do
    allow(api).to(receive(:call))
    expect(packages.delete(%w[p1 p2])).to(be_nil)
    expect(api).to(have_received(:call).with(hash_including(operation: 'DELETE', body: {ids: %w[p1 p2]})))
  end
end
