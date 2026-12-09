# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# `workflows export` with dependencies writes a file: the name comes from the server (Content-Disposition), the folder from the client.

require 'spec_helper'
require_relative '../commands'
require_relative '../../../cli/security'
require 'fileutils'
require 'tmpdir'

module Aspera
  module Plugins
    module Orchestrator
      RSpec.describe(Commands) do
        let(:root) { Dir.mktmpdir }
        let(:dest) { File.join(root, 'dest').tap { |dir| FileUtils.mkdir_p(dir) } }
        let(:disposition) { 'attachment; filename="Workflow_1.wkf"' }
        let(:body) { 'package' }
        let(:response) { {'Content-Disposition' => disposition}.tap { |resp| allow(resp).to(receive(:body).and_return(body)) } }
        let(:plugin) do
          plugin = described_class.allocate
          allow(plugin).to(receive_messages(call_ao: response, transfer: double(destination_folder: dest)))
          plugin
        end

        after do
          Cli::Security.instance.reset
          FileUtils.rm_rf(root)
        end

        def export = plugin.send(:action_workflows_export, workflow_id: '1', export: {'dependencies' => true})

        it 'writes the file in the destination folder' do
          expect(export.data).to(eq("Saved to: #{File.join(dest, 'Workflow_1.wkf')}"))
          expect(File.read(File.join(dest, 'Workflow_1.wkf'))).to(eq(body))
        end

        it 'uses a default name if the server gives none' do
          allow(response).to(receive(:[]).with('Content-Disposition').and_return(nil))
          export
          expect(File.exist?(File.join(dest, 'Workflow_1.wkf'))).to(be(true))
        end

        it 'keeps only the base name of the name of the server' do
          allow(response).to(receive(:[]).with('Content-Disposition').and_return('attachment; filename="../../evil.wkf"'))
          export
          expect(File.exist?(File.join(dest, 'evil.wkf'))).to(be(true))
          expect(File.exist?(File.join(root, 'evil.wkf'))).to(be(false))
        end

        ['attachment; filename=..', 'attachment; filename="a/.."', 'attachment; filename=.'].each do |header|
          context "with the header #{header}" do
            let(:disposition) { header }

            it 'refuses a name that is not a plain file name' do
              expect { export }.to(raise_error(AssertError, /Invalid file name/))
              expect(Dir.children(dest)).to(be_empty)
              expect(Dir.children(root)).to(eq(['dest']))
            end
          end
        end

        context 'at level high' do
          before { Cli::Security.instance.options = {'level' => 'high'} }

          it 'refuses a destination folder that is not in writable_paths' do
            expect { export }.to(raise_error(Cli::BadArgument, /writing is refused by security level high: not in security.writable_paths/))
            expect(Dir.children(dest)).to(be_empty)
          end

          it 'writes in a folder of writable_paths' do
            Cli::Security.instance.reset
            Cli::Security.instance.options = {'level' => 'high', 'writable_paths' => [dest]}
            export
            expect(File.exist?(File.join(dest, 'Workflow_1.wkf'))).to(be(true))
          end
        end
      end
    end
  end
end
