# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Faspex5::Commands: commands with an API double — no Faspex server needed.

require_relative '../../../cli/context'
require_relative '../../../cli/parser'
require_relative '../commands'
require_relative '../../../cli/runner'

module Aspera
  module Cli
    module Plugins
      RSpec.describe(Aspera::Plugins::Faspex5::Commands) do
        # Calls received by the API double: [method, path, *args]
        let(:calls) { [] }
        # Response of the API double, by [method, path], default: empty Hash
        let(:responses) { {} }
        let(:progress_bar) { double('progress', event: nil) }

        let(:api) do
          api = instance_double(Aspera::Plugins::Faspex5::Api, pub_link_context: nil)
          %i[read create update delete].each do |method|
            allow(api).to(receive(method)) do |path, *args|
              calls.push([method, path, *args])
              response = responses.fetch([method, path]) { {} }
              response.is_a?(Proc) ? response.call : response
            end
          end
          allow(api).to(receive(:list_entities_limit_offset_total_count)) do |**kwargs|
            calls.push([:list, kwargs])
            items = responses.fetch([:list, kwargs[:entity]]) { [{'id' => 'f1'}] }
            [items, items.length]
          end
          # Same as `Rest::List::LimitOffset`
          allow(api).to(receive(:paging).and_return(Rest::Paging::Offset.new))
          allow(api).to(receive(:read_list)) { |entity, **kwargs| api.list_entities_limit_offset_total_count(entity: entity, **kwargs) }
          allow(api).to(receive(:lookup_entity_by_field)) do |**kwargs|
            calls.push([:lookup, kwargs])
            {'id' => "id_of_#{kwargs[:value]}", 'user_id' => "user_id_of_#{kwargs[:value]}"}
          end
          api
        end

        # @param argv [Array<String>] command line
        # @return [Result::Base] command result
        def execute(*argv)
          context = Context.new
          context.man_header = false
          context.formatter = double(display_status: nil)
          context.progress_bar = progress_bar
          context.options = Parser.new('test', argv)
          instance = described_class.new(context: context)
          api_double = api
          instance.define_singleton_method(:api_v5) { api_double }
          allow_any_instance_of(Aspera::Plugins::Faspex5::Packages).to(receive(:sleep))
          instance.execute_action
        end

        describe 'shared_folders browse' do
          before do
            responses[[:list, 'shared_folders']] = [
              {'id' => 'sf1', 'name' => 'one', 'node_id' => 'n1'},
              {'id' => 'sf2', 'name' => 'twin', 'node_id' => 'n1'},
              {'id' => 'sf3', 'name' => 'twin', 'node_id' => 'n1'}
            ]
          end

          it 'reports an unknown shared folder as an identifier not found' do
            expect { execute('shared_folders', 'browse', 'sf9') }.to(raise_error(BadIdentifier, 'Shared folder with identifier=sf9: not found'))
          end

          it 'reports a lookup that matches no shared folder, or several, as an identifier not found' do
            expect { execute('shared_folders', 'browse', '%name:none') }.to(raise_error(BadIdentifier, 'Shared folder with name=none: not found'))
            expect { execute('shared_folders', 'browse', '%name:twin') }.to(raise_error(BadIdentifier, 'Shared folder with name=twin: found 2'))
          end

          it 'lists all pages, not the first one of the server only' do
            expect(execute('shared_folders', 'list', '--query=@json:{"max":50}').data.length).to(eq(3))
            expect(calls).to(eq([[:list, {entity: 'shared_folders', items_key: nil, query: {'max' => 50}}]]))
          end
        end

        describe 'admin' do
          it 'deletes the SMTP configuration' do
            expect(execute('admin', 'smtp', 'delete').data).to(eq('SMTP configuration deleted'))
            expect(calls).to(eq([[:delete, 'configuration/smtp']]))
          end

          it 'sends a password reset email to an account' do
            expect(execute('admin', 'accounts', 'reset_password', 'a1').data).to(eq('password reset, user shall check email'))
            expect(calls).to(eq([[:create, 'accounts/a1/reset_password', {}]]))
          end

          it 'lists the next files to process' do
            expect(execute('admin', 'file_processing', 'next').data).to(eq([{'id' => 'f1'}]))
            expect(calls).to(eq([[:list, {entity: 'file_processing', operation: 'POST', items_key: 'files'}]]))
          end

          it 'lists the resources, with the parameters of their configuration' do
            result = execute('admin', 'metadata_profiles', 'list', '--query=@json:{"max":1}')
            expect(result.total).to(eq(1))
            expect(calls).to(eq([[:list, {entity: 'configuration/metadata_profiles', items_key: 'profiles', query: {'max' => 1}}]]))
            calls.clear
            expect(execute('admin', 'shared_inboxes', 'members', 's1', 'list').total).to(eq(1))
            expect(calls).to(eq([[:list, {entity: 'shared_inboxes/s1/members', items_key: 'members', query: nil}]]))
            calls.clear
            result = execute('admin', 'jobs', 'list')
            expect(result.fields).to(eq(%w[id job_name job_type status]))
            expect(calls).to(eq([[:list, {entity: 'jobs', items_key: nil, query: nil}]]))
            expect(execute('admin', 'events', 'purge', 'policies', 'list').data).to(eq([{'id' => 'f1'}]))
          end

          it 'lists the types of email notifications, without request' do
            expect(execute('admin', 'email_notifications', 'list').data).to(eq(Aspera::Plugins::Faspex5::Api::EMAIL_NOTIF_LIST))
            expect(calls).to(be_empty)
          end

          it 'modifies a member of a shared inbox' do
            expect(execute('admin', 'shared_inboxes', 'members', 's1', 'modify', '%name:john', '@json:{"access":"standard"}').data).to(eq('modified'))
            expect(calls.last).to(eq([:update, 'shared_inboxes/s1/members/user_id_of_john', {'access' => 'standard'}]))
          end

          it 'finds a custom access user of a shared folder by name' do
            execute('admin', 'nodes', 'shared_folders', 'n1', 'user', 'sf1', 'show', '%name:john')
            expect(calls.first).to(eq([:lookup, {entity: 'nodes/n1/shared_folders/sf1/custom_access_users', items_key: 'users', field: 'name', value: 'john'}]))
            expect(calls.last).to(eq([:read, 'nodes/n1/shared_folders/sf1/custom_access_users/id_of_john']))
          end
        end

        describe 'packages' do
          it 'shows the file processing status of a package' do
            expect(execute('packages', 'file_processing', 'p1').data).to(eq([{'id' => 'f1'}]))
            expect(calls).to(eq([[:list, {entity: 'packages/p1/file_statuses', items_key: 'files'}]]))
          end

          it 'deletes one package, or a list of packages in one call with option bulk' do
            bodies = []
            allow(api).to(receive(:call)) { |**kwargs| bodies.push(kwargs.slice(:operation, :subpath, :body)) }
            execute('packages', 'delete', 'p1')
            execute('packages', 'delete', '@list:,p1,p2', '--bulk=yes')
            expect(bodies).to(eq([%w[p1], %w[p1 p2]].map { |ids| {operation: 'DELETE', subpath: 'packages', body: {ids: ids}} }))
          end

          it 'waits for the status of a package and shows progress' do
            statuses = [
              {'upload_status' => 'submitted'},
              {'upload_status' => 'transferring', 'bytes_total' => '10'},
              {'upload_status' => 'transferring', 'bytes_written' => '5'},
              {'upload_status' => 'completed'}
            ]
            responses[[:read, 'packages/p1/upload_details']] = -> { statuses.shift }
            expect(execute('packages', 'status', 'p1', '@json:["completed"]').data).to(eq({'upload_status' => 'completed', 'id' => 'p1'}))
            expect(progress_bar).to(have_received(:event).with(:sessions_init, session_id: nil, info: 'submitted'))
            expect(progress_bar).to(have_received(:event).with(:session_size, session_id: 'p1', info: 10))
            expect(progress_bar).to(have_received(:event).with(:transfer, session_id: 'p1', info: 5))
            expect(progress_bar).to(have_received(:event).with(:end, info: true))
          end

          it 'gives the status at once without a list of status' do
            responses[[:read, 'packages/p1/upload_details']] = {'upload_status' => 'timed_out'}
            expect(execute('packages', 'status', 'p1').data).to(eq({'upload_status' => 'timed_out', 'id' => 'p1'}))
          end

          it 'ends with an error when the upload ends with a status that is not in the list' do
            %w[failed stopped timed_out validation_failed].each do |status|
              responses[[:read, 'packages/p1/upload_details']] = {'upload_status' => status}
              expect { execute('packages', 'status', 'p1', '@list:,completed') }.to(raise_error(Aspera::Transfer::Error, "Package p1: #{status}"))
            end
            expect(progress_bar).to(have_received(:event).with(:end, info: false).exactly(4).times)
          end

          describe 'upload in error' do
            let(:clock) { [0] }

            before do
              allow(::Process).to(receive(:clock_gettime).and_call_original)
              allow(::Process).to(receive(:clock_gettime).with(::Process::CLOCK_MONOTONIC)) { clock[0] += 50 }
            end

            it 'goes on if the server tries again' do
              statuses = %w[transferring error error transferring completed]
              responses[[:read, 'packages/p1/upload_details']] = -> { {'upload_status' => statuses.shift} }
              expect(execute('packages', 'status', 'p1', '@list:,completed').data['upload_status']).to(eq('completed'))
            end

            it 'is a failure if it lasts' do
              responses[[:read, 'packages/p1/upload_details']] = {'upload_status' => 'error'}
              expect { execute('packages', 'status', 'p1', '@list:,completed') }.to(raise_error(Aspera::Transfer::Error, 'Package p1: error'))
              expect(calls.length).to(eq(5))
            end
          end

          it 'goes on when the server is not available for a short time, but not if the first request fails' do
            allow(Log.log).to(receive(:warn))
            answers = [{'upload_status' => 'transferring'}, Errno::ECONNREFUSED, {'upload_status' => 'completed'}]
            responses[[:read, 'packages/p1/upload_details']] = -> { answers.shift.then { |answer| answer.is_a?(Hash) ? answer : raise(answer) } }
            expect(execute('packages', 'status', 'p1', '@list:,completed').data['upload_status']).to(eq('completed'))
            answers = [Errno::ECONNREFUSED]
            expect { execute('packages', 'status', 'p1', '@list:,completed') }.to(raise_error(Errno::ECONNREFUSED))
          end
        end

        describe 'packages wait' do
          let(:packages) { [] }

          before { responses[[:read, 'packages/p1']] = -> { packages.length > 1 ? packages.shift : packages.first } }

          it 'waits until the package is available to recipients, by default' do
            packages.push({'status' => 'transferring'}, {'status' => 'uploaded_for_processing', 'upload_status' => 'completed'}, {'status' => 'completed', 'upload_status' => 'completed'})
            expect(execute('packages', 'wait', 'p1').data['status']).to(eq('completed'))
            expect(calls.length).to(eq(3))
          end

          it 'waits for the end of the upload' do
            responses[[:read, 'packages/p1/upload_details']] = {'upload_status' => 'completed'}
            expect(execute('packages', 'wait', 'p1', 'uploaded').data).to(eq({'upload_status' => 'completed', 'id' => 'p1'}))
          end

          it 'waits for a download' do
            allow(api).to(receive(:package_downloaded?).and_return(false, true))
            packages.push({'status' => 'completed'})
            execute('packages', 'wait', 'p1', 'downloaded')
            expect(api).to(have_received(:package_downloaded?).with({'status' => 'completed'}).twice)
            allow(api).to(receive(:package_downloaded?).and_return(true))
            execute('packages', 'wait', 'p1', 'downloaded_by_all')
            expect(api).to(have_received(:package_downloaded?).with({'status' => 'completed'}, by_all: true))
          end

          it 'ends with an error when the event will not happen' do
            allow(api).to(receive(:package_downloaded?).and_return(false))
            [%w[file_processing_failed completed], %w[deleted completed], %w[paused stopped]].each do |status, upload_status|
              packages.replace([{'status' => status, 'upload_status' => upload_status}])
              expect { execute('packages', 'wait', 'p1') }.to(raise_error(Aspera::Transfer::Error, /Package p1/))
              expect { execute('packages', 'wait', 'p1', 'downloaded') }.to(raise_error(Aspera::Transfer::Error, /Package p1/))
            end
          end
        end

        describe 'packages send with files of a shared folder' do
          let(:user_transfer_spec) { {} }
          let(:package) { {'title' => 'hello', 'recipients' => [{'name' => 'user'}]} }

          before do
            transfer = double('transfer', source_list: ['/file'], assert_no_dry_run: nil, user_transfer_spec: user_transfer_spec)
            allow_any_instance_of(described_class).to(receive(:transfer).and_return(transfer))
            responses[[:list, 'shared_folders']] = [{'id' => 'sf1', 'name' => 'folder', 'node_id' => 'n1'}, {'id' => 'sf2', 'name' => 'other', 'node_id' => 'n1'}]
            responses[[:create, 'packages']] = {'id' => 'p1'}
            responses[[:create, 'packages/p1/remote_transfer']] = {'status' => 'submitted'}
            responses[[:read, 'packages/p1/upload_details']] = {'upload_status' => 'completed'}
          end

          def send_package(package, folder: '%name:folder') = execute('packages', 'send', "@json:#{JSON.generate(package)}", "--shared-folder=#{folder}")

          # @return [Array, nil] Call that creates the package
          def creation = calls.find { |call| call.first(2).eql?([:create, 'packages']) }

          it 'waits for the end of the transfer' do
            expect(send_package(package).data).to(eq({'upload_status' => 'completed', 'id' => 'p1'}))
            expect(creation).to(eq([:create, 'packages', package]))
            expect(calls).to(include([:create, 'packages/p1/remote_transfer', {shared_folder_id: 'sf1', paths: ['/file']}]))
          end

          it 'creates no package when a file, or the folder, is not found' do
            responses[[:create, 'nodes/n1/shared_folders/sf2/browse']] = -> { raise Rest::CallError, {messages: ['No such file or directory'], code: 404} }
            expect { send_package(package, folder: 'sf2') }.to(raise_error(BadArgument, 'Not found in shared folder other: /file'))
            expect { send_package(package, folder: 'sf9') }.to(raise_error(BadIdentifier, 'Shared folder with identifier=sf9: not found'))
            expect(creation).to(be_nil)
          end

          it 'gives the password of encryption at rest' do
            user_transfer_spec['content_protection_password'] = 'the pass phrase'
            send_package(package)
            expect(creation).to(eq([:create, 'packages', package.merge('ear_enabled' => true)]))
            expect(calls.map(&:last)).to(include(hash_including(content_protection_passphrase: 'the pass phrase')))
          end

          it 'does not create a package whose files would not be encrypted' do
            expect { send_package(package.merge('ear_enabled' => true)) }.to(raise_error(Aspera::ParameterError, /transfer spec parameter content_protection_password/))
            user_transfer_spec['content_protection'] = 'encrypt'
            expect { send_package(package) }.to(raise_error(Aspera::ParameterError, /transfer spec parameter content_protection_password/))
            user_transfer_spec['content_protection_password'] = 'the pass phrase'
            expect { send_package(package.merge('ear_enabled' => false)) }.to(raise_error(Aspera::ParameterError, /ear_enabled must be true/))
            expect(creation).to(be_nil)
          end
        end

        describe 'packages receive' do
          it 'receives the next packages after a failure, and gives the error at the end' do
            started = []
            allow(api).to(receive(:list_entities_limit_offset_total_count).and_return([[{'id' => 'p1'}, {'id' => 'p2'}], 2]))
            allow(api).to(receive(:recipient_query).and_return({}))
            allow(api).to(receive(:call)) { |**kwargs| {'id' => kwargs[:subpath][%r{packages/([^/]+)/}, 1]} }
            transfer = double('transfer', ts_source_paths: [])
            allow(transfer).to(receive(:start)) do |transfer_spec, **|
              started.push(transfer_spec['id'])
              started.length.eql?(1) ? Aspera::Transfer::Result.error(Aspera::Transfer::Error.new('disk full')) : Aspera::Transfer::Result.success
            end
            allow_any_instance_of(described_class).to(receive(:transfer).and_return(transfer))
            # Declared by the service `transfer`, doubled here
            allow_any_instance_of(Parser).to(receive(:get_option).and_call_original)
            allow_any_instance_of(Parser).to(receive(:get_option).with(:once_only, mandatory: true).and_return(false))
            allow(Log.log).to(receive(:error))
            expect { execute('packages', 'receive', 'ALL') }.to(raise_error(Aspera::Transfer::Error, 'disk full'))
            expect(started).to(eq(%w[p1 p2]))
          end
        end

        describe 'browse' do
          let(:browse_calls) { [] }

          # @param pages [Array<Array(Hash, Hash)>] body and headers of each response
          def pages(*pages)
            allow(api).to(receive(:call)) do |**kwargs|
              # copy: the query is modified between calls
              browse_calls.push({subpath: kwargs[:subpath], query: kwargs[:query].dup, body: kwargs[:body]})
              pages.shift
            end
          end

          it 'browses pages with the iteration token' do
            pages(
              [{'items' => [{'path' => '/a'}]}, {Aspera::Plugins::Faspex5::Api::HEADER_X_NEXT_ITER_TOKEN => 'next'}],
              [{'items' => [{'path' => '/b'}]}, {}]
            )
            expect(execute('admin', 'nodes', 'browse', 'n1', '/').data).to(eq([{'path' => '/a'}, {'path' => '/b'}]))
            expect(browse_calls.map { |call| call[:query] }).to(eq([{'per_page' => 500}, {'per_page' => 500, 'iteration_token' => 'next'}]))
            expect(browse_calls.first[:subpath]).to(eq('nodes/n1/browse/page'))
          end

          it 'browses folders recursively, up to the maximum number of items' do
            pages(
              [{'items' => [{'path' => '/a', 'type' => 'directory'}, {'path' => '/b', 'type' => 'file'}]}, {}],
              [{'items' => [{'path' => '/a/c', 'type' => 'file'}, {'path' => '/a/d', 'type' => 'file'}]}, {}]
            )
            result = execute('admin', 'nodes', 'browse', 'n1', '/', '--query=@json:{"recursive":true,"max":3}')
            expect(result.data.map { |item| item['path'] }).to(eq(%w[/a /b /a/c]))
            expect(browse_calls.map { |call| call[:body]['path'] }).to(eq(%w[/ /a]))
          end

          it 'reads the page after an empty page with a token' do
            pages([{'items' => []}, {Aspera::Plugins::Faspex5::Api::HEADER_X_NEXT_ITER_TOKEN => 'next'}], [{'items' => [{'path' => '/b'}]}, {}])
            expect(execute('admin', 'nodes', 'browse', 'n1', '/', '--query=@json:{"filters":{"basenames":["b"]}}').data).to(eq([{'path' => '/b'}]))
            expect(browse_calls.last[:body]['filters']).to(eq({'basenames' => ['b']}))
          end

          it 'browses with offset and limit without paging' do
            pages(
              [{'items' => [{'path' => '/a'}], 'item_count' => 1, 'total_count' => 2}, {}],
              [{'items' => [{'path' => '/b'}], 'item_count' => 1, 'total_count' => 2}, {}]
            )
            result = execute('admin', 'nodes', 'browse', 'n1', '/', '--query=@json:{"paging":false}')
            expect(result.data).to(eq([{'path' => '/a'}, {'path' => '/b'}]))
            expect(result.total).to(eq(2))
            expect(browse_calls.map { |call| call[:query] }).to(eq([{'offset' => 0, 'limit' => 500}, {'offset' => 1, 'limit' => 500}]))
          end

          it 'starts at the first item of each folder without paging' do
            pages(
              [{'items' => [{'path' => '/a', 'type' => 'directory'}], 'total_count' => 1}, {}],
              [{'items' => [{'path' => '/a/b', 'type' => 'file'}], 'total_count' => 1}, {}]
            )
            expect(execute('admin', 'nodes', 'browse', 'n1', '/', '--query=@json:{"paging":false,"recursive":true}').data.length).to(eq(2))
            expect(browse_calls.map { |call| call[:query]['offset'] }).to(eq([0, 0]))
          end
        end
      end
    end
  end
end
