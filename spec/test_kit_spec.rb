# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Test kit of the public plugin API (`lib/aspera/cli/test_kit.rb`): answers to the HTTP requests and main folder of an example, in this process;
# the specs of a bundle written with it (`spec/fixtures/plugin_api/api_contract/spec`) in another process, as `rake test:plugins` runs them
# (commands of `ascli` in this process would add the plugin folder of the bundle to the registry of the other specs).

require_relative '../lib/aspera/cli/test_kit'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(TestKit) do
      include TestKit

      let(:url) { 'https://api.example.com/api' }
      let(:api) { Rest::Client.new(base_url: url, headers: {'X-Spec' => 'yes'}) }

      describe '#http_answers' do
        it 'answers the requests of Rest::Client: structure as JSON, text, status and headers' do
          http_answers do |request|
            case request.path
            when '/api/items' then [{'name' => request.query['name']}]
            when '/api/text' then 'some text'
            when '/api/missing' then http_response({'error' => 'not found'}, status: 404, headers: {'X-Request-Id' => 'r1'})
            end
          end
          expect(api.read('items', {'name' => 'one'})).to(eq([{'name' => 'one'}]))
          expect(api.call(operation: 'GET', subpath: 'text')).to(eq('some text'))
          data, http = api.call(operation: 'GET', subpath: 'missing', exception: false, ret: :both)
          expect([data, http.code, http.message, http['x-request-id']]).to(eq([{'error' => 'not found'}, '404', 'Not Found', 'r1']))
          expect { api.read('missing') }.to(raise_error(Rest::CallError))
        end

        it 'gives the requests: operation, URL, path, query, headers, body' do
          http_answers { |request| request.body.nil? ? [] : {'received' => request.json} }
          expect(api.create('items', {'name' => 'one'})).to(eq({'received' => {'name' => 'one'}}))
          api.read('items', {'name' => %w[a b]})
          created, listed = http_requests
          expect([created.operation, created.url, created.path, created.query, created.headers.values_at('x-spec', 'content-type'), created.to_s])
            .to(eq(['POST', "#{url}/items", '/api/items', {}, %w[yes application/json], "POST #{url}/items"]))
          expect([listed.operation, listed.query, listed.body]).to(eq(['GET', {'name' => %w[a b]}, nil]))
        end

        it 'saves an answer to a file' do
          http_answers { 'file content' }
          path = File.join(home, 'saved.txt')
          api.call(operation: 'GET', subpath: 'file', save_to: path)
          expect(File.read(path)).to(eq('file content'))
        end

        it 'fails on a request without answer, also when the code rescues StandardError' do
          expect { api.read('items') }.to(raise_error(TestKit::UnexpectedRequest, "No answer of http_answers to: GET #{url}/items"))
          http_answers { |request| {} if request.path.eql?('/api/known') }
          expect do
            api.read('other')
          rescue StandardError
            nil
          end.to(raise_error(TestKit::UnexpectedRequest))
          expect(http_requests.map(&:path)).to(eq(%w[/api/items /api/other]))
          expect { http_answers }.to(raise_error(ArgumentError))
        end
      end

      describe '#home', order: :defined do
        folders = []

        it 'is a temporary main folder for the example, with the sessions of plugins' do
          folders.push(home)
          expect(File.directory?(home)).to(be(true))
          session_store('spec_plugin').save({'user' => 'spec'})
          expect(SessionStore.new(persistency: Bootstrapper.persistency(home), plugin: 'spec_plugin').load).to(include('user' => 'spec'))
        end

        it 'is deleted after the example' do
          skip('run with the previous example') if folders.empty?
          expect(File.exist?(folders.first)).to(be(false))
          expect(home).not_to(eq(folders.first))
        end
      end

      describe '#bundle_folder' do
        it 'is the folder with a manifest above the spec, else an error' do
          expect { bundle_folder }.to(raise_error(Cli::Error, /No plugin.yaml above .*test_kit_spec.rb: define method bundle_folder/))
        end
      end

      describe 'specs of a bundle written with the kit' do
        it 'run as rake test:plugins does: rspec, the library of the gem, without the options of the specs of the gem' do
          Dir.mktmpdir do |folder|
            report = File.join(folder, 'report.json')
            _, error, status = Open3.capture3(RbConfig.ruby, "-I#{File.expand_path('../lib', __dir__)}", Gem.bin_path('rspec-core', 'rspec'),
              '--options', File::NULL, '--format', 'json', '--out', report, File.expand_path('fixtures/plugin_api/api_contract/spec', __dir__))
            expect(status.success?).to(be(true), error)
            expect(JSON.parse(File.read(report))['summary']).to(include('example_count' => 7, 'failure_count' => 0, 'errors_outside_of_examples_count' => 0))
          end
        end
      end
    end
  end
end
