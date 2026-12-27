# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Behavior of the public plugin API (`lib/aspera/plugin_api.yaml`): a bundle outside the gem (`spec/fixtures/plugin_api/api_contract`)
# that uses it as an external plugin does, run with `ascli`, against a local REST server.
# The elements and their parameters are checked by `spec/plugin_api_spec.rb`.

require_relative '../lib/aspera/cli/error'
require_relative '../lib/aspera/cli/info'
require 'base64'
require 'json'
require 'open3'
require 'rbconfig'
require 'securerandom'
require 'tmpdir'
require 'webrick'

module Aspera
  module Cli
    RSpec.describe('Public plugin API, used by a bundle outside the gem') do
      # Credentials of the server, generated
      username = 'contract'
      password = SecureRandom.alphanumeric(16)

      before(:all) do
        authorization = "Basic #{Base64.strict_encode64("#{username}:#{password}")}"
        @server = WEBrick::HTTPServer.new(BindAddress: '127.0.0.1', Port: 0, Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
        @server.mount_proc('/items') do |request, response|
          response.content_type = 'application/json'
          unless request['Authorization'].eql?(authorization)
            response.status = 401
            response.body = JSON.generate({'error' => 'unauthorized'})
            next
          end
          response.body =
            case request.request_method
            when 'GET' then JSON.generate([{'name' => request.query['name']}])
            when 'POST' then JSON.generate({'created' => JSON.parse(request.body)['name']})
            else raise "unexpected method: #{request.request_method}"
            end
        end
        @server.mount_proc('/echo') do |request, response|
          response.content_type = 'application/json'
          response.body = JSON.generate({'header' => request['X-Contract'], 'query' => request.query})
        end
        @server.mount_proc('/text') do |_request, response|
          response.content_type = 'text/plain'
          response.body = 'plain text'
        end
        @thread = Thread.new { @server.start }
        @url = "http://127.0.0.1:#{@server.config[:Port]}"
      end

      after(:all) do
        @server.shutdown
        @thread.join
      end

      # Folders of the plugin of the contract, and of its dependency
      let(:plugin_folder) { File.expand_path('fixtures/plugin_api', __dir__) }
      let(:library_folder) { File.expand_path('fixtures/plugin_api_lib', __dir__) }
      let(:source_root) { File.expand_path('..', __dir__) }
      let(:home) { Dir.mktmpdir }

      after { FileUtils.rm_rf(home) }

      # @param args [Array<String>] Arguments of `ascli`, the plugin folders are added
      # @return [Array(String, String, Integer)] Standard output, error output, exit status
      def ascli(*args)
        cmd = [RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Info::CMD_NAME), *args,
          "--plugin.folder=@json:#{JSON.generate([plugin_folder, library_folder])}", '--version-check-days=0']
        output, error, status = Open3.capture3({'ASCLI_HOME' => home}, *cmd)
        [output, error, status.exitstatus]
      end

      # @param args [Array<String>] Arguments of the command of the plugin `api_contract`
      # @return [Object] Result of the command, in JSON, the command having succeeded
      def result(*args)
        output, error, status = ascli('api_contract', *args, '--format=json')
        expect(status).to(eq(ExitCode::SUCCESS), error)
        JSON.parse(output)
      end

      it 'is available, with its version and its requirement on the engine' do
        output, error, status = ascli('config', 'plugins', 'show', 'api_contract', '--format=json')
        expect(status).to(eq(ExitCode::SUCCESS), error)
        expect(JSON.parse(output)).to(include('source' => 'local', 'status' => 'available', 'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => true, 'depends' => %w[api_contract_lib]))
      end

      it 'declares options of each type, with their default, also in an included module' do
        expect(result('values', '--contract-flag=yes', '--contract-list=@list:,a,b', '--contract-count=3')).to(eq({'flag' => true, 'list' => %w[a b], 'count' => 3, 'mixin' => 'mixed'}))
        expect(result('values')).to(eq({'flag' => false, 'list' => [], 'count' => 1, 'mixin' => 'mixed'}))
      end

      it 'warns of a deprecated option with the name and the version of the plugin' do
        _, error, status = ascli('api_contract', 'values', '--contract-old=x')
        expect(status).to(eq(ExitCode::SUCCESS), error)
        expect(error).to(include('Option contract_old is deprecated after api_contract 0.9.0: use --contract-count'))
        output, error, status = ascli('config', 'options', 'api_contract', '--select.option=--contract-old', '--fields=option,deprecated,replacement', '--format=json')
        expect(status).to(eq(ExitCode::SUCCESS), error)
        expect(JSON.parse(output)).to(eq([{'option' => '--contract-old', 'deprecated' => 'api_contract 0.9.0', 'replacement' => 'use --contract-count'}]))
      end

      it 'gives a result of each type' do
        expect(result('result', 'object')).to(eq({'name' => 'one'}))
        expect(result('result', 'list')).to(eq([{'name' => 'one'}, {'name' => 'two'}]))
        expect(result('result', 'values')).to(eq(%w[one two]))
        expect(result('result', 'auto')).to(eq([{'name' => 'one'}]))
        expect(result('result', 'text')).to(eq('some text'))
        expect(result('result', 'status')).to(eq('modified'))
        expect(result('result', 'success')).to(eq('complete'))
        expect(result('result', 'empty')).to(eq([]))
      end

      it 'reports each error with its exit status' do
        {
          'error'      => ['Tool: contract error', ExitCode::ERROR],
          'argument'   => ['Argument: contract argument', ExitCode::USAGE],
          'identifier' => ['Identifier: item with identifier=contract: not found', ExitCode::NOT_FOUND]
        }.each do |kind, (message, code)|
          _, error, status = ascli('api_contract', 'fail', kind)
          expect([error[/ERRR (.*)$/, 1], status]).to(eq([message, code]), kind)
        end
      end

      it 'keeps a value between runs, in the persistency folder' do
        expect(result('kept', 'save', 'kept value')).to(eq('saved'))
        expect(result('kept', 'load')).to(eq('kept value'))
        expect(result('kept', 'delete')).to(eq('deleted'))
        expect(result('kept', 'load')).to(eq([]))
      end

      it 'reads and writes the files that the security level allows' do
        source = File.join(home, 'source.txt')
        copy = File.join(home, 'copy.txt')
        File.write(source, 'content')
        expect(result('copy', source, copy)).to(eq('copied'))
        expect(File.read(copy)).to(eq('content'))
        _, error, status = ascli('api_contract', 'copy', source, copy, "--security=@json:#{JSON.generate({level: 'medium'})}")
        expect(status).to(eq(ExitCode::USAGE), error)
      end

      it 'keeps the session of the plugin between runs, its secrets hidden in the logs and the results, until logout' do
        no_session = ['Argument: No session of plugin api_contract: execute: ascli api_contract login', ExitCode::USAGE]
        _, error, status = ascli('api_contract', 'info')
        expect([error[/ERRR (.*)$/, 1], status]).to(eq(no_session))
        token = SecureRandom.alphanumeric(20)
        expect(result('login', token)).to(start_with('logged in at '))
        output, error, status = ascli('api_contract', 'info', '--format=json')
        expect(status).to(eq(ExitCode::SUCCESS), error)
        expect(JSON.parse(output)).to(include('user' => 'contract', 'saved' => be_a(String)))
        expect(error).to(include('contract token: '))
        expect(output + error).not_to(include(token))
        expect(result('logout')).to(eq('logged out'))
        _, error, status = ascli('api_contract', 'info')
        expect([error[/ERRR (.*)$/, 1], status]).to(eq(no_session))
      end

      it 'calls any path of an API with command api: path with its query, answer as structure or text' do
        expect(result('api', '/echo?name=a%20b&limit=10', "--url=#{@url}")).to(eq({'header' => nil, 'query' => {'name' => 'a b', 'limit' => '10'}}))
        expect(result('api', 'text', "--url=#{@url}")).to(eq('plain text'))
      end

      it 'calls a REST API, with basic authentication, headers and the response' do
        expect(result('rest', "--url=#{@url}", "--username=#{username}", "--password=#{password}"))
          .to(eq({'created' => 'three', 'listed' => 'one', 'header' => 'yes', 'code' => '200'}))
      end

      it 'hides a secret declared by the plugin in the logs and the results' do
        secret = SecureRandom.alphanumeric(16)
        output, error, status = ascli('api_contract', 'secret', secret, '--format=json')
        expect(status).to(eq(ExitCode::SUCCESS), error)
        expect(error).to(include('contract secret: '))
        expect(output + error).not_to(include(secret))
      end

      it 'gives the version of the plugin API, the configuration folder, and the code of a dependency of another plugin folder' do
        expect(result('engine')).to(eq({'plugin_api' => Info::PLUGIN_API_VERSION, 'main_folder' => true, 'dependency' => 'shared code'}))
      end
    end
  end
end
