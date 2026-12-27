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
            [[{'id' => 'f1'}], 1]
          end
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
          instance.define_singleton_method(:sleep) { |_| nil }
          instance.execute_action
        end

        describe 'recipient given by its name or email' do
          it 'is looked up in contacts' do
            # `instance_double` refuses a method that the API client does not have
            allow(api).to(receive(:lookup_with_q).and_return({'name' => 'user@example.com', 'type' => 'user'}))
            context = Context.new
            context.man_header = false
            context.options = Parser.new('test', [])
            instance = described_class.new(context: context)
            api_double = api
            instance.define_singleton_method(:api_v5) { api_double }
            parameters = {'recipients' => ['user@example.com']}
            instance.send(:normalize_recipients, parameters, :recipients)
            expect(parameters).to(eq({'recipients' => [{name: 'user@example.com', recipient_type: 'user'}]}))
          end
        end

        describe 'shared_folders browse' do
          before do
            responses[[:read, 'shared_folders']] = {
              'shared_folders' => [
                {'id' => 'sf1', 'name' => 'one', 'node_id' => 'n1'},
                {'id' => 'sf2', 'name' => 'twin', 'node_id' => 'n1'},
                {'id' => 'sf3', 'name' => 'twin', 'node_id' => 'n1'}
              ]
            }
          end

          it 'reports an unknown shared folder as an identifier not found' do
            expect { execute('shared_folders', 'browse', 'sf9') }.to(raise_error(BadIdentifier, 'Shared folder with identifier=sf9: not found'))
          end

          it 'reports a lookup that matches no shared folder, or several, as an identifier not found' do
            expect { execute('shared_folders', 'browse', '%name:none') }.to(raise_error(BadIdentifier, 'Shared folder with name=none: not found'))
            expect { execute('shared_folders', 'browse', '%name:twin') }.to(raise_error(BadIdentifier, 'Shared folder with name=twin: found 2'))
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
        end

        describe 'packages receive' do
          it 'receives the next packages after a failure, and gives the error at the end' do
            started = []
            allow(api).to(receive(:list_entities_limit_offset_total_count).and_return([[{'id' => 'p1'}, {'id' => 'p2'}], 2]))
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
