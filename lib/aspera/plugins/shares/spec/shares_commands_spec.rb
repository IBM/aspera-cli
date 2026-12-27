# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands of plugin shares: the requests sent to Shares, which are answered by the examples.

require 'spec_helper'
require 'aspera/cli/test_kit'
require 'securerandom'
require_relative '../commands'

RSpec.describe(Aspera::Plugins::Shares::Commands) do
  include Aspera::Cli::TestKit

  # A plugin of the gem: no plugin folder to add
  def plugin_folders = []

  let(:url) { 'https://shares.example.com' }
  # Generated: the specs hold no secret
  let(:password) { SecureRandom.hex(8) }
  # Answers by `<METHOD> <path>`, the path without query
  let(:answers) { {} }

  before do
    http_answers do |request|
      key = "#{request.operation} #{request.path}"
      next http_response({'error' => {'user_message' => "no answer for #{key}"}}, status: 404) unless answers.key?(key)
      answer = answers[key]
      answer.nil? ? http_response(nil, status: 204) : answer
    end
  end

  # @return [Aspera::Cli::Result] Result of command `shares <args>`
  def shares(*args) = ascli('shares', *args, "--url=#{url}", '--username=my_user', "--password=#{password}")

  # @return [Array<String>] Method and path of the requests
  def sent = http_requests.map { |request| "#{request.operation} #{request.path}" }

  describe 'user commands' do
    it 'lists the shares of the user, with Basic authentication' do
      answers['GET /api/v1/shares'] = {'shares' => [{'id' => 1, 'name' => 's'}]}
      expect(shares('share', 'list').data).to(eq([{'id' => 1, 'name' => 's'}]))
      expect(http_requests.first.headers['authorization']).to(eq("Basic #{["my_user:#{password}"].pack('m0')}"))
    end

    it 'returns an empty list of shares' do
      answers['GET /api/v1/shares'] = {'shares' => []}
      expect(shares('share', 'list').data).to(eq([]))
    end

    it 'shows the information of the node API' do
      answers['GET /node_api/info'] = {'version' => '1'}
      expect(shares('info').data).to(eq({'version' => '1'}))
    end

    it 'creates an event on a share, found by its name' do
      answers['GET /api/v1/shares'] = {'shares' => [{'id' => 7, 'name' => 'projects'}]}
      answers['POST /api/v1/shares/7/events'] = {}
      expect(shares('share', 'event', 'create', '%name:projects', '@json:{"type":"upload"}').data).to(eq('event created'))
      expect(sent).to(eq(['GET /api/v1/shares', 'POST /api/v1/shares/7/events']))
      expect(http_requests.last.json).to(eq({'type' => 'upload'}))
    end

    it 'browses files with the node API of Shares' do
      answers['POST /node_api/files/browse'] = {'self' => {'path' => '/', 'type' => 'directory'}, 'items' => [{'path' => '/s', 'type' => 'directory'}], 'total_count' => 1, 'item_count' => 1}
      expect(shares('files', 'ls', '/').data.map { |item| item['path'] }).to(eq(['/s']))
      expect(http_requests.first.json).to(include('path' => '/'))
      expect(http_requests.first.headers['authorization']).to(start_with('Basic '))
    end

    {401 => /401|Unauthorized/, 404 => /404|Not Found/}.each do |status, message|
      it "fails on status #{status}" do
        http_answers { http_response({'error' => {'user_message' => 'refused'}}, status: status) }
        expect { shares('share', 'list') }.to(raise_error(Aspera::Rest::CallError, message))
      end
    end
  end

  describe 'health' do
    let(:login_page) { '<html class="aspera-Shares"><a href="/auth/saml">SSO</a> (v1.11.0) Patch level 2</html>' }

    before do
      answers['GET '] = nil
      answers['GET /node_api/ping'] = {}
      http_answers do |request|
        case request.path
        when '', '/' then http_response(login_page, headers: {'content-type' => 'text/html'})
        when '/node_api/ping' then {}
        when '/node_api/info' then http_response({'error' => {'user_message' => 'authentication failed'}}, status: 401)
        when '/health_check' then system
        end
      end
    end

    context 'when all is up' do
      let(:system) { {'valid_license' => true, 'nodes' => [{'id' => 1, 'status' => 'Active'}]} }

      it 'reports version, ping, API, license and nodes' do
        items = shares('health').data
        expect(items.map { |item| item.values_at('component', 'status', 'message') }).to(eq([
          ['version', 'ok', '1.11.0 Patch level 2'],
          ['ping', 'ok', 'ping ok'],
          ['API', 'ok', 'available'],
          ['license', 'ok', 'valid'],
          ['node 1', 'ok', 'Active']
        ]))
      end

      it 'is detected, with its version and SAML' do
        expect(described_class.detect('shares.example.com')).to(eq({version: '1.11.0 Patch level 2', url: url, saml: true}))
      end
    end

    context 'when the license is invalid and a node is down' do
      let(:system) { {'valid_license' => false, 'entitled' => false, 'nodes' => [{'id' => 2, 'status' => 'Unreachable'}]} }

      it 'is critical for them' do
        critical = shares('health').data.select { |item| item['status'].eql?('critical') }
        expect(critical.map { |item| item['component'] }).to(eq(['license', 'node 2']))
      end
    end

    context 'when the server does not answer as Shares' do
      let(:system) { http_response('no', status: 500) }

      it 'is critical, and nothing is detected' do
        http_answers { http_response('other', status: 500) }
        expect(shares('health').data.map { |item| item.values_at('component', 'status') }).to(eq([%w[ping critical], %w[API critical], %w[system critical]]))
        expect(described_class.detect(url)).to(be_nil)
      end
    end
  end

  describe 'admin' do
    it 'shows a node found by its name' do
      answers['GET /api/v1/data/nodes'] = [{'id' => 3, 'name' => 'hsts'}]
      answers['GET /api/v1/data/nodes/3'] = {'id' => 3}
      expect(shares('admin', 'node', 'show', '%name:hsts').data).to(eq({'id' => 3}))
      expect(sent).to(eq(['GET /api/v1/data/nodes', 'GET /api/v1/data/nodes/3']))
    end

    it 'creates, modifies and deletes a share' do
      answers['POST /api/v1/data/shares'] = {'id' => 4}
      answers['PUT /api/v1/data/shares/4'] = {'id' => 4}
      answers['DELETE /api/v1/data/shares/4'] = nil
      shares('admin', 'share', 'create', '@json:{"name":"n","node_id":1,"directory":"d"}')
      shares('admin', 'share', 'modify', '4', '@json:{"name":"m"}')
      shares('admin', 'share', 'delete', '4')
      expect(sent).to(eq(['POST /api/v1/data/shares', 'PUT /api/v1/data/shares/4', 'DELETE /api/v1/data/shares/4']))
      expect(http_requests.map { |request| request.json unless request.body.to_s.empty? }).to(eq([{'name' => 'n', 'node_id' => 1, 'directory' => 'd'}, {'name' => 'm'}, nil]))
    end

    # SAML entries refused, with the error
    invalid_entries = [
      ['{"id":"1"}', /missing mandatory field: name_id/],
      ['{"id":"1","name_id":"n","role":"x"}', /role/]
    ]

    %w[user group].each do |type|
      it "manages the #{type} permissions of a share, identified by the #{type}" do
        permissions = "/api/v1/data/shares/4/#{type}_permissions"
        answers["GET /api/v1/data/#{type}s"] = [{'id' => 8, 'name' => 'x', 'username' => 'bob'}]
        answers["GET #{permissions}"] = [{'id' => 8}]
        answers["PUT #{permissions}/8"] = {'id' => 8}
        answers["DELETE #{permissions}/8"] = nil
        field = type.eql?('user') ? '%username:bob' : '%name:x'
        expect(shares('admin', 'share', "#{type}_permissions", '4', 'list').data).to(eq([{'id' => 8}]))
        shares('admin', 'share', "#{type}_permissions", '4', 'modify', field, '@json:{"browse_permission":true}')
        shares('admin', 'share', "#{type}_permissions", '4', 'delete', '8')
        expect(sent).to(eq(["GET #{permissions}", "GET /api/v1/data/#{type}s", "PUT #{permissions}/8", "DELETE #{permissions}/8"]))
      end

      it "reads and changes the settings of a #{type}" do
        base = "/api/v1/data/#{type}s/5"
        answers["GET #{base}/transfer_settings"] = {'t' => 1}
        answers["DELETE #{base}/transfer_settings"] = nil
        answers["PUT #{base}/app_authorizations"] = {'a' => 1}
        answers["GET #{base}/share_permissions"] = [{'id' => 2}]
        answers["GET #{base}/share_permissions/4"] = {'id' => 4}
        expect(shares('admin', type, 'all', 'transfer_settings', '5', 'show').data).to(eq({'t' => 1}))
        shares('admin', type, 'all', 'transfer_settings', '5', 'delete')
        shares('admin', type, 'all', 'app_authorizations', '5', 'modify', '@json:{"app_login":true}')
        expect(shares('admin', type, 'all', 'share_permissions', '5', 'list').data).to(eq([{'id' => 2}]))
        expect(shares('admin', type, 'all', 'share_permissions', '5', 'show', '4').data).to(eq({'id' => 4}))
        expect(sent).to(eq([
          "GET #{base}/transfer_settings", "DELETE #{base}/transfer_settings", "PUT #{base}/app_authorizations",
          "GET #{base}/share_permissions", "GET #{base}/share_permissions/4"
        ]))
        expect(http_requests[2].json).to(eq({'app_login' => true}))
      end

      it "manages local #{type}s" do
        answers["GET /api/v1/data/local_#{type}s"] = []
        answers["POST /api/v1/data/local_#{type}s"] = {'id' => 1}
        expect(shares('admin', type, 'local', 'list').data).to(eq([]))
        shares('admin', type, 'local', 'create', '@json:{"name":"n","username":"n"}')
        expect(sent).to(eq(["GET /api/v1/data/local_#{type}s", "POST /api/v1/data/local_#{type}s"]))
      end

      it "adds LDAP #{type}s, one request each" do
        answers["POST /api/v1/data/ldap_#{type}s"] = {'id' => 1}
        shares('admin', type, 'ldap', 'add', '@list:,one,two', '--bulk=yes')
        expect(http_requests.map(&:json)).to(eq([{type => 'one'}, {type => 'two'}]))
      end

      it "imports SAML #{type}s with normalized field names" do
        answers["POST /api/v1/data/saml_#{type}s/import"] = {'id' => 1}
        shares('admin', type, 'saml', 'import', '@json:{"ID":"1","Name ID":"n","email":"n@example.com"}')
        expect(http_requests.first.json).to(eq({'id' => '1', 'name_id' => 'n', 'email' => 'n@example.com'}))
      end

      invalid_entries.each do |entry, message|
        it "refuses the SAML #{type} #{entry} without request" do
          expect { shares('admin', type, 'saml', 'import', "@json:#{entry}") }.to(raise_error(Aspera::Cli::BadArgument, message))
          expect(http_requests).to(be_empty)
        end
      end

      it "searches #{type}s in all directories, with the URN encoded in the path" do
        answers["GET /api/v1/#{type}s"] = {'members' => [{'id' => 'u'}]}
        answers["GET /api/v1/#{type}s/urn%3Aa%3D1"] = {'id' => 'u'}
        expect(shares('admin', type, 'search', 'list', '--query=@json:{"q":"bo"}').data).to(eq([{'id' => 'u'}]))
        expect(shares('admin', type, 'search', 'show', 'urn:a=1').data).to(eq({'id' => 'u'}))
        expect(http_requests.first.query).to(include('q' => 'bo'))
      end
    end

    it 'manages the users of a group and of a local group' do
      answers['GET /api/v1/data/groups'] = [{'id' => 6, 'name' => 'g'}]
      answers['GET /api/v1/data/groups/6/users'] = []
      answers['DELETE /api/v1/data/groups/6/users/9'] = nil
      answers['GET /api/v1/data/local_groups/6/local_users'] = []
      answers['PUT /api/v1/data/local_groups/6/local_users/9'] = {'id' => 9}
      shares('admin', 'group', 'all', 'users', '%name:g', 'list')
      shares('admin', 'group', 'all', 'users', '6', 'delete', '9')
      shares('admin', 'group', 'local', 'users', '6', 'list')
      shares('admin', 'group', 'local', 'users', '6', 'modify', '9', '@json:{"first_name":"a"}')
      expect(sent.drop(1)).to(eq([
        'GET /api/v1/data/groups/6/users', 'DELETE /api/v1/data/groups/6/users/9',
        'GET /api/v1/data/local_groups/6/local_users', 'PUT /api/v1/data/local_groups/6/local_users/9'
      ]))
    end

    it 'searches the members of a directory group' do
      answers['GET /api/v1/groups/urn%3Ag/members'] = {'members' => [{'id' => 'm'}]}
      expect(shares('admin', 'group', 'search', 'members', 'urn:g').data).to(eq([{'id' => 'm'}]))
    end

    it 'reads directories, with their URN encoded in the path' do
      answers['GET /api/v1/directories'] = [{'id' => 'urn:d'}]
      answers['GET /api/v1/directories/urn%3Ad'] = {'id' => 'urn:d'}
      answers['GET /api/v1/directories/urn%3Ad/users'] = {'members' => [{'id' => 'u'}]}
      answers['GET /api/v1/directories/urn%3Ad/groups'] = {'members' => [{'id' => 'g'}]}
      expect(shares('admin', 'directory', 'list').data).to(eq([{'id' => 'urn:d'}]))
      expect(shares('admin', 'directory', 'show', 'urn:d').data).to(eq({'id' => 'urn:d'}))
      expect(shares('admin', 'directory', 'users', 'urn:d').data).to(eq([{'id' => 'u'}]))
      expect(shares('admin', 'directory', 'groups', 'urn:d').data).to(eq([{'id' => 'g'}]))
    end

    it 'checks credentials' do
      answers['POST /api/v1/authenticate'] = {'authenticated' => true}
      expect(shares('admin', 'authenticate', '@json:{"username":"u"}').data).to(eq({'authenticated' => true}))
      expect(http_requests.first.json).to(eq({'username' => 'u'}))
    end

    it 'reads and changes the single settings: SMTP server and transfer settings' do
      answers['GET /api/v1/data/smtp_server'] = {'server' => 's'}
      answers['PUT /api/v1/data/smtp_server'] = {'server' => 't'}
      answers['GET /api/v1/data/transfer_settings'] = {'a' => 1}
      answers['PUT /api/v1/data/transfer_settings'] = {'a' => 2}
      expect(shares('admin', 'smtp_server', 'show').data).to(eq({'server' => 's'}))
      shares('admin', 'smtp_server', 'modify', '@json:{"server":"t"}')
      expect(shares('admin', 'transfer_settings', 'show').data).to(eq({'a' => 1}))
      shares('admin', 'transfer_settings', 'modify', '@json:{"a":2}')
      expect(sent).to(eq([
        'GET /api/v1/data/smtp_server', 'PUT /api/v1/data/smtp_server',
        'GET /api/v1/data/transfer_settings', 'PUT /api/v1/data/transfer_settings'
      ]))
    end
  end
end
