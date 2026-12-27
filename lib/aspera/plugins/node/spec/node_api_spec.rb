# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Node::Api — `read` is stubbed, no node server needed.

require 'spec_helper'
require_relative '../api'
require 'openssl'
require 'securerandom'

RSpec.describe(Aspera::Plugins::Node::Api) do
  let(:access_key) { 'my_access_key' }
  let(:token) { "Bearer #{SecureRandom.hex(16)}" }
  let(:api) do
    described_class.new(
      base_url: 'https://node.example.com',
      auth:     {type: :none},
      headers:  {described_class::HEADER_X_ASPERA_ACCESS_KEY => access_key, 'Authorization' => token}
    )
  end
  # Logged warnings
  let(:warnings) { [] }

  # Queries received by `read`, see `pages`
  let(:queries) { [] }

  # @param pages [Array<Array(Array, Hash)>] Items and headers of each response of `read`, then an exception
  def pages(*pages)
    allow(api).to(receive(:read)) do |_path, query, **_kwargs|
      queries.push(query.dup)
      raise Aspera::Rest::CallError, 'gone' if pages.empty?
      pages.shift
    end
  end

  # Class level options are restored after each test
  around do |example|
    options = described_class.api_options.dup
    example.run
  ensure
    described_class.instance_variable_set(:@api_options, options)
    described_class.instance_variable_set(:@dynamic_key, nil)
  end

  before { allow(Aspera::Log.log).to(receive(:warn)) { |*args, &block| warnings.push(block ? block.call : args.first) } }

  describe '.decode_bearer_token' do
    let(:private_key) { OpenSSL::PKey::RSA.new(2048) }

    it 'decodes the payload of a bearer token' do
      token = described_class.bearer_token(access_key: access_key, payload: {'user_id' => 'user1'}, private_key: private_key)
      expect(described_class.decode_bearer_token(token)).to(include('user_id' => 'user1', 'scope' => "node.#{access_key}:user:all"))
    end

    it 'refuses a token that decompresses to more than the limit, without decompressing all of it' do
      bomb = Base64.strict_encode64(Zlib::Deflate.deflate("{\"user_id\":\"#{'a' * 100_000_000}\"}", Zlib::BEST_COMPRESSION))
      expect { described_class.decode_bearer_token(bomb) }.to(raise_error(Aspera::ParameterError, /Node bearer token is too large when decompressed/))
    end
  end

  describe '.add_public_key' do
    it 'adds the public key in OpenSSH format when a dynamic key is set' do
      expect(described_class.add_public_key({})).to(eq({}))
      described_class.use_dynamic_key = OpenSSL::PKey::RSA.new(2048).to_pem
      expect(described_class.add_public_key({})).to(match('client_pubkey' => match(%r{\Assh-rsa [A-Za-z0-9+/=]+\z})))
    end

    it 'supports an elliptic curve key' do
      described_class.use_dynamic_key = OpenSSL::PKey::EC.generate('secp521r1').to_pem
      expect(described_class.add_public_key({})['client_pubkey']).to(match(%r{\Aecdsa-sha2-nistp521 [A-Za-z0-9+/=]+\z}))
    end
  end

  describe '.use_dynamic_key=' do
    it 'generates another elliptic curve key each time with auto' do
      keys = Array.new(2) do
        described_class.use_dynamic_key = 'auto'
        described_class.dynamic_public_key
      end
      expect(keys).to(all(start_with('ecdsa-sha2-nistp521 ')))
      expect(keys.uniq.length).to(eq(2))
    end
  end

  describe '.add_private_key' do
    let(:pem) { OpenSSL::PKey::RSA.new(2048).to_pem }

    it 'does not change the transfer spec without dynamic key' do
      expect(described_class.add_private_key({'token' => token})).to(eq('token' => token))
    end

    it 'replaces the public key registered by the node with the private key' do
      described_class.use_dynamic_key = pem
      expect(described_class.add_private_key({'token' => token, 'client_pubkey' => 'ssh-rsa AAAA'})).to(eq('token' => token, 'ssh_private_key' => pem))
    end

    it 'fails if the node did not register the public key' do
      described_class.use_dynamic_key = pem
      expect { described_class.add_private_key({'token' => token}) }.to(raise_error(Aspera::ParameterError, /did not register the public key.*enable_dynamic_ssh_key/))
    end
  end

  describe '#node_id_to_node' do
    let(:app_api) { instance_double('Aspera::Plugins::Aoc::Api') }
    let(:app_info) { Struct.new(:node_info, :api, :workspace_id, :workspace_name).new({'id' => 'n1'}, app_api, 'w1', 'ws') }
    let(:app_node) { described_class.new(base_url: 'https://node.example.com', app_info: app_info) }

    it 'warns without resolver' do
      expect(api.node_id_to_node('n2')).to(be_nil)
      expect(warnings).to(include(/no resolver/))
    end

    it 'returns self for the same node, and asks the application for another node' do
      allow(app_api).to(receive(:node_api_from).and_return(:other_node))
      expect(app_node.node_id_to_node('n1')).to(be(app_node))
      expect(app_node.node_id_to_node('n2')).to(eq(:other_node))
      expect(app_api).to(have_received(:node_api_from).with(node_id: 'n2', workspace_id: 'w1', workspace_name: 'ws'))
    end

    it 'warns when the application fails to resolve the node' do
      allow(app_api).to(receive(:node_api_from).and_raise(Aspera::Rest::CallError, 'forbidden'))
      expect(app_node.node_id_to_node('n2')).to(be_nil)
      expect(warnings).to(include(/Cannot resolve link with node id n2: forbidden/))
    end
  end

  describe '#entry_has_link_information' do
    it 'reads missing target information on the entry' do
      allow(api).to(receive(:read).with('files/l1').and_return({'target_node_id' => 'n2', 'target_id' => 't2'}))
      entry = {'id' => 'l1', 'name' => 'lnk'}
      expect(api.entry_has_link_information(entry)).to(be(true))
      expect(entry).to(include('target_node_id' => 'n2', 'target_id' => 't2'))
    end

    it 'warns if target information is still missing' do
      allow(api).to(receive(:read).with('files/l1').and_return({}))
      expect(api.entry_has_link_information({'id' => 'l1', 'name' => 'lnk'})).to(be(false))
      expect(warnings).to(include('Missing target information for link: lnk'))
    end
  end

  describe '#read_folder_content' do
    it 'iterates with the token of API v4' do
      pages = [[[{'name' => 'a'}], {described_class::HEADER_X_NEXT_ITER_TOKEN => 'tok'}], [[{'name' => 'b'}], {}]]
      queries = []
      allow(api).to(receive(:read)) do |_path, query, **_kwargs|
        queries.push(query.dup)
        pages.shift
      end
      expect(api.read_folder_content('f1').map { |e| e['name'] }).to(eq(%w[a b]))
      expect(queries).to(eq([{'per_page' => 1000}, {'per_page' => 1000, 'iteration_token' => 'tok'}]))
    end

    it 'reads pages of API v3 with per_page' do
      described_class.api_options = {accept_v4: false}
      pages = [[[{'name' => 'a'}], {}], [[], {}]]
      queries = []
      allow(api).to(receive(:read)) do |_path, query, **_kwargs|
        queries.push(query.dup)
        pages.shift
      end
      expect(api.read_folder_content('f1', {'per_page' => 1}).map { |e| e['name'] }).to(eq(%w[a]))
      # First page is 1 (node: start index is (page - 1) * per_page)
      expect(queries.map { |query| query['page'] }).to(eq([1, 2]))
    end

    it 'adds per_page with page only, as API v3 requires both' do
      described_class.api_options = {accept_v4: false}
      queries = []
      allow(api).to(receive(:read)) do |_path, query, **_kwargs|
        queries.push(query.dup)
        [[], {}]
      end
      api.read_folder_content('f1', {'page' => 3})
      expect(queries).to(eq([{'page' => 3, 'per_page' => 1000}]))
    end

    it 'reads pages of API v3 until an empty page when per_page is null' do
      described_class.api_options = {accept_v4: false}
      pages([[{'name' => 'a'}], {}], [[], {}])
      expect(api.read_folder_content('f1', {'per_page' => nil}).length).to(eq(1))
      expect(queries.map { |query| query['page'] }).to(eq([1, 2]))
    end

    it 'reads the page after an empty page with a token' do
      pages([[], {described_class::HEADER_X_NEXT_ITER_TOKEN => 'tok'}], [[{'name' => 'b'}], {described_class::HEADER_X_NEXT_ITER_TOKEN => ''}])
      expect(api.read_folder_content('f1')).to(eq([{'name' => 'b'}]))
    end

    it 'does not modify the query: the next folder starts at its first page' do
      query = {'per_page' => 1}
      pages([[{'name' => 'a'}], {described_class::HEADER_X_NEXT_ITER_TOKEN => 'tok'}], [[], {}], [[{'name' => 'b'}], {}])
      %w[f1 f2].each { |id| api.read_folder_content(id, query) }
      expect(queries.map { |sent| sent['iteration_token'] }).to(eq([nil, 'tok', nil]))
      expect(query).to(eq({'per_page' => 1}))
    end

    it 'keeps the pages already read when a page fails and exception is false' do
      pages([[{'name' => 'a'}], {described_class::HEADER_X_NEXT_ITER_TOKEN => 'tok'}])
      expect(api.read_folder_content('f1', exception: false)).to(eq([{'name' => 'a'}]))
      expect(warnings).to(include('f1: Aspera::Rest::CallError gone'))
    end

    it 'logs instead of raising when exception is false' do
      described_class.api_options = {accept_v4: false}
      allow(api).to(receive(:read).and_raise(Aspera::Rest::CallError, 'denied'))
      expect(api.read_folder_content('f1', {'per_page' => 10}, exception: false, path: '/x')).to(eq([]))
      expect(warnings).to(include('/x: Aspera::Rest::CallError denied'))
    end
  end

  describe '#process_folder_tree' do
    it 'logs entries in error and skips them' do
      allow(api).to(receive(:read_folder_content).and_return([{'error' => {'user_message' => 'access denied'}}, {'error' => 'x'}]))
      allow(Aspera::Log.log).to(receive(:error))
      api.process_folder_tree(method_sym: :unused, state: nil, top_file_id: 'f1')
      expect(Aspera::Log.log).to(have_received(:error).with('access denied').once)
    end
  end

  describe '#resolve_api_fid_paths' do
    it 'transfers the content of a single folder' do
      allow(api).to(receive(:resolve_api_fid).and_return(Aspera::Plugins::Node::NodeFileId.new(api, 'd1')))
      allow(api).to(receive(:read).with('files/d1').and_return({'type' => 'folder'}))
      expect(api.resolve_api_fid_paths('root', [{'source' => 'dir'}])[1]).to(eq([{'source' => '.'}]))
    end
  end

  describe '#transfer_spec_gen4' do
    it 'uses the access key and authorization headers without authentication' do
      allow(api).to(receive(:read).with('info').and_return({'transfer_user' => 'xfer', 'settings' => [{'name' => 'wss_enabled', 'value' => true}]}))
      tspec = api.transfer_spec_gen4('f1', 'send')
      expect(tspec).to(include('token' => token, 'remote_host' => 'node.example.com', 'remote_user' => 'xfer', 'wss_enabled' => true))
      expect(tspec.dig('tags', 'aspera', 'node')).to(eq({'access_key' => access_key, 'file_id' => 'f1'}))
      expect(tspec).not_to(include('ssh_private_key'))
    end

    context 'with a dynamic key' do
      before do
        described_class.use_dynamic_key = 'auto'
        allow(api).to(receive(:read).with('info').and_return({'transfer_user' => 'xfer'}))
      end

      # @param code [String] HTTP code of the answer to the registration
      def refuse(code)
        response = instance_double(Net::HTTPResponse, code: code)
        allow(api).to(receive(:create).and_raise(Aspera::Rest::CallError.new({messages: ['refused'], response: response})))
      end

      it 'registers the public key, and gives the private key only to the transfer' do
        allow(api).to(receive(:create).and_return({}))
        tspec = api.transfer_spec_gen4('f1', 'send')
        expect(api).to(have_received(:create).once.with('public_keys', {public_key: described_class.dynamic_public_key}))
        expect(tspec['ssh_private_key']).to(eq(described_class.dynamic_key.to_pem))
      end

      it 'tells the requirements if the node does not support the registration, or it is disabled' do
        %w[400 404].each do |code|
          refuse(code)
          expect { api.transfer_spec_gen4('f1', 'send') }.to(raise_error(Aspera::ParameterError, /enable_dynamic_ssh_key.*\(refused/m))
        end
      end

      it 'does not change another error' do
        refuse('401')
        expect { api.transfer_spec_gen4('f1', 'send') }.to(raise_error(Aspera::Rest::CallError, /refused/))
      end
    end
  end

  describe '#read_with_paging' do
    def link(token) = {'Link' => "<https://node.example.com/ops/transfers?iteration_token=#{token}>; rel=\"next\""}

    it 'stops at the maximum number of items' do
      allow(api).to(receive(:read).and_return([[1, 2, 3], link('t1')]))
      expect(api.read_with_paging('ops/transfers', {Aspera::Rest::List::MAX_ITEMS => 2}).first).to(eq([1, 2]))
    end

    it 'makes no request when the maximum is 0' do
      pages
      expect(api.read_with_paging('ops/transfers', {'max' => 0}).first).to(eq([]))
      expect(queries).to(be_empty)
    end

    it 'saves the token of the last request' do
      pages([[1], link('t1')], [[2], link('t2')], [[], link('t3')])
      iteration = ['t0']
      expect(api.read_with_paging('ops/transfers', {active_only: true}, iteration: iteration).first).to(eq([1, 2]))
      expect(queries.map { |query| query.transform_keys(&:to_s) }).to(eq(%w[t0 t1 t2].map { |token| {'active_only' => true, 'iteration_token' => token} }))
      expect(iteration).to(eq(['t2']))
    end

    it 'saves the token of the last request also when it stops at the maximum' do
      pages([[1], link('t1')], [[2, 3], link('t2')])
      iteration = []
      expect(api.read_with_paging('ops/transfers', {'max' => 2}, iteration: iteration).first).to(eq([1, 2]))
      expect(iteration).to(eq(['t1']))
    end

    it 'stops when the token does not change' do
      pages([[1], link('t1')], [[2], link('t1')])
      expect(api.read_with_paging('ops/transfers').first).to(eq([1, 2]))
    end

    it 'warns on an invalid URI in the Link header' do
      allow(api).to(receive(:read).and_return([[1], {'Link' => '<https://node .example.com/x?iteration_token=t1>; rel="next"'}]))
      expect(api.read_with_paging('ops/transfers').first).to(eq([1]))
      expect(warnings).to(include(/Invalid URI in Link header/))
    end
  end

  describe '#read_with_pages' do
    it 'reads pages until a partial page' do
      pages = [[[1, 2], {described_class::HEADER_X_TOTAL_COUNT => '3'}], [[3], {}]]
      allow(api).to(receive(:read)) { pages.shift }
      expect(api.read_with_pages('users', {'per_page' => 2}).first).to(eq([1, 2, 3]))
    end

    it 'sends the default page size, and reads until a partial page without total' do
      pages([[1] * 500, {}], [[2], {}])
      expect(api.read_with_pages('permissions', {'inherited' => false}).first.length).to(eq(501))
      expect(queries).to(eq([1, 2].map { |page| {'inherited' => false, 'per_page' => 500, 'page' => page} }))
      expect(queries.first.keys).to(eq(%w[inherited per_page page]))
    end

    it 'raises the error of a page: no partial list, and the spinner is stopped' do
      calls = 0
      allow(api).to(receive(:read)) do
        calls += 1
        raise Aspera::Rest::CallError, 'gone' if calls > 1
        [[1, 2], {}]
      end
      actions = []
      allow(Aspera::Rest::Parameters.instance).to(receive(:spinner_cb).and_return(->(_title = nil, action: :spin) { actions << action }))
      expect { api.read_with_pages('users', {'per_page' => 2}) }.to(raise_error(Aspera::Rest::CallError, 'gone'))
      expect(actions).to(eq(%i[spin spin fail]))
    end
  end
end
