# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# #203: with `once_only`, a package is marked as downloaded only when its transfer succeeded.

require_relative '../../../cli/runner'
require_relative '../commands'
require_relative '../../../persistency_action_once'
require_relative '../../../transfer/result'
require 'bundler/setup'

module Aspera
  module Plugins
    module Aoc
      RSpec.describe(Commands) do
        # Persistency manager in memory
        let(:store) do
          Class.new do
            def initialize = @h = {}
            def get(id) = @h[id]
            def put(id, value) = @h[id] = value
            def delete(id) = @h.delete(id)
          end.new
        end
        let(:skip_ids) { PersistencyActionOnce.new(manager: store, data: [], id: 'aoc_recv_test') }
        let(:transfer) { double(ts_source_paths: ['.'], destination_folder: '/dest', user_transfer_spec: {}) }
        let(:node_api) { double(transfer_spec_gen4: {}) }
        let(:aoc_api) { double(public_link: nil, read: {'id' => 'p1', 'name' => 'pack', 'node_id' => 'n1', 'contents_file_id' => 'f1'}, node_api_from: node_api) }
        let(:plugin) do
          plugin = described_class.allocate
          allow(plugin).to(receive_messages(
            aoc_api: aoc_api,
            transfer: transfer,
            package_persistency: skip_ids,
            workspace_id_hash: {},
            formatter: double(display_status: nil),
            options: double(get_option: {})
          ))
          plugin
        end

        def receive_package = plugin.send(:action_packages_receive, package_id: 'p1')

        it 'marks the package as downloaded when the transfer succeeded' do
          allow(transfer).to(receive(:start).and_return(Transfer::Result.success))
          receive_package
          expect(skip_ids.data).to(eq(['p1']))
          expect(store.get('aoc_recv_test')).to(eq('["p1"]'))
        end

        it 'does not mark the package when the transfer failed' do
          allow(transfer).to(receive(:start).and_return(Transfer::Result.error(StandardError.new('failed'))))
          expect { receive_package }.to(raise_error(StandardError, 'failed'))
          expect(skip_ids.data).to(be_empty)
          expect(store.get('aoc_recv_test')).to(be_nil)
        end

        it 'does not mark the package when the transfer is interrupted (Ctrl-C)' do
          allow(transfer).to(receive(:start).and_raise(Interrupt))
          expect { receive_package }.to(raise_error(Interrupt))
          expect(skip_ids.data).to(be_empty)
          expect(store.get('aoc_recv_test')).to(be_nil)
        end

        describe 'metadata file of a package' do
          let(:root) { Dir.mktmpdir }
          let(:dest) { File.join(root, 'dest').tap { |dir| FileUtils.mkdir_p(dir) } }
          let(:options) { double(get_option: {inf: true}) }

          before do
            allow(transfer).to(receive_messages(destination_folder: dest, start: Transfer::Result.success))
            allow(plugin).to(receive(:options).and_return(options))
          end

          after do
            Cli::Security.instance.reset
            FileUtils.rm_rf(root)
          end

          it 'is written in the destination folder' do
            plugin.send(:action_packages_receive, package_id: 'p1')
            expect(File.exist?(File.join(dest, 'p1.info.json'))).to(be(true))
          end

          it 'is not written when the transfer failed: the error is the one of the transfer, also if the folder does not exist' do
            allow(transfer).to(receive_messages(destination_folder: File.join(root, 'missing'), start: Transfer::Result.error(StandardError.new('failed'))))
            expect { plugin.send(:action_packages_receive, package_id: 'p1') }.to(raise_error(StandardError, 'failed'))
          end

          it 'is not written at level high, if the destination folder is not in writable_paths' do
            Cli::Security.instance.options = {'level' => 'high'}
            expect { plugin.send(:action_packages_receive, package_id: 'p1') }.to(raise_error(Cli::BadArgument, /writing is refused by security level high: not in security.writable_paths/))
            expect(Dir.children(dest)).to(be_empty)
          end

          it 'is written at level high, if the destination folder is in writable_paths' do
            Cli::Security.instance.options = {'level' => 'high', 'writable_paths' => [dest]}
            plugin.send(:action_packages_receive, package_id: 'p1')
            expect(File.exist?(File.join(dest, 'p1.info.json'))).to(be(true))
          end

          it 'is not written outside of the destination folder, if the id of the package is a path' do
            expect { plugin.send(:action_packages_receive, package_id: '../victim') }.to(raise_error(AssertError, /path traversal/))
            expect(File.exist?(File.join(root, 'victim.info.json'))).to(be(false))
          end
        end
      end
    end
  end
end
