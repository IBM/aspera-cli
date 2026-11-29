# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Bundle `orchestrator`: commands, workflow checker, schemas.

require 'spec_helper'
require_relative '../../../bundle_registry'
require_relative '../../../cli/plugins/factory'
require_relative '../../../schema/registry'
require_relative '../commands'
require 'net/http'
require 'open3'
require 'rbconfig'

module Aspera
  module Plugins
    module Orchestrator
      RSpec.describe('Bundle orchestrator') do
        let(:source_root) { File.expand_path('../../../../..', __dir__) }
        let(:bundle_folder) { File.expand_path('..', __dir__) }
        let(:registry) { BundleRegistry.instance }

        # The registry scans the plugin folders on first use: this spec also runs alone
        before { registry.extensions(:agent) }

        # @param script [String] Ruby code run in another process: only what it requires is loaded in it
        # @return [Array(String, String, Process::Status)] stdout, stderr, status
        def run_ruby(script)
          Open3.capture3(RbConfig.ruby, '-w', '-I', File.join(source_root, 'lib'), '-e', script)
        end

        describe 'commands' do
          it 'are those of plugin orchestrator, from the bundle' do
            expect(registry.unavailable_reason(:orchestrator)).to(be_nil)
            expect(registry[:orchestrator].depends).to(eq([:xfer]))
            expect(registry[:orchestrator].gems).to(eq([]))
            expect(Cli::Plugins::Factory.instance.describe(:orchestrator)[:path]).to(eq(bundle_folder))
            expect(Cli::Plugins::Factory.instance.plugin_class(:orchestrator)).to(be(Commands))
            expect(Commands.plugin_name).to(eq('orchestrator'))
          end

          it 'load the workflow checker only when a workflow is checked' do
            _stdout, stderr, status = run_ruby("require 'aspera/plugins/orchestrator/commands'\nexit(defined?(Aspera::Plugins::Orchestrator::WorkflowChecker) ? 1 : 0)\n")
            expect(status.success?).to(be(true), stderr)
          end
        end

        describe 'schemas' do
          it 'give the Orchestrator API (downloaded, vendor), no longer in the framework, and the options (owned)' do
            schema = registry.schema(:orchestrator)
            expect(schema).to(have_attributes(bundle: :orchestrator, owned: false))
            expect(schema.file).to(eq(File.join(bundle_folder, 'schemas', 'IBM Aspera Orchestrator API-v1-enhanced.yaml')))
            expect(schema.source['url']).to(end_with('-enhanced.yaml'))
            expect(Schema::Registry::LOCATIONS).not_to(include(:orchestrator))
            expect(registry.schema(:orchestrator_opts)).to(have_attributes(bundle: :orchestrator, file: File.join(bundle_folder, 'schemas/options.yaml'), owned: true))
            expect(File.read(File.join(source_root, 'lib/aspera/cli/options.schema.yaml'))).not_to(include('Orchestrator'))
          end

          it 'are readable by the key of the bundle' do
            expect(Schema::Registry.instance.reader(Schema::Registry.query_params(Commands::API_SCHEMA, 'api/workflows_list')).current).to(be_a(Hash))
            %w[WorkflowStart InitiateParameters WorkflowExport WorkflowImport ImportWithConstraints ReloadPluginSet].each do |name|
              expect(Schema::Registry.instance.reader("orchestrator_opts:components.schemas.Orchestrator#{name}").current).to(include('type'))
            end
          end
        end

        describe 'errors of the API' do
          let(:analyzer) { Rest::ErrorAnalyzer.instance }

          # @param body     [Object]        Answer of the API
          # @param handlers [Array<String>] Error handlers of the client of the API
          # @return [Rest::CallError] Error raised for the answer
          def call_error(body, code: '404', message: 'Not Found', handlers: [Orchestrator::Commands::ERROR_HANDLER])
            req = Net::HTTP::Get.new('/aspera/orchestrator/api/export_workflow/130')
            req['host'] = 'example.com'
            http = instance_double(Net::HTTPResponse, code: code, message: message)
            analyzer.raise_on_error(req, body, http, handlers: handlers)
          rescue Rest::CallError => e
            e
          end

          it 'have a handler registered by the bundle, for the client of the API' do
            expect { analyzer.assert_handlers([Orchestrator::Commands::ERROR_HANDLER]) }.not_to(raise_error)
          end

          it 'are not found in the answers of other APIs' do
            expect(call_error({'error' => {'description' => 'not Orchestrator'}}, code: '200', message: 'OK', handlers: [])).to(be_nil)
          end

          it 'removes the backtrace of a Ruby exception returned by Orchestrator' do
            message = [
              "/opt/aspera/orchestrator/lib/import_exporter.rb:171:in `write': Minitar::Writer::WriteBoundaryOverflow (Minitar::Writer::WriteBoundaryOverflow)",
              "\tfrom /opt/aspera/orchestrator/lib/import_exporter.rb:171:in `block in export'",
              "\tfrom /opt/aspera/orchestrator/app/models/workflow.rb:12:in 'Workflow#export'"
            ].join("\n")
            body = %Q(<?xml version="1.0"?><error time="2026-10-21 07:54:01 UTC" action="export_workflow" id="130">\n#{message}\n</error>)
            error = call_error(body)
            expect(error.message).not_to(include('from /opt'))
            expect(error.message).to(match(/import_exporter.rb:171:in `write': Minitar::Writer::WriteBoundaryOverflow/))
          end

          it 'gives the status of a failed work order and the missing parameters' do
            error = call_error({'work_order' => {'status_details' => 'Missing required parameters'}, 'missing_parameters' => ['name']}, code: '400', message: 'Bad Request')
            expect(error.message.lines.map(&:chomp)).to(include('Missing required parameters', 'missing parameter: name'))
          end

          it 'gives an error of the API, also with code 200 (JSON and XML)' do
            json = {'error' => {'action' => 'workflow_details', 'time' => '2026-11-28 10:00:00', 'id' => '7', 'description' => "Couldn't find Workflow with 'id'=7"}}
            xml = %Q(<?xml version="1.0"?><error time="2026-11-28 10:00:00 UTC" action="workflow_details" id="7">Couldn't find Workflow</error>)
            [json, xml].each do |body|
              error = call_error(body, code: '200', message: 'OK')
              expect(error.message.lines.first.chomp).to(start_with("Couldn't find Workflow"))
              expect(error.message).to(include('action: workflow_details'))
            end
          end

          it 'accepts a work order and an XML document that are not errors, with code 200' do
            [{'work_order' => {'status_details' => 'Complete'}}, %Q(<?xml version="1.0"?><work_order id="7">text</work_order>)].each do |body|
              expect(call_error(body, code: '200', message: 'OK')).to(be_nil)
            end
          end
        end
      end
    end
  end
end
