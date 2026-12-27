# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Node::Commands — Node API is doubled, no node server needed.

require 'spec_helper'
require_relative '../../../cli/context'
require_relative '../../../cli/parser'
require_relative '../../../cli/formatter'
require_relative '../commands'

module Aspera
  module Cli
    module Plugins
      RSpec.describe(Aspera::Plugins::Node::Commands) do
        let(:api) { instance_double(Aspera::Plugins::Node::Api, base_url: 'https://node.example.com') }
        let(:formatter) { instance_double(Formatter, display_item_count: nil) }

        # @param argv [Array<String>] command line
        # @return [Result] result of command
        def execute(*argv)
          context = Context.new
          context.man_header = false
          context.options = Parser.new('test', argv)
          context.formatter = formatter
          described_class.new(context: context, api: api).execute_action
        end

        describe 'browse (gen3)' do
          let(:folder) { {'path' => '/', 'type' => 'directory'} }

          # @param total [Integer] total number of entries in folder
          def pages(total)
            calls = []
            allow(api).to(receive(:create).with('files/browse', anything)) do |_path, query|
              calls.push(query.dup)
              skip = query['skip'] || 0
              {'self' => folder, 'total_count' => total, 'item_count' => 2, 'items' => [{'path' => "/f#{skip}"}, {'path' => "/f#{skip + 1}"}]}
            end
            calls
          end

          it 'reads all pages' do
            calls = pages(4)
            expect(execute('browse', '/').data.map { |item| item['path'] }).to(eq(%w[/f0 /f1 /f2 /f3]))
            expect(calls.map { |query| query['skip'] }).to(eq([nil, 2]))
          end

          it 'stops at the maximum number of items' do
            pages(10)
            expect(execute('browse', '/', '--query=@json:{"max":3}').data.length).to(eq(3))
            expect { execute('browse', '/', '--query=@json:{"max":"x"}') }.to(raise_error(ParameterError, /max must be an integer/))
          end

          # Folders of `tree`: their items
          let(:tree) { {'/' => %w[/d1 /f1], '/d1' => %w[/d1/a /d1/b /d1/c]} }

          # Pages of 2 items, of the folders of `tree`
          # @return [Array<Hash>] Bodies of the requests
          def tree_pages
            calls = []
            allow(api).to(receive(:create).with('files/browse', anything)) do |_path, query|
              calls.push(query.slice('path', 'skip', 'count'))
              names = tree.fetch(query['path'])
              items = names.drop(query['skip'] || 0).first(2).map { |path| {'path' => path, 'type' => tree.key?(path) ? 'directory' : 'file'} }
              {'self' => folder, 'total_count' => names.length, 'item_count' => items.length, 'items' => items}
            end
            calls
          end

          it 'browses folders recursively' do
            calls = tree_pages
            expect(execute('browse', '/', '--query=@json:{"recursive":true}').data.map { |item| item['path'] }).to(eq(%w[/d1 /f1 /d1/a /d1/b /d1/c]))
            expect(calls).to(eq([{'path' => '/', 'count' => 1000}, {'path' => '/d1', 'count' => 1000}, {'path' => '/d1', 'count' => 1000, 'skip' => 2}]))
          end

          it 'stops at the maximum number of items of all folders' do
            tree_pages
            expect(execute('browse', '/', '--query=@json:{"recursive":true,"max":3}').data.map { |item| item['path'] }).to(eq(%w[/d1 /f1 /d1/a]))
          end

          it 'gives the folder itself with self, in one call' do
            calls = tree_pages
            expect(execute('browse', '/', '--query=@json:{"self":true}').data).to(eq(folder))
            expect(calls.length).to(eq(1))
          end

          it 'makes a single call with skip, and displays the count' do
            calls = pages(10)
            expect(execute('browse', '/', '--query=@json:{"skip":4}').data.length).to(eq(2))
            expect(calls.length).to(eq(1))
            expect(formatter).to(have_received(:display_item_count).with(2, 10))
          end
        end

        describe 'stream' do
          it 'creates, shows, modifies and cancels' do
            allow(api).to(receive_messages(create: {'id' => 's1'}, read: {'id' => 's1', 'status' => 'running'}, update: {'id' => 's1'}, cancel: {'id' => 's1'}))
            expect(execute('stream', 'create', '@json:{"direction":"send"}').data).to(eq({'id' => 's1'}))
            expect(execute('stream', 'show', 's1').data['status']).to(eq('running'))
            execute('stream', 'modify', 's1', '@json:{"target_rate_kbps":1000}')
            execute('stream', 'cancel', 's1')
            expect(api).to(have_received(:create).with('streams', {'direction' => 'send'}))
            expect(api).to(have_received(:read).with('ops/transfers/s1'))
            expect(api).to(have_received(:update).with('streams/s1', {'target_rate_kbps' => 1000}))
            expect(api).to(have_received(:cancel).with('streams/s1'))
          end
        end

        describe 'watch_folder' do
          it 'shows, modifies, deletes and shows state' do
            allow(api).to(receive_messages(read: {'id' => 'w1'}, update: nil, delete: nil, headers: {}))
            expect(execute('watch_folder', 'show', 'w1').data).to(eq({'id' => 'w1'}))
            expect(execute('watch_folder', 'modify', 'w1', '@json:{"source":{"path":"/s"}}').data).to(eq('w1 updated'))
            expect(execute('watch_folder', 'delete', 'w1').data).to(eq('w1 deleted'))
            execute('watch_folder', 'state', 'w1')
            expect(api).to(have_received(:read).with('v3/watchfolders/w1/state'))
            expect(api).to(have_received(:update).with('v3/watchfolders/w1', {'source' => {'path' => '/s'}}))
            expect(api).to(have_received(:delete).with('v3/watchfolders/w1'))
          end
        end

        describe 'ssync lookup by name' do
          it 'fails if no sync has this name' do
            allow(api).to(receive(:read).with('asyncs').and_return({'ids' => [1]}))
            allow(api).to(receive(:read).with('asyncs/1').and_return({'configuration' => {'name' => 'other'}}))
            expect { execute('ssync', 'show', '%name:mine') }.to(raise_error(BadIdentifier, /mine/))
          end
        end

        describe 'access_keys do delete' do
          it 'deletes by file id' do
            allow(api).to(receive(:delete))
            execute('access_keys', 'do', 'self', 'delete', '%id:f1', '--root-id=1')
            expect(api).to(have_received(:delete).with('files/f1'))
          end
        end

        describe 'access_keys do sync' do
          let(:entry) { {'type' => 'folder', 'name' => 'sub', 'path' => '/top/sub'} }
          let(:token) { "Basic #{['<ACCESS_KEY>:<SECRET>'].pack('m0')}" }
          let(:gen4_spec) { {'token' => token, 'remote_host' => 'node.example.com', 'tags' => {'aspera' => {'node' => {'access_key' => 'ak', 'file_id' => '12'}, 'app' => 'files'}}} }

          before do
            allow(api).to(receive(:resolve_api_fid).with('5', '/sub').and_return(Aspera::Plugins::Node::NodeFileId.new(api, '12')))
            allow(api).to(receive(:transfer_spec_gen4).and_return(gen4_spec))
            allow(api).to(receive(:read).with('files/12').and_return(entry))
            allow(api).to(receive(:add_tspec_info) { |spec| spec })
            allow(api).to(receive(:create).with('files/sync_setup', anything).and_return({'transfer_specs' => [{'transfer_spec' => {'token' => '<FOLDER_TOKEN>'}}]}))
          end

          # @return [Hash, Array] What the block of the command gives to `Sync::Operations.start`
          def authorize(direction)
            context = Context.new
            context.man_header = false
            context.options = Parser.new('test', [])
            described_class.new(context: context, api: api).send(:sync_gen4_block, '5').call(direction, '/local', '/sub')
          end

          {push: %w[sync_upload /local /top/sub], pull: %w[sync_download /top/sub /local], bidi: %w[sync /top/sub /local]}.each do |direction, (type, source, destination)|
            it "#{direction}: uses the path of the folder, and a token limited to it, with the secret of the access key" do
              spec, remote_dir = authorize(direction)
              expect(remote_dir).to(eq('/top/sub'))
              expect(spec['token']).to(eq('<FOLDER_TOKEN>'))
              expect(spec['remote_host']).to(eq('node.example.com'))
              expect(spec['tags']).to(eq('aspera' => {'node' => {'access_key' => 'ak'}, 'app' => 'files'}))
              expect(api).to(have_received(:create).with('files/sync_setup', {transfer_requests: [{transfer_request: {type: type.to_sym, paths: [{source: source, destination: destination}]}}]}))
            end
          end

          it 'keeps the file ID with a bearer token' do
            gen4_spec['token'] = 'Bearer <TOKEN>'
            expect(authorize(:push)).to(eq(gen4_spec))
            expect(gen4_spec.dig('tags', 'aspera', 'node', 'file_id')).to(eq('12'))
            expect(api).not_to(have_received(:create))
          end

          it 'refuses an entry that is not a folder, or a folder without path' do
            entry['type'] = 'link'
            expect { authorize(:push) }.to(raise_error(BadArgument, /not a folder: sub \(link\)/))
            entry.merge!('type' => 'folder', 'path' => nil)
            expect { authorize(:push) }.to(raise_error(Aspera::Cli::Error, /does not give the path/))
            expect(api).not_to(have_received(:create))
          end
        end

        describe 'telemetry' do
          let(:otel) { instance_double(Rest::Client, create: nil) }

          before { allow(Rest::Client).to(receive(:new).and_return(otel)) }

          it 'sends the number of active transfers once' do
            allow(api).to(receive(:read_with_paging).with('ops/transfers', {active_only: true}).and_return([[{}, {}], nil]))
            allow(Log.log).to(receive(:info))
            execute('telemetry', '@json:{"url":"https://otel.example.com","key":"<API_KEY>","interval":0.0}')
            expect(Rest::Client).to(have_received(:new).with(hash_including(base_url: 'https://otel.example.com/v1')))
            expect(otel).to(have_received(:create).with('metrics', an_object_satisfying { |metrics|
              metrics.dig(:resourceMetrics, 0, :scopeMetrics, 0, :metrics, 0, :gauge, :dataPoints, 0, :asInt).eql?(2)
            }))
          end

          it 'accepts an integer interval, as documented' do
            allow(api).to(receive(:read_with_paging).and_return([[], nil]))
            allow(Log.log).to(receive(:info))
            expect { execute('telemetry', '@json:{"url":"https://otel.example.com","key":"<API_KEY>","interval":0}') }.not_to(raise_error)
          end

          it 'requires key (schema), and a positive interval' do
            expect { execute('telemetry', '@json:{"url":"https://otel.example.com"}') }.to(raise_error(BadArgument, /key/))
            expect { execute('telemetry', '@json:{"url":"https://otel.example.com","key":"<API_KEY>","interval":-1.0}') }.to(raise_error(BadArgument, /positive/))
          end

          # It runs until stopped (default interval), and sends the local host name to the URL it is given
          it 'is refused at security level medium' do
            Security.instance.options = {'level' => 'medium'}
            expect { execute('telemetry', '@json:{"url":"https://otel.example.com","key":"<API_KEY>","interval":0}') }
              .to(raise_error(BadArgument, /command telemetry: disabled by security level medium/))
            expect(Rest::Client).not_to(have_received(:new))
          ensure
            Security.instance.reset
          end
        end

        # e.g. a preset given whole (`@preset:<NAME>`) as the body of a request
        describe 'secret of the configuration in an argument' do
          let(:secret) { SecureRandom.hex(16) }

          before do
            Security.instance.options = {'level' => 'high'}
            Security.instance.add_configured(secret)
            Security.instance.add_configured('https://node.example.com')
            allow(api).to(receive(:create).and_return({'id' => 'k1'}))
          end

          after { Security.instance.reset }

          it 'is not sent to option url of the client' do
            expect { execute('access_keys', 'create', %(@json:{"secret":"#{secret}"}), '--url=https://elsewhere.example.com') }
              .to(raise_error(BadArgument, /argument access_key: secret: a secret of the configuration cannot be sent/))
            expect(api).not_to(have_received(:create))
          end

          it 'is sent to option url of the configuration' do
            execute('access_keys', 'create', %(@json:{"secret":"#{secret}"}), '--url=https://node.example.com')
            expect(api).to(have_received(:create).with('access_keys', {'secret' => secret}))
          end
        end
      end
    end
  end
end
