# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands, API client and agent of bundle httpgw: the requests and WebSocket messages sent to the gateway, which is played by the examples.

require 'spec_helper'
require 'aspera/cli/test_kit'
require 'aspera/transfer/spec'
require 'base64'
require 'digest'
require 'json'
require 'net/protocol'
require 'tmpdir'
require 'websocket'
require_relative '../commands'
require_relative '../agent'

RSpec.describe(Aspera::Plugins::Httpgw::Commands) do
  include Aspera::Cli::TestKit

  # A plugin of the gem: no plugin folder to add
  def plugin_folders = []

  # WebSocket side of the gateway: records the messages of the client, and acknowledges them
  class FakeWsGateway
    GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11'
    VERSION = 13

    # Messages received: `[type, data]`, data: parsed JSON of a text frame, bytes of a binary frame
    attr_reader :messages
    # Request of the handshake
    attr_reader :handshake

    # @param protocol [String] `v1` or `v2`
    # @param error    [String, nil] Message sent after the last slice, followed by a `close` frame
    # @param stop_at  [Integer, nil] Number of messages of the client after which the gateway closes the connection, without a `close` frame:
    #   what the gateway does after the last file, and after an error
    # @param last     [String, nil] Message sent just before, instead of the acknowledgment of the last message
    # @param ignore   [Boolean] `true`: no acknowledgment
    # @param status   [String] Status line of the answer to the handshake
    def initialize(protocol: 'v2', error: nil, stop_at: nil, last: nil, ignore: false, status: '101 Switching Protocols')
      @protocol = protocol
      @error = error
      @stop_at = stop_at
      @last = last
      @ignore = ignore
      @status = status
      @messages = []
      @parser = WebSocket::Frame::Incoming::Server.new(version: VERSION)
      @reader, @writer = IO.pipe
      @reader.binmode
      @writer.binmode
      # Same class as the connection: it has its own buffer
      @connection = Net::BufferedIO.new(@reader)
    end

    def write(data)
      return @handshake = data if @handshake.nil?
      raise Errno::EPIPE if @writer.closed?
      @parser << data
      while (frame = @parser.next)
        receive(frame)
      end
      data.bytesize
    end

    def readuntil(_separator)
      key = @handshake[/^Sec-WebSocket-Key: (\S+)/, 1]
      "HTTP/1.1 #{@status}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: #{Digest::SHA1.base64digest("#{key}#{GUID}")}\r\n\r\n"
    end

    def eof? = @connection.eof?

    def read(length) = @connection.read(length)

    def close
      [@reader, @writer].each { |io| io.close unless io.closed? }
    end

    private

    def receive(frame)
      case frame.type
      when :text then receive_text(JSON.parse(frame.data.to_s))
      when :binary
        @messages.push([:binary, frame.data.to_s.b])
        acknowledge('end upload')
      when :close
        # The error of the end of the transfer comes after all the data was sent
        send_frame(JSON.generate({'message' => @error})) unless @error.nil?
        send_frame(nil, type: :close)
        @writer.close
      end
    end

    def receive_text(message)
      @messages.push([:text, message])
      slice = message.key?('slice_upload')
      acknowledge(slice && @protocol.eql?('v2') ? 'end_slice_upload' : 'end upload')
    end

    def acknowledge(signal)
      stop = @messages.length.eql?(@stop_at)
      send_frame(stop && !@last.nil? ? @last : signal) unless @ignore
      @writer.close if stop
    end

    def send_frame(data, type: :text)
      return if @writer.closed?
      @writer.write(WebSocket::Frame::Outgoing::Server.new(data: data, type: type, version: VERSION).to_s)
    end
  end

  let(:url) { 'https://gateway.example.com' }
  let(:root) { "#{url}/aspera/http-gwy" }
  let(:info) { {'version' => '2.3.4', 'download_endpoint' => "#{root}/v1/download", 'endpoints' => ['/v1/upload', '/v2/upload']} }

  # Answer `info` with `body`
  def answer(body, status: 200)
    http_answers { http_response(body, status: status) }
  end

  def sent = http_requests.map { |request| "#{request.operation} #{request.url}" }

  describe 'commands' do
    before { answer(info) }

    it '`info` shows the information of the gateway, at the standard path' do
      expect(ascli('httpgw', 'info', "--url=#{url}").data).to(eq(info))
      expect(sent).to(eq(["GET #{root}/v1/info"]))
    end

    [
      'gateway.example.com',
      'https://gateway.example.com/',
      'https://gateway.example.com/aspera/http-gwy',
      'https://gateway.example.com/aspera/http-gwy/v1'
    ].each do |given|
      it "accepts URL `#{given}`" do
        ascli('httpgw', 'info', "--url=#{given}")
        expect(sent).to(eq(["GET #{root}/v1/info"]))
      end
    end

    it 'refuses a URL without TLS' do
      expect { ascli('httpgw', 'info', '--url=http://gateway.example.com') }.to(raise_error(Aspera::ParameterError, /https/))
      expect(http_requests).to(be_empty)
    end

    it '`health` is ok when the gateway answers' do
      expect(ascli('httpgw', 'health', "--url=#{url}").data.map { |item| item['status'] }).to(eq(['ok']))
    end

    it '`health` is critical on an error of the gateway' do
      answer('down', status: 503)
      expect(ascli('httpgw', 'health', "--url=#{url}").data.map { |item| item['status'] }).to(eq(['critical']))
    end

    it '`info` fails when the path is not found' do
      answer('no', status: 404)
      expect { ascli('httpgw', 'info', "--url=#{url}") }.to(raise_error(Aspera::Rest::CallError, /404|Not Found/))
    end

    ['<html>sign in</html>', {'other' => true}].each do |body|
      it "says that #{body.is_a?(String) ? 'a web page' : 'another answer'} is not the information of a gateway" do
        answer(body)
        expect { ascli('httpgw', 'info', "--url=#{url}") }.to(raise_error(Aspera::Error, /not an HTTP Gateway/i))
      end
    end

    it 'is detected from the information of the gateway' do
      expect(described_class.detect(url)).to(eq({url: root, version: '2.3.4'}))
    end

    it 'is not detected without download endpoint' do
      answer({'endpoints' => []})
      expect(described_class.detect(url)).to(be_nil)
    end
  end

  describe 'download' do
    let(:api) { Aspera::Plugins::Httpgw::Api.new(url: url) }
    let(:folder) { Dir.mktmpdir }

    before do
      http_answers do |request|
        next info if request.path.end_with?('/v1/info')
        next {'url' => "#{root}/v1/download/uuid-1"} if request.operation.eql?('POST')
        http_response('content', headers: {'content-type' => 'application/octet-stream'})
      end
    end

    after { FileUtils.rm_rf(folder) }

    it 'saves a single file with its name' do
      api.download({'paths' => [{'source' => '/remote/report.txt'}], 'destination_root' => folder})
      expect(sent.drop(1)).to(eq(["POST #{root}/v1/download", "GET #{root}/v1/download/uuid-1"]))
      expect(http_requests[1].json['transfer_spec']).to(include('source_root' => '/', 'zip_required' => false, 'download_name' => 'report'))
      expect(File.read(File.join(folder, 'report.txt'))).to(eq('content'))
    end

    it 'saves several files in a zip file, named after the first one' do
      api.download({'paths' => [{'source' => 'a.txt'}, {'source' => 'b.txt'}], 'destination_root' => folder})
      expect(http_requests[1].json['transfer_spec']).to(include('zip_required' => true, 'download_name' => 'a 2 Files'))
      expect(Dir.children(folder)).to(eq(['a 2 Files.zip']))
    end

    # Media type of a file by its extension
    it 'saves a file of type JSON as it is' do
      content = %Q({"a":1}\n{"a":2}\n)
      http_answers do |request|
        next info if request.path.end_with?('/v1/info')
        next {'url' => "#{root}/v1/download/uuid-1"} if request.operation.eql?('POST')
        http_response(content, headers: {'content-type' => 'application/json'})
      end
      api.download({'paths' => [{'source' => '/remote/lines.json'}], 'destination_root' => folder})
      expect(File.read(File.join(folder, 'lines.json'))).to(eq(content))
    end

    it 'saves a folder in a zip file' do
      api.download({'paths' => [{'source' => '/'}], 'destination_root' => folder})
      expect(Dir.children(folder)).to(eq(['http_download.zip']))
    end
  end

  describe 'upload' do
    let(:folder) { Dir.mktmpdir }
    let(:content) { 'abcdefghij' }
    let(:source) { File.join(folder, 'data.bin').tap { |path| File.binwrite(path, content) } }
    let(:events) { [] }

    after do
      @gateway&.close
      FileUtils.rm_rf(folder)
    end

    # @return [Aspera::Plugins::Httpgw::Api] API connected to `@gateway`
    def api_for(gateway, **options)
      @gateway = gateway
      answer(info)
      allow(Aspera::Rest).to(receive(:io_http_session).and_return(gateway))
      api = Aspera::Plugins::Httpgw::Api.new(url: url, upload_chunk_size: 4, notify_cb: ->(event, **args) { events.push([event, args[:info]]) }, **options)
      allow(api).to(receive(:sleep))
      api
    end

    def spec_of(path = source, **paths) = {'token' => 'token-1', 'paths' => [{'source' => path}.merge(paths.transform_keys(&:to_s))]}

    def texts = @gateway.messages.select { |type, _| type.eql?(:text) }.map(&:last)

    def binaries = @gateway.messages.select { |type, _| type.eql?(:binary) }.map(&:last)

    [true, false].each do |synchronous|
      it "sends with protocol v2 the transfer spec, the start of the file, its slices in binary and its end#{', one at a time' if synchronous}" do
        api = api_for(FakeWsGateway.new, synchronous: synchronous)
        api.upload(spec_of)
        expect(@gateway.handshake).to(start_with('GET /aspera/http-gwy/v2/upload HTTP/1.1'))
        expect(texts[0]).to(eq({'transfer_spec' => {'token' => 'token-1', 'paths' => [{'source' => 'data.bin'}]}}))
        slice = {'name' => 'data.bin', 'type' => 'application/octet-stream', 'size' => 10, 'slice' => 0, 'total_slices' => 3, 'fileIndex' => 0}
        expect(texts.drop(1)).to(eq([{'slice_upload' => slice}, {'slice_upload' => slice.merge('slice' => 2)}]))
        expect(binaries).to(eq(%w[abcd efgh ij]))
        expect(events.select { |event, _| event.eql?(:transfer) }.map(&:last).last).to(eq(10))
      end
    end

    it 'sends with protocol v1 each slice in base64' do
      api = api_for(FakeWsGateway.new(protocol: 'v1'), api_version: 'v1')
      api.upload(spec_of)
      expect(@gateway.handshake).to(start_with('GET /aspera/http-gwy/v1/upload HTTP/1.1'))
      expect(binaries).to(be_empty)
      slices = texts.drop(1).map { |message| message['slice_upload'] }
      expect(slices.map { |slice| slice['slice'] }).to(eq([0, 1, 2]))
      expect(slices.map { |slice| Base64.strict_decode64(slice['data']) }.join).to(eq(content))
    end

    it 'uses protocol v1 with a gateway that does not have v2' do
      info['endpoints'] = ['/v1/upload']
      api = api_for(FakeWsGateway.new(protocol: 'v1'))
      api.upload(spec_of)
      expect(@gateway.handshake).to(start_with('GET /aspera/http-gwy/v1/upload HTTP/1.1'))
      expect(binaries).to(be_empty)
    end

    it 'sends the files of a folder, and renames a file to its destination' do
      sub = File.join(folder, 'sub')
      Dir.mkdir(sub)
      File.binwrite(File.join(sub, 'x'), '12')
      api = api_for(FakeWsGateway.new)
      api.upload({'token' => 'token-1', 'paths' => [{'source' => source, 'destination' => 'other.bin'}, {'source' => sub}]})
      expect(texts[0]['transfer_spec']['paths']).to(eq([{'source' => 'other.bin'}, {'source' => 'sub/x'}]))
      expect(binaries.join).to(eq("#{content}12"))
    end

    it 'names the files of a folder from this folder, not with their local path' do
      FileUtils.mkdir_p(File.join(folder, 'sub', 'deep'))
      File.binwrite(File.join(folder, 'sub', 'deep', 'x'), '12')
      api = api_for(FakeWsGateway.new)
      api.upload({'token' => 'token-1', 'paths' => [{'source' => File.join(folder, 'sub', '.')}, {'source' => File.join(folder, 'sub'), 'destination' => 'new'}]})
      expect(texts[0]['transfer_spec']['paths']).to(eq([{'source' => 'sub/deep/x'}, {'source' => 'new/deep/x'}]))
      expect(texts.drop(1).map { |message| message['slice_upload']['name'] }).to(eq(['sub/deep/x'] * 2 + ['new/deep/x'] * 2))
    end

    # The gateway creates a file when it receives its end, after data
    %w[v1 v2].each do |protocol|
      it "sends an empty file with protocol #{protocol}" do
        File.binwrite(source, '')
        api = api_for(FakeWsGateway.new(protocol: protocol), api_version: protocol)
        api.upload(spec_of)
        slices = texts.drop(1).map { |message| message['slice_upload'] }
        expect(slices).to(all(include('name' => 'data.bin', 'size' => 0, 'slice' => 0, 'total_slices' => 1)))
        expect(slices.length).to(eq(protocol.eql?('v1') ? 1 : 2))
        expect(protocol.eql?('v1') ? slices.map { |slice| slice['data'] } : binaries).to(eq(['']))
      end
    end

    # The gateway has one file for each name: it ends after the first one
    it 'refuses two files with the same name, before any connection' do
      sub = File.join(folder, 'sub')
      Dir.mkdir(sub)
      File.binwrite(File.join(sub, 'data.bin'), '12')
      api = api_for(FakeWsGateway.new)
      expect { api.upload({'token' => 'token-1', 'paths' => [{'source' => source}, {'source' => File.join(sub, 'data.bin')}]}) }
        .to(raise_error(Aspera::ParameterError, /same name: data\.bin/))
      expect(@gateway.handshake).to(be_nil)
    end

    it 'fails before any connection on a file that does not exist' do
      api = api_for(FakeWsGateway.new)
      expect { api.upload(spec_of(File.join(folder, 'none'))) }.to(raise_error(/File not found/))
      expect(@gateway.handshake).to(be_nil)
    end

    it 'fails when the gateway refuses the WebSocket' do
      api = api_for(FakeWsGateway.new(status: '403 Forbidden'))
      expect { api.upload(spec_of) }.to(raise_error(Aspera::Rest::CallError, /403 Forbidden/))
    end

    it 'fails with an error that the gateway sends after all the data' do
      api = api_for(FakeWsGateway.new(error: 'destination is full'))
      expect { api.upload(spec_of) }.to(raise_error(Aspera::Transfer::Error, /destination is full/))
    end

    # Messages of the client: transfer spec, start, 3 slices, end
    (1..6).each do |stop_at|
      it "fails with the error of the gateway, that then closes the connection, after message #{stop_at}" do
        api = api_for(FakeWsGateway.new(stop_at: stop_at, last: JSON.generate({'message' => 'invalid remote host'})))
        expect { api.upload(spec_of) }.to(raise_error(Aspera::Transfer::Error, /invalid remote host/))
      end
    end

    it 'succeeds when the gateway closes the connection after the last acknowledgment' do
      [true, false].each do |synchronous|
        api = api_for(FakeWsGateway.new(stop_at: 6), synchronous: synchronous)
        expect { api.upload(spec_of) }.not_to(raise_error)
      end
    end

    it 'fails when the gateway closes the connection before the end' do
      api = api_for(FakeWsGateway.new(stop_at: 3))
      expect { api.upload(spec_of) }.to(raise_error(Aspera::Transfer::Error, /closed the connection: 3 messages acknowledged of/))
    end

    it 'fails when the gateway did not acknowledge the messages' do
      api = api_for(FakeWsGateway.new(ignore: true))
      expect { api.upload(spec_of) }.to(raise_error(Aspera::Transfer::Error, /0 messages acknowledged of 6/))
    end
  end

  describe Aspera::Plugins::Httpgw::Agent do
    let(:agent) { described_class.new(url: url) }
    let(:spec) { {'token' => 'token-1', 'paths' => [{'source' => '/remote/a.txt'}], 'direction' => 'receive', 'destination_root' => Dir.tmpdir} }

    before { answer(info) }

    it 'has no status before a transfer' do
      expect(agent.transfer_status['status']).to(eq('unknown'))
      expect(described_class.transfer_status('any', {})['status']).to(eq('unknown'))
    end

    it 'transfers in a thread: success' do
      api = agent.instance_variable_get(:@gw_api)
      received = nil
      allow(api).to(receive(:download)) { |transfer_spec| received = transfer_spec }
      job = agent.start_transfer(spec)
      expect(agent.wait_for_transfers_completion).to(eq([:success]))
      expect(job).to(eq(agent.last_job_id))
      expect(received).to(include('authentication' => 'token', 'token' => 'token-1'))
      expect(agent.transfer_status).to(eq({'status' => 'completed'}))
    end

    it 'transfers in a thread: failure' do
      http_answers { |request| request.path.end_with?('/v1/info') ? info : http_response({'error' => 'denied'}, status: 401) }
      agent.start_transfer(spec)
      expect(agent.wait_for_transfers_completion).to(match([an_instance_of(Aspera::Rest::CallError)]))
      expect(agent.transfer_status['status']).to(eq('failed'))
    end

    it 'refuses a transfer without token' do
      expect { agent.start_transfer(spec.except('token')) }.to(raise_error(Aspera::ParameterError, /token/))
    end
  end
end
