# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests for Api: transfer_status, info, transfer_cancel (async re-query interface), create_client;
# and the entry points of the agent that delegate to it.
# The gRPC stub is doubled: no daemon required. Requires the optional gem grpc.

require 'bundler/setup'
begin
  require_relative '../api'
  require_relative '../agent'
rescue LoadError => e
  warn("Skipping transferd Api specs: #{e.message}")
  return
end

RSpec.describe(Aspera::Plugins::Transferd::Api) do
  let(:api) { Transferd::Api }
  let(:stub) { instance_double(Transferd::Api::TransferService::Stub) }
  let(:params) { {'url' => '127.0.0.1:55002'} }

  before do
    allow(Transferd::Api::TransferService::Stub).to(receive(:new).with('127.0.0.1:55002', :this_channel_is_insecure).and_return(stub))
  end

  # @param status [Symbol] Status of the daemon
  # @param info   [Hash]   Fields of TransferInfo
  # @param error  [Hash, nil] Fields of Error
  # @return [Transferd::Api::QueryTransferResponse] Response of QueryTransfer
  def query_response(status, info = {}, error: nil)
    api::QueryTransferResponse.new(
      transferId:   'tid',
      status:       status,
      transferInfo: info.empty? ? nil : api::TransferInfo.new(**info),
      error:        error && api::Error.new(**error)
    )
  end

  describe '.transfer_status' do
    it 'queries with QueryTransfer and a deadline' do
      expect(stub).to(receive(:query_transfer)) do |request, deadline:|
        expect(request.transferId).to(eq('tid'))
        expect(deadline).to(be_within(2).of(Time.now + 10))
        query_response(:RUNNING, {bytesTransferred: 1024, bytesWritten: 3072, filesCompleted: 1, averageRateKbps: 900, targetRateKbps: 10_000, elapsedUsec: 2_500_000})
      end
      result = described_class.transfer_status('tid', params)
      expect(result).to(include(
        'status' => 'running', 'state' => 'running', 'bytes_transferred' => 1024, 'bytes_written' => 3072, 'files_completed' => 1,
        'rate_kbps' => 900, 'target_rate_kbps' => 10_000, 'elapsed_sec' => 2.5
      ))
      expect(result).not_to(include('ended_at', 'error'))
    end

    it 'gives queued and paused transfers as running, with the state of the daemon' do
      allow(stub).to(receive(:query_transfer).and_return(query_response(:QUEUED)))
      expect(described_class.transfer_status('tid', params)).to(eq('status' => 'running', 'state' => 'queued', 'bytes_transferred' => 0))
    end

    it 'gives completed with its end time (milliseconds or microseconds since epoch)' do
      ended = Time.utc(2026, 11, 10, 12, 0, 0)
      allow(stub).to(receive(:query_transfer).and_return(query_response(:COMPLETED, {bytesTransferred: 4096, endTimeUsec: (ended.to_f * 1000).to_i})))
      expect(described_class.transfer_status('tid', params)).to(include('status' => 'completed', 'bytes_transferred' => 4096, 'ended_at' => ended.iso8601))
      allow(stub).to(receive(:query_transfer).and_return(query_response(:COMPLETED, {bytesTransferred: 4096, endTimeUsec: (ended.to_f * 1_000_000).to_i})))
      expect(described_class.transfer_status('tid', params)).to(include('ended_at' => ended.iso8601))
    end

    it 'gives failed with the error of the transfer' do
      allow(stub).to(receive(:query_transfer).and_return(query_response(:FAILED, {errorCode: '44', errorDescription: " \n Failed to open TCP connection for SSH"})))
      result = described_class.transfer_status('tid', params)
      expect(result).to(include('status' => 'failed', 'error_code' => '44', 'error' => 'Failed to open TCP connection for SSH'))
      expect(result['ended_at']).not_to(be_nil)
    end

    it 'gives cancelled' do
      allow(stub).to(receive(:query_transfer).and_return(query_response(:CANCELED, {bytesTransferred: 10})))
      expect(described_class.transfer_status('tid', params)).to(include('status' => 'cancelled', 'bytes_transferred' => 10))
    end

    it 'gives unknown for a transfer that the daemon does not know' do
      allow(stub).to(receive(:query_transfer).and_return(query_response(:UNKNOWN_STATUS, error: {code: 404, description: 'transfer id=tid not found'})))
      expect(described_class.transfer_status('tid', params)).to(eq('status' => 'unknown', 'bytes_transferred' => 0, 'error' => 'transfer id=tid not found'))
    end

    it 'gives unknown when the daemon cannot be reached' do
      allow(stub).to(receive(:query_transfer).and_raise(GRPC::Unavailable.new('failed to connect to all addresses')))
      expect(described_class.transfer_status('tid', params)).to(include('status' => 'unknown', 'error' => a_string_starting_with('Unavailable: failed to connect')))
    end

    it 'uses the timeout of the parameters' do
      expect(stub).to(receive(:query_transfer)) do |_request, deadline:|
        expect(deadline).to(be_within(1).of(Time.now + 2))
        query_response(:RUNNING)
      end
      described_class.transfer_status('tid', params.merge('timeout' => 2))
    end
  end

  describe '.info' do
    it 'gives the information of the daemon, with a deadline' do
      expect(stub).to(receive(:get_info)) do |_request, deadline:|
        expect(deadline).to(be_a(Time))
        api::InstanceInfoResponse.new(apiVersion: 'v1', info: api::InstanceInfo.new(managementPort: 55_001))
      end
      expect(described_class.info(params)).to(include('apiVersion' => 'v1', 'info' => include('managementPort' => 55_001)))
    end

    it 'raises the error of the daemon' do
      allow(stub).to(receive(:get_info).and_return(api::InstanceInfoResponse.new(error: api::Error.new(code: 500, description: 'broken'))))
      expect { described_class.info(params) }.to(raise_error(Aspera::Transfer::Error, 'broken'))
    end

    it 'raises an error when the daemon cannot be reached' do
      allow(stub).to(receive(:get_info).and_raise(GRPC::Unavailable.new('failed to connect to all addresses')))
      expect { described_class.info(params) }.to(raise_error(Aspera::Transfer::Error, /Unavailable: failed to connect/))
    end
  end

  describe '.transfer_cancel' do
    it 'stops the transfer' do
      expect(stub).to(receive(:stop_transfer)) do |request, deadline:|
        expect(request.transferId.to_a).to(eq(['tid']))
        expect(deadline).to(be_a(Time))
        api::StopTransferResponse.new(stopResult: [api::StopInfo.new(transferId: 'tid', stopped: true)])
      end
      expect(described_class.transfer_cancel('tid', params)).to(be(true))
    end

    it 'raises the error of the daemon when not stopped' do
      allow(stub).to(receive(:stop_transfer).and_return(
        api::StopTransferResponse.new(stopResult: [api::StopInfo.new(transferId: 'tid', stopped: false, error: api::Error.new(code: 417, description: 'transfer id=tid not found'))])
      ))
      expect { described_class.transfer_cancel('tid', params) }.to(raise_error(Aspera::Transfer::Error, 'transfer id=tid not found'))
    end
  end

  describe '.endpoint' do
    it 'gives the address 127.0.0.1 to an endpoint without address' do
      expect(described_class.endpoint(':55002')).to(eq('127.0.0.1:55002'))
    end

    it 'keeps an endpoint with an address' do
      expect(described_class.endpoint('127.0.0.1:55002')).to(eq('127.0.0.1:55002'))
      expect(described_class.endpoint('localhost:55002')).to(eq('localhost:55002'))
      expect(described_class.endpoint('[::1]:55002')).to(eq('[::1]:55002'))
    end
  end

  describe 'endpoint without address' do
    let(:params) { {'url' => ':55002'} }

    it 'is used with address 127.0.0.1 by transfer_status, info and transfer_cancel' do
      allow(stub).to(receive_messages(
        query_transfer: query_response(:QUEUED),
        get_info:       api::InstanceInfoResponse.new(apiVersion: 'v1'),
        stop_transfer:  api::StopTransferResponse.new(stopResult: [api::StopInfo.new(transferId: 'tid', stopped: true)])
      ))
      expect(described_class.transfer_status('tid', params)).to(include('status' => 'running'))
      expect(described_class.info(params)).to(include('apiVersion' => 'v1'))
      expect(described_class.transfer_cancel('tid', params)).to(be(true))
      expect(Transferd::Api::TransferService::Stub).to(have_received(:new).with('127.0.0.1:55002', :this_channel_is_insecure).exactly(3).times)
    end
  end

  describe '.create_client' do
    let(:ca_file) { File.join(Dir.mktmpdir('transferd_ca'), 'ca.pem') }

    before { File.write(ca_file, 'certificate') }

    after { FileUtils.rm_rf(File.dirname(ca_file)) }

    it 'has no credentials by default' do
      expect(Transferd::Api::TransferService::Stub).to(receive(:new).with('h:1', :this_channel_is_insecure).and_return(stub))
      expect(described_class.create_client('h:1')).to(be(stub))
    end

    it 'sends the API key in the metadata of each type of call' do
      interceptor = nil
      expect(Transferd::Api::TransferService::Stub).to(receive(:new)) do |url, credentials, interceptors:|
        expect([url, credentials]).to(eq(['h:1', :this_channel_is_insecure]))
        interceptor = interceptors.first
        stub
      end
      described_class.create_client('h:1', api_key: '<API_KEY>')
      expect(interceptor).to(be_a(GRPC::ClientInterceptor))
      %i[request_response client_streamer server_streamer bidi_streamer].each do |rpc_type|
        metadata = {'other' => 'value'}
        expect(interceptor.public_send(rpc_type, metadata: metadata) { :called }).to(eq(:called))
        expect(metadata).to(eq('other' => 'value', 'api_key' => '<API_KEY>'))
      end
    end

    it 'reads the certificate authority of the daemon' do
      credentials = instance_double(GRPC::Core::ChannelCredentials)
      expect(GRPC::Core::ChannelCredentials).to(receive(:new).with('certificate').and_return(credentials))
      expect(Transferd::Api::TransferService::Stub).to(receive(:new).with('h:1', credentials).and_return(stub))
      described_class.create_client('h:1', ca_file: ca_file)
    end

    it 'is used by transfer_status with the parameters of the agent' do
      credentials = instance_double(GRPC::Core::ChannelCredentials)
      allow(GRPC::Core::ChannelCredentials).to(receive(:new).and_return(credentials))
      expect(Transferd::Api::TransferService::Stub).to(receive(:new).with('h:1', credentials, interceptors: [an_instance_of(described_class::ApiKeyInterceptor)]).and_return(stub))
      allow(stub).to(receive(:query_transfer).and_return(query_response(:RUNNING)))
      described_class.transfer_status('tid', {'url' => 'h:1', 'api_key' => '<API_KEY>', 'ca_file' => ca_file})
    end

    # Connected at the address checked (DNS rebinding): the name stays the authority, and the name checked in the certificate
    it 'connects to the address given, with the name of the URL' do
      credentials = instance_double(GRPC::Core::ChannelCredentials)
      allow(GRPC::Core::ChannelCredentials).to(receive(:new).and_return(credentials))
      expect(Transferd::Api::TransferService::Stub).to(receive(:new).with('192.0.2.10:1', :this_channel_is_insecure, channel_args: {'grpc.default_authority' => 'h:1'}).and_return(stub))
      described_class.create_client('h:1', address: '192.0.2.10:1')
      expect(Transferd::Api::TransferService::Stub).to(receive(:new)
        .with('192.0.2.10:1', credentials, channel_args: {'grpc.default_authority' => 'h:1', 'grpc.ssl_target_name_override' => 'h'}).and_return(stub))
      described_class.create_client('h:1', ca_file: ca_file, address: '192.0.2.10:1')
    end
  end
