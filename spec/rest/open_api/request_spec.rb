# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../../lib/aspera/rest/open_api'
require 'tmpdir'
require 'webrick'

RSpec.describe(Aspera::Rest::OpenApi::Request) do
  document = Aspera::Rest::OpenApi::Document.new(File.read(File.expand_path('../../fixtures/openapi.yaml', __dir__), encoding: 'UTF-8'))
  let(:error) { Aspera::Rest::OpenApi::Error }

  around { |example| Dir.mktmpdir { |dir| (@dir = dir) && example.run } }

  # @param name    [String] Operation
  # @param values  [Hash]   Name of a parameter in the API, or `[name, location]` → value
  # @param options [Hash]   Options of `Request.new`
  # @return [Aspera::Rest::OpenApi::Request] Request
  define_method(:request) do |name, values = {}, **options|
    operation = document.operation(name)
    list = values.map do |key, value|
      [operation['parameters'].find { |parameter| parameter.values_at('name', 'in').first(Array(key).size).eql?(Array(key)) } || raise("no parameter #{key}"), value]
    end
    described_class.new(operation, list, **options)
  end

  # @return [String] Path of a new file
  def file(content, name = 'a.bin') = File.join(@dir, name).tap { |path| File.binwrite(path, content) }

  it 'gives the arguments of the client, with the styles of the document' do
    expect(request('listItems', {'limit' => 5, 'tags' => %w[a b], 'ids' => [1, 2], 'filter' => {'name' => 'x y'}, 'X-Request-Id' => 'r1'}).arguments).to(eq({
      operation: 'GET',
      subpath:   'items',
      query:     'limit=5&tags=a&tags=b&ids=1%2C2&filter%5Bname%5D=x%20y',
      headers:   {'Accept' => 'application/json, */*;q=0.8', 'X-Request-Id' => 'r1'}
    }))
    styles = request('getStyles', {'point' => {'x' => 1, 'y' => 2}, 'X-Point' => {'x' => 1}, 'X-Json' => %w[a b], 'pipes' => %w[a b], 'spaces' => %w[a b]}).arguments
    expect(styles.slice(:subpath, :query)).to(eq({subpath: 'styles/x%3D1%2Cy%3D2', query: 'pipes=a%7Cb&spaces=a%20b'}))
    expect(styles[:headers]).to(include('X-Point' => 'x,1', 'X-Json' => '["a","b"]'))
    expect(request('listItems').arguments[:query]).to(be_nil)
  end

  it 'escapes a value of the path, and refuses one that changes the path, or no value' do
    expect(request('getItem', {'id' => 'a/b?c {d}'}).arguments[:subpath]).to(eq('items/a%2Fb%3Fc%20%7Bd%7D'))
    ['..', '.', ''].each { |value| expect { request('getItem', {'id' => value}) }.to(raise_error(error, 'parameter id: value not valid in a path')) }
    expect { request('getItem') }.to(raise_error(error, %r{without value: /items/\{id\}}))
  end

  it 'makes each kind of body' do
    body = ->(name, values = {}) { request(name, values).arguments.slice(:body, :content_type).merge(type: request(name, values).arguments[:headers]['Content-Type']) }
    expect(body.call('createItem', {'name' => 'n', 'size' => 1.5, 'value' => nil})).to(eq({body: {'name' => 'n', 'size' => 1.5, 'value' => nil}, content_type: 'application/json', type: 'application/json'}))
    expect(body.call('updateItem', {%w[id path] => '1', %w[id body] => '2'})).to(eq({body: {'id' => '2'}, content_type: 'application/json', type: 'application/merge-patch+json'}))
    # Optional body without value
    expect(request('updateItem', {%w[id path] => '1'}).arguments.keys).to(eq(%i[operation subpath query headers]))
    expect(body.call('postList', {'' => [1, 2]})).to(include(body: [1, 2]))
    expect(body.call('postXml', {'' => '<a/>'})).to(eq({body: '<a/>', content_type: nil, type: 'application/xml'}))
    expect(body.call('postForm', {'pin' => 'a&b', 'tags' => ['x', {'k' => 1}]})).to(eq({body: {'pin' => 'a&b', 'tags' => ['x', '{"k":1}']}, content_type: 'application/x-www-form-urlencoded', type: nil}))
    expect(body.call('putRaw', {'' => file('x')})).to(eq({body: Pathname.new(File.join(@dir, 'a.bin')), content_type: nil, type: 'application/octet-stream'}))
    parts = body.call('upload', {'title' => 'été', 'content' => file('x', 'é.jpg'), 'labels' => ['', 'a'], 'options' => {'a' => 1}})[:body]
    expect(parts.map(&:first)).to(eq(%w[title content labels labels options]))
    expect(parts.map { |part| part[1] }).to(eq(['été'.b, Pathname.new(File.join(@dir, 'é.jpg')), '', 'a', '{"a":1}']))
  end

  it 'replaces a header of the request by the one given, whatever its case' do
    operation = document.operation('putRaw')
    header = {'name' => 'content-type', 'in' => 'header'}
    headers = described_class.new(operation, [[operation['parameters'].first, file('x')], [header, 'audio/wav']]).arguments[:headers]
    expect(headers).to(eq({'Accept' => 'application/json, */*;q=0.8', 'content-type' => 'audio/wav'}))
  end

  it 'names a parameter as the caller wants, without its value' do
    label = ->(parameter) { "input #{parameter['name'].upcase}" }
    expect { request('listItems', {'X-Request-Id' => "secret\nb"}, label: label) }.to(raise_error(error, 'input X-REQUEST-ID: a header has only one line'))
    expect { request('putRaw', {'' => '/none'}) }.to(raise_error(error, 'parameter body: no file /none'))
  end

  describe 'sent to a server' do
    # Code, media type, body and headers of the answer
    let(:answer) { [200, 'application/octet-stream', "\x00\xFF".b] }
    let(:received) { [] }
    let(:client) { Aspera::Rest::Client.new(base_url: "http://127.0.0.1:#{@server.config[:Port]}") }
    let(:target) { File.join(@dir, 'answer.bin') }

    around do |example|
      @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
      @server.mount_proc('/') do |req, res|
        received << [req.request_method, req.unparsed_uri, req['Content-Type'], req.body]
        res.status, res['Content-Type'], res.body = answer
        res['Content-Disposition'] = 'attachment; filename="other.txt"'
      end
      thread = Thread.new { @server.start }
      sleep(0.01) until @server.status.eql?(:Running)
      example.run
    ensure
      @server.shutdown
      thread.join
    end

    it 'sends files, without loading them in memory' do
      request('putRaw', {'' => file("\x00\xFFdata".b)}).call(client)
      expect(received.last).to(eq(['PUT', '/raw', 'application/octet-stream', "\x00\xFFdata".b]))
      request('upload', {'title' => 'T', 'content' => file("\xFF\xD8".b, 'é.jpg')}).call(client)
      expect(received.last.last.b).to(include('name="title"', 'filename="é.jpg"'.b, "\xFF\xD8".b))
    end

    it 'gives the answer, also an error of the API, or a content announced as JSON that is not' do
      answer.replace([200, 'application/json', '{"a": 1}'])
      expect(request('listItems').call(client).first).to(eq({'a' => 1}))
      answer.replace([200, 'application/json', 'OK'])
      expect(request('listItems').call(client).first).to(eq('OK'))
      answer.replace([422, 'application/json', '{"message": "bad"}'])
      data, response = request('listItems').call(client)
      expect([data, response.code]).to(eq([{'message' => 'bad'}, '422']))
    end

    it 'saves the answer in the file asked, whatever its type and the name given by the server' do
      data, response = request('listItems').call(client, save_to: target)
      expect([data, response.code, File.binread(target)]).to(eq([nil, '200', "\x00\xFF".b]))
      answer.replace([200, 'application/json', '{"a": 1}'])
      expect(request('listItems').call(client, save_to: target).first).to(eq({'a' => 1}))
      expect(File.read(target)).to(eq('{"a": 1}'))
      expect(Dir.children(@dir)).to(eq(['answer.bin']))
    end

    it 'does not touch the file when the API refuses the request, or has no content' do
      file('before', 'answer.bin')
      [[500, 'application/octet-stream', 'oops'], [204, 'text/plain', nil]].each do |refusal|
        answer.replace(refusal)
        expect(request('listItems').call(client, save_to: target).last.code.to_i).to(eq(refusal.first))
        expect(Dir.children(@dir).to_h { |name| [name, File.read(File.join(@dir, name))] }).to(eq({'answer.bin' => 'before'}))
      end
    end

    it 'tells an error of a file from an error of the network: the request is sent, or not' do
      hidden = file('x')
      # On Windows, no mode makes a file unreadable
      unless Gem.win_platform?
        File.chmod(0, hidden)
        expect { request('putRaw', {'' => hidden}).call(client) }.to(raise_error(error, /\Afile .*a.bin: not read: Permission denied/))
      end
      allow(Dir).to(receive(:mktmpdir).and_raise(Errno::ENOSPC))
      expect { request('listItems').call(client, save_to: target) }.to(raise_error(error, /\Afile .*answer.bin: No space left/))
      allow(Dir).to(receive(:mktmpdir).and_call_original)
      expect(received).to(be_empty)
      allow(File).to(receive(:rename).and_raise(Errno::ENOSPC))
      expect { request('listItems').call(client, save_to: target) }.to(raise_error(error, /\Aaccepted by the API, but file .*answer.bin is not written: No space left/))
      expect(received.size).to(eq(1))
      expect(Dir.children(@dir)).to(eq(%w[a.bin]))
      allow(client).to(receive(:call).and_raise(Errno::ECONNRESET))
      expect { request('listItems').call(client, save_to: target) }.to(raise_error(Errno::ECONNRESET))
    end

    it 'sends nothing if the file cannot be written' do
      expect { request('listItems').call(client, save_to: File.join(@dir, 'none', 'a')) }.to(raise_error(error, /no such folder/))
      expect { request('listItems').call(client, save_to: @dir) }.to(raise_error(error, /it is a folder/))
      expect(received).to(be_empty)
    end
  end
end
