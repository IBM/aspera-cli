# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../api'
require 'bundler/setup'

RSpec.describe(Aspera::Plugins::Aoc::Api) do
  describe '.new with auth web' do
    let(:web_args) { {scope: 'user:all', url: 'https://org.ibmaspera.com', auth: :web, redirect_uri: 'http://localhost:12345'} }

    before do
      allow(described_class).to(receive(:link_info).and_return({instance_domain: 'ibmaspera.com', organization: 'org'}))
    end

    it 'refuses the global client' do
      expect { described_class.new(**web_args) }.to(raise_error(Aspera::ParameterError, /API client of the organization/))
    end

    it 'accepts an API client of the organization' do
      expect(described_class.new(client_id: 'c1', **web_args).auth_params[:redirect_uri]).to(eq('http://localhost:12345'))
    end
  end

  describe 'settings of the HTTP sessions' do
    let(:api) do
      described_class.new(
        scope: 'user:all', url: 'https://org.ibmaspera.com', auth: :web, client_id: 'c1', redirect_uri: 'http://localhost:12345',
        session: {tls: {insecure: true}, read_timeout: 12}
      )
    end

    before do
      allow(described_class).to(receive(:link_info).and_return({instance_domain: 'ibmaspera.com', organization: 'org'}))
    end

    # @return [Net::HTTP] Session to the URL, with the settings of a client
    def http_session(url, client)
      uri = URI.parse(url)
      Net::HTTP.new(uri.host, uri.port).tap do |http|
        http.use_ssl = true
        client.params[:session].apply(http)
      end
    end

    it 'are those of the API and of its login, on the server of the API' do
      expect(described_class).to(receive(:link_info).with('https://org.ibmaspera.com', session: {tls: {insecure: true}, read_timeout: 12}))
      expect(api.oauth.api.params[:session]).to(be(api.params[:session]))
      http = http_session(api.base_url, api)
      expect(http.verify_mode).to(eq(OpenSSL::SSL::VERIFY_NONE))
      expect(http.read_timeout).to(eq(12))
    end

    it 'are those of a node, whose certificate is validated' do
      allow(api).to(receive(:read).with('nodes/n1').and_return({'url' => 'https://node.example.com', 'access_key' => 'ak1'}))
      http = http_session('https://node.example.com', api.node_api_from(node_id: 'n1'))
      expect(http.read_timeout).to(eq(12))
      expect(http.verify_mode).not_to(eq(OpenSSL::SSL::VERIFY_NONE))
    end
  end

  describe '#read_with_paging' do
    let(:api) { described_class.allocate }
    let(:queries) { [] }

    # @param pages [Array<Array>] Items of each page, then `nil`
    # @param total [Integer, nil] Total number of items, in a header
    def pages(*pages, total: nil)
      allow(api).to(receive(:read)) do |_path, query, ret:|
        expect(ret).to(eq(:both))
        queries.push(query.dup)
        [pages.shift, {'X-Total-Count' => total&.to_s}.compact]
      end
    end

    # @return [Array(Array, Integer)] Items, total
    def result(query) = api.read_with_paging('users', query)

    it 'reads pages until the total number of items, with the default page size' do
      pages([1, 2], [3], total: 3)
      expect(result({'q' => 'x'})).to(eq([[1, 2, 3], 3]))
      expect(queries).to(eq([1, 2].map { |page| {'q' => 'x', 'per_page' => 1000, 'page' => page} }))
      expect(queries.first.keys).to(eq(%w[q per_page page]))
    end

    it 'starts at the page of the user' do
      pages([5], [], total: 5)
      expect(result({'page' => 3, 'per_page' => 2})).to(eq([[5], 5]))
      expect(queries).to(eq([{'page' => 3, 'per_page' => 2}, {'page' => 4, 'per_page' => 2}]))
    end

    it 'stops at the maximum number of items or pages, not sent to the API' do
      pages([1, 2], [3, 4], total: 10)
      expect(result({'max' => 3})).to(eq([[1, 2, 3], 10]))
      expect(queries.length).to(eq(2))
      expect(queries.first.keys).not_to(include('max'))
      pages([1, 2], [3, 4], total: 10)
      expect(result({'pmax' => 1})).to(eq([[1, 2], 10]))
    end

    it 'accepts an answer without content' do
      pages
      expect(result({})).to(eq([[], nil]))
    end
  end

  describe 'items given by name' do
    let(:created) { [] }
    let(:john) { {'name' => 'John Smith', 'email' => 'john.smith@example.com', 'source_id' => '101', 'source_type' => 'user'} }
    let(:items) do
      {
        'contacts'   => [john, {'name' => 'Sales team', 'source_id' => '7', 'source_type' => 'group'}],
        'dropboxes'  => [{'name' => 'Contracts Legal', 'id' => '5'}],
        'workspaces' => [{'name' => 'Sales Europe', 'id' => '3'}]
      }
    end
    # The search `q` is a "contains" filter on several fields, as AoC
    let(:api) do
      described_class.allocate.tap do |api|
        allow(api).to(receive(:read)) do |path, query, **|
          [items.fetch(path).select { |item| item.values.any? { |value| value.downcase.include?(query['q'].downcase) } }, {}]
        end
        allow(api).to(receive(:create)) do |path, data|
          created.push([path, data])
          {'source_id' => '200', 'source_type' => 'user'}
        end
      end
    end

    describe '#resolve_package_recipients' do
      # @return [Array<Hash>] Recipients for the API
      def resolved(*recipients)
        package = {'workspace_id' => '3', 'recipients' => recipients}
        api.resolve_package_recipients(package, 'recipients', nil)
        package['recipients']
      end

      it 'finds a contact by email and a shared inbox by name, without regard to case' do
        expect(resolved('John.Smith@example.com', 'contracts legal')).to(eq([{'id' => '101', 'type' => 'user'}, {'id' => '5', 'type' => 'dropbox'}]))
        expect(created).to(be_empty)
      end

      it 'creates the external contact when the email is only a part of the one of a contact' do
        expect(resolved('smith@example.com')).to(eq([{'id' => '200', 'type' => 'user'}]))
        expect(created).to(eq([['contacts', {'current_workspace_id' => '3', 'email' => 'smith@example.com', 'package_contact' => true}]]))
      end

      it 'does not create a contact when several ones have this email' do
        items['contacts'].push(john.merge('source_id' => '102'))
        expect { resolved('john.smith@example.com') }.to(raise_error(Aspera::EntityNotFound, /Multiple/))
        expect(created).to(be_empty)
      end

      it 'refuses a part of the name of a shared inbox' do
        expect { resolved('Contracts') }.to(raise_error(Aspera::EntityNotFound, /"Contracts", only partial matches: Contracts Legal/))
      end
    end

    describe '#permissions_set_create_params' do
      # @return [Hash] Permission for the API
      def permission(with)
        api.instance_variable_set(:@cache_user_info, {'id' => '1', 'name' => 'me', 'email' => 'me@example.com'})
        app_info = Aspera::Plugins::Aoc::Api::AppInfo.new(api, nil, {'access_key' => 'ak1', 'name' => 'n1'}, '3', 'ws')
        {'with' => with}.tap { |perm_data| api.permissions_set_create_params(perm_data: perm_data, app_info: app_info) }
      end

      it 'shares with a user, by email or name, or with a group' do
        ['john.smith@example.com', 'john smith'].each { |with| expect(permission(with)).to(include('access_type' => 'user', 'access_id' => '101')) }
        expect(permission('Sales team')).to(include('access_type' => 'group', 'access_id' => '7'))
      end

      it 'refuses a part of the name' do
        expect { permission('smith') }.to(raise_error(Aspera::EntityNotFound, /partial matches: john.smith@example.com \(John Smith\)/))
      end
    end

    describe '#workspace_info' do
      # @param name [String] Option `workspace`
      def workspace(name)
        api.instance_variable_set(:@ws_ids, {name: name})
        allow(api).to(receive_messages(public_link: nil, private_link: nil))
        api.workspace_info
      end

      it 'is found by its exact name' do
        expect(workspace('sales europe')).to(include(id: '3', name: 'Sales Europe'))
      end

      it 'is not another workspace whose name contains the text' do
        expect { workspace('Sales') }.to(raise_error(Aspera::EntityNotFound, /partial matches: Sales Europe/))
      end
    end
  end

  describe '#update_package_metadata_for_api' do
    # @param metadata [Object] Metadata given by the user
    # @return [Object] Metadata for the API
    def converted(metadata)
      package = {'metadata' => metadata}
      described_class.allocate.update_package_metadata_for_api(package)
      package['metadata']
    end

    it 'converts the simplified format' do
      expect(converted({'Project' => 'x', 'Tags' => %w[a b]})).to(eq([{'name' => 'Project', 'values' => ['x']}, {'name' => 'Tags', 'values' => %w[a b]}]))
    end

    it 'keeps the format of the API, or no metadata' do
      native = [{'name' => 'Project', 'values' => ['x']}]
      expect(converted(native)).to(eq(native))
      expect(converted(nil)).to(be_nil)
    end

    it 'refuses another type, with the reason' do
      expect { converted('Project=x') }.to(raise_error(Aspera::ParameterError, 'metadata: must be a Hash or an Array, not String'))
    end
  end

  describe '#node_api_from' do
    let(:auth) { {type: :oauth2, grant_method: :jwt, params: {scope: 'user:all'}} }

    # AoC API with OAuth auth parameters, without server
    let(:aoc) do
      api = Aspera::Plugins::Aoc::Api.allocate
      api.instance_variable_set(:@auth_params, auth)
      allow(api).to(receive(:read).with('nodes/n1').and_return({'url' => 'https://node', 'access_key' => 'ak1'}))
      api
    end

    it 'does not modify auth parameters of AoC API' do
      node_params = aoc.node_api_from(node_id: 'n1', scope: Aspera::Plugins::Node::Api::Scope::ADMIN).auth_params[:params]
      expect(node_params).to(eq({scope: 'node.ak1:admin:all', owner_access: true}))
      expect(auth[:params]).to(eq({scope: 'user:all'}))
      expect(aoc.node_api_from(node_id: 'n1').auth_params[:params]).to(eq({scope: 'node.ak1:user:all'}))
    end
  end
end