end

RSpec.describe(Aspera::Plugins::Transferd::Agent) do
  let(:api) { Transferd::Api }
  let(:stub) { instance_double(Transferd::Api::TransferService::Stub) }
  let(:params) { {'url' => '127.0.0.1:55002'} }

  before do
    allow(Transferd::Api::TransferService::Stub).to(receive(:new).with('127.0.0.1:55002', :this_channel_is_insecure).and_return(stub))
  end

  it 'gives the status of a transfer with Api' do
    allow(stub).to(receive(:query_transfer).and_return(api::QueryTransferResponse.new(transferId: 'tid', status: :QUEUED)))
    expect(described_class.transfer_status('tid', params)).to(eq('status' => 'running', 'state' => 'queued', 'bytes_transferred' => 0))
  end

  describe '#wait_for_completion' do
    # @param response [Hash] Fields of the response of the daemon
    # @return [Aspera::Transfer::Result] Result of the transfer
    def result_for(**response)
      allow(stub).to(receive(:monitor_transfers)) { |_request, &block| block.call(api::TransferResponse.new(transferId: 'tid', **response)) }
      agent = described_class.allocate
      agent.instance_variable_set(:@transfer_client, stub)
      agent.instance_variable_set(:@transfer_id, 'tid')
      agent.wait_for_completion
    end

    it 'gives success when the transfer is completed' do
      expect(result_for(status: :COMPLETED)).to(be_a(Aspera::Transfer::Result::Success))
    end

    it 'gives an error result when the transfer fails' do
      result = result_for(status: :FAILED, message: '{"Description":"No such file"}')
      expect(result).to(be_a(Aspera::Transfer::Result::Error))
      expect(result.exception).to(be_a(Aspera::Transfer::Error).and(have_attributes(message: 'No such file')))
    end

    it 'gives the reason of the transfer when the last event has none, else the status' do
      expect(result_for(status: :FAILED, message: '{"Type":"DONE"}', transferInfo: {errorCode: '19', errorDescription: " \n refused on one"}).exception.message).to(eq('refused on one'))
      expect(result_for(status: :FAILED, message: '{}').exception.message).to(eq('transfer failed'))
      expect(result_for(status: :CANCELED, message: '{}').exception.message).to(eq('transfer canceled'))
    end

    it 'gives an error result when the daemon ends the stream before the end of the transfer' do
      expect(result_for(status: :RUNNING, transferInfo: {bytesTransferred: 1}).exception.message).to(include('stopped sending'))
    end
  end

  describe '#start_transfer' do
    let(:sent) { [] }

    # @param daemon [Object, nil] Daemon started by the agent
    def start(daemon)
      allow(stub).to(receive(:start_transfer).and_return(api::StartTransferResponse.new(transferId: 'tid')))
      Aspera::Rest::Parameters.instance.egress_cb = ->(**parts) { sent.push(parts) }
      agent = described_class.allocate
      {transfer_client: stub, spec_parameters: {}, url: ':55002', daemon: daemon}.each { |name, value| agent.instance_variable_set(:"@#{name}", value) }
      agent.start_transfer({'token' => 'token1'})
    end

    it 'gives the transfer spec, and the URL of the parameters, to the callback before it is sent to a daemon' do
      start(nil)
      expect(sent).to(eq([{url: ':55002', body: {'token' => 'token1'}}]))
    end

    it 'does not for a daemon started by the agent' do
      start(Object.new)
      expect(sent).to(be_empty)
    end
  end

  describe 'parameter timeout' do
    # Time limits of the calls: connection, then start of the transfer
    let(:limits) { [] }

    before do
      allow(Transferd::Api::TransferService::Stub).to(receive(:new).with('127.0.0.1:55002', :this_channel_is_insecure).and_return(stub))
      allow(stub).to(receive(:get_info)) { |_request, deadline:| limits.push(deadline) && api::InstanceInfoResponse.new(apiVersion: 'v1') }
      allow(stub).to(receive(:start_transfer)) { |_request, deadline:| limits.push(deadline) && api::StartTransferResponse.new(transferId: 'tid') }
    end

    it 'limits the connection to an existing daemon, and the start of a transfer' do
      described_class.new(url: ':55002', start: false, stop: false, timeout: 30).start_transfer({})
      expect(limits).to(match([be_within(2).of(Time.now + 30), be_within(2).of(Time.now + 30)]))
    end

    it 'has no limit by default' do
      described_class.new(url: ':55002', start: false, stop: false).start_transfer({})
      expect(limits).to(eq([nil, nil]))
    end

    it 'gives the error of a daemon that does not answer in time, and does not start another one' do
      allow(stub).to(receive(:get_info).and_raise(GRPC::DeadlineExceeded))
      expect(Aspera::Plugins::Transferd::Product).not_to(receive(:new))
      expect { described_class.new(url: ':55002', timeout: 30) }.to(raise_error(GRPC::DeadlineExceeded))
    end
  end

  it 'does not give the transfer spec, with its secrets, in the error when the daemon refuses it' do
    allow(stub).to(receive(:start_transfer)) do |request|
      api::StartTransferResponse.new(status: :FAILED, error: api::Error.new(description: %Q('#{request.transferSpec}': version: (1), error: (["should have paths field"]))))
    end
    agent = described_class.allocate
    {transfer_client: stub, spec_parameters: {}, url: ':55002', daemon: Object.new}.each { |name, value| agent.instance_variable_set(:"@#{name}", value) }
    expect { agent.start_transfer({'token' => %Q(a"b'}': c)}) }.to(raise_error(Aspera::Transfer::Error, 'version: (1), error: (["should have paths field"])'))
  end

  it 'stops a transfer with Api' do
    allow(stub).to(receive(:stop_transfer).and_return(api::StopTransferResponse.new(stopResult: [api::StopInfo.new(transferId: 'tid', stopped: true)])))
    expect(described_class.transfer_cancel('tid', params)).to(be(true))
  end

  it 'is not supported by the base agent' do
    expect(Aspera::Agent::Base.transfer_cancel('tid', params)).to(be_nil)
  end

  describe '#client' do
    it 'builds the facade once' do
      agent = Aspera::Plugins::Transferd::Agent.allocate
      agent.instance_variable_set(:@transfer_client, instance_double(Transferd::Api::TransferService::Stub))
      expect(agent.client).to(be_a(Aspera::Plugins::Transferd::Client))
      expect(agent.client).to(be(agent.client))
    end
  end

  describe '.required_security_level' do
    let(:agent_class) { Aspera::Plugins::Transferd::Agent }

    before do
      allow(Addrinfo).to(receive(:getaddrinfo).and_call_original)
      # Names resolved without DNS: a remote host (TEST-NET address, never one of this host), and a name that does not resolve
      allow(Addrinfo).to(receive(:getaddrinfo).with('daemon.example.com', nil, nil, :STREAM).and_return([Addrinfo.tcp('192.0.2.10', 0)]))
      allow(Addrinfo).to(receive(:getaddrinfo).with('unknown.example.com', nil, nil, :STREAM).and_raise(SocketError, 'getaddrinfo: nodename nor servname provided'))
    end

    # Addresses kept for the agent created next in the thread (none here)
    after { agent_class.checked_addresses('') }

    # A daemon on a remote host is provided and controlled by the user: allowed at any level (`nil`)
    it 'is any level for a daemon on a remote host' do
      ['daemon.example.com:55002', '192.0.2.10:55002', '[2001:db8::1]:55002'].each do |url|
        expect(agent_class.required_security_level(url: url)).to(be_nil)
      end
    end

    # A daemon started here, or attached to on the local host, runs on the local host: refused at `high` (`:medium`)
    it 'is medium for a local daemon (default, loopback, wildcard)' do
      [nil, ':0', ':55002', '127.0.0.1:55002', 'localhost:55002', '::1:55002', '0.0.0.0:55002'].each do |url|
        expect(agent_class.required_security_level(url: url)).to(eq(:medium))
      end
    end

    # Local by address, not by name: these were taken as remote (any level), and a daemon was started there
    it 'is medium for other forms of a local address' do
      ['localhost.:55002', 'LOCALHOST:55002', '127.0.0.2:55002', '127.1:55002', '0:55002', '[::1]:55002', '[::]:55002',
       '[::ffff:127.0.0.1]:55002', '::ffff:127.0.0.1:55002', '[::ffff:0.0.0.0]:55002'].each do |url|
        expect(agent_class.required_security_level(url: url)).to(eq(:medium), url)
      end
    end

    it 'is medium for an address of a local interface' do
      Socket.ip_address_list.map { |addr| addr.ip_address.sub(/%.*\z/, '') }.each do |ip|
        url = ip.include?(':') ? "[#{ip}]:55002" : "#{ip}:55002"
        expect(agent_class.required_security_level(url: url)).to(eq(:medium), url)
      end
    end

    # Not known to be remote
    it 'is medium for a host that does not resolve' do
      expect(agent_class.required_security_level(url: 'unknown.example.com:55002')).to(eq(:medium))
    end
  end

  describe '.transfer_spec_url' do
    # A daemon started here on a random port does not receive the transfer spec as a server of the parameters
    it 'is none for a daemon started here (default, port zero)' do
      [nil, ':0'].each do |url|
        expect(Aspera::Plugins::Transferd::Agent.transfer_spec_url(url: url)).to(be_nil)
      end
    end

    # At another address, a daemon that already listens there is used
    it 'is the address of the daemon otherwise' do
      ['daemon.example.com:55002', ':55002', '127.0.0.1:55002'].each do |url|
        expect(Aspera::Plugins::Transferd::Agent.transfer_spec_url(url: url)).to(eq(url))
      end
    end
  end

  describe '.extra_opts' do
    let(:agent_class) { Aspera::Plugins::Transferd::Agent }

    it 'gives the name and value of each option' do
      expect(agent_class.extra_opts(['-l100m', '--policy=fair', '-DD', '--src-base=/a=b'])).to(eq([
        {'key' => '-l100m', 'value' => ''},
        {'key' => '--policy', 'value' => 'fair'},
        {'key' => '-DD', 'value' => ''},
        {'key' => '--src-base', 'value' => '/a=b'}
      ]))
    end

    it 'refuses a value separate from its option, an empty value, an option given twice' do
      expect { agent_class.extra_opts(['-l', '100m']) }.to(raise_error(Aspera::ParameterError, /one option per element/))
      expect { agent_class.extra_opts(['--partial-file-suffix=']) }.to(raise_error(Aspera::ParameterError, /empty value/))
      expect { agent_class.extra_opts(['--policy=fair', '--policy=low']) }.to(raise_error(Aspera::ParameterError, /once: --policy/))
      expect { agent_class.extra_opts([1]) }.to(raise_error(Aspera::ParameterError, /ascp_args/))
    end
  end

  describe '#start_transfer' do
    # @return [Hash] Transfer spec sent to the daemon by an agent with the given options (daemon not started)
    def sent_spec(transfer_spec, **options)
      agent = Aspera::Plugins::Transferd::Agent.allocate
      agent.instance_variable_set(:@spec_parameters, options)
      sent = nil
      client = instance_double(Transferd::Api::TransferService::Stub)
      allow(client).to(receive(:start_transfer)) do |request|
        sent = JSON.parse(request.transferSpec)
        raise StandardError, 'stop here'
      end
      agent.instance_variable_set(:@transfer_client, client)
      expect { agent.start_transfer(transfer_spec) }.to(raise_error(StandardError, 'stop here'))
      sent
    end

    it 'sends the parameters of the options of the agent in the transfer spec' do
      spec = sent_spec({'direction' => 'send'}, 'extra_opts' => [{'key' => '-l100m', 'value' => ''}], 'report_skipped_files' => true)
      expect(spec).to(include('extra_opts' => [{'key' => '-l100m', 'value' => ''}], 'report_skipped_files' => true))
    end

    it 'refuses filters with an exclude rule before an include rule' do
      agent = Aspera::Plugins::Transferd::Agent.allocate
      agent.instance_variable_set(:@spec_parameters, {})
      expect { agent.start_transfer({'filters' => [{'exclude' => 'a'}, {'include' => 'b'}]}) }.to(raise_error(Aspera::ParameterError, /transferd/))
    end
  end
end
