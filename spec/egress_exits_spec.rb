# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Places of the library that send something to a server: each one gives it first to the check of the secrets of the configuration
# (`Cli::Security#check_egress`, or its callback `Rest::Parameters#egress_cb` outside of the CLI), or is an exception with its reason.

RSpec.describe('Exits to a server') do
  root = File.expand_path('../lib/aspera', __dir__)
  # What sends, or opens a connection to send
  exits = {
    http:      /Net::HTTP\.(?:new|start|get|post)\w*\b|\bstart_http_session\(|\bhttp_session\.request\(/,
    proxy:     /\.proxy_pass = /,
    websocket: /WebSocket::Handshake::Client\.new/,
    socket:    /\b(?:TCPSocket|UDPSocket|SSLSocket)\.(?:new|open)|\bSocket\.(?:tcp|udp)\w*\(/,
    ssh:       /Net::SSH\.start/,
    smtp:      /Net::SMTP\.(?:new|start)/,
    grpc:      /::Stub\.new/,
    # Clients of gems, in stores of secrets
    vault:     /\bpool\.request\(/,
    aws:       /@client\.public_send\(/,
    transfer:  /\.start_transfer\w*\(/,
    sync:      /\bSync::Operations\.start\(/,
    # Start of `ascp` or `async`: by `ManagedProcess`, or directly with the path of the program (also when its name is in a variable)
    process:   /\bManagedProcess\.new\(|\.start_and_monitor_process\(|\.path\(:async\)|\bInstallation\.instance\.path\((?!:)|\bsecure_execute\(.*\bpath\(/
  }.freeze
  check = /\begress_cb&?\.call\(|\bcheck_egress\(/
  # File and method => why there is no check in it
  exceptions = {
    # Open a connection: what is sent on it is checked by the caller
    'rest/util.rb#start_http_session'          => 'connection only: what is sent is checked in Rest::Client#call and Httpgw::Api#upload',
    'rest/client.rb#http_session'              => 'connection only: what is sent is checked in Rest::Client#call',
    'rest/client.rb#send_request'              => 'private, called by #call, which checks',
    'rest/util.rb#remote_certificate_chain'    => 'nothing sent: reads the certificate of the server',
    'plugins/server/commands.rb#detect'        => 'nothing sent: reads the SSH banner of the server',
    'plugins/transferd/service.rb#initialize'  => 'nothing sent: checks that the daemon listens',
    # The API key is always under the name of a secret: checked with the options (`Transferd::Commands#daemon_params`, option `transfer`),
    # as an address of the daemon found later (e.g. of a daemon started here) is not in the configuration. The transfer spec is checked in Transferd::Agent.
    'plugins/transferd/api.rb#create_client'   => 'API key checked with the options',
    # Transfers whose content is checked elsewhere
    'plugins/desktop/agent.rb#start_transfer'  => 'request of Rest::Client, checked in #call',
    'plugins/transferd/client.rb#start_with_monitor' => 'node emulator: transfer spec of the HTTP request, given to the daemon started here; level low only',
    'plugins/preview/ascp_source.rb#initialize' => 'transfer spec of the HTTP request; level low only',
    # The transfer spec is given by the block, which checks it: `TransferAgent#check_sync_credentials`
    'plugins/xfer/sync_actions.rb#run_sync_transfer' => 'checked in the block, called before async is started',
    'sync/operations.rb#start'                 => 'checked in the block given by SyncActions#run_sync_transfer',
    # Processes
    'sync/operations.rb#run_async'             => 'private, called by #start after the block that checks',
    'plugins/direct/agent.rb#start_and_monitor_process' => 'started by #start_transfer: each call of it is an exit of type transfer; a call from another class is of type process',
    'ascp/managed_process.rb#run'              => 'each ManagedProcess.new is an exit of type process',
    'ascp/installation.rb#ascp_info_from_log'  => 'nothing sent: ascp displays its configuration'
  }.freeze

  # [Array<Array(Symbol, String, Boolean)>] Type of exit, file and method, `true` if the check is before it in the method
  found = Dir[File.join(root, '**', '*.rb')].reject { |path| path.include?('/spec/') || path.include?('/grpc/') }.flat_map do |path|
    lines = File.readlines(path, chomp: true).map { |line| line.match?(/^\s*#/) ? '' : line }
    lines.each_with_index.flat_map do |line, index|
      types = exits.select { |_, pattern| line.match?(pattern) }.keys
      next [] if types.empty?
      indent = line[/\A */].length
      start = index.downto(0).find { |i| lines[i].match?(/^\s*def /) && lines[i][/\A */].length <= indent }
      method = start.nil? ? '' : lines[start][/def (?:self\.)?([\w?!=]+)/, 1]
      checked = !start.nil? && lines[start..index].any? { |l| l.match?(check) && !l.match?(/^\s*def /) }
      types.map { |type| [type, "#{path.delete_prefix("#{root}/")}##{method}", checked] }
    end
  end

  it 'finds each type of exit' do
    expect(found.map(&:first).uniq).to(match_array(exits.keys))
  end

  it 'has a check, or an exception, for each exit' do
    expect(found.reject { |_, place, checked| checked || exceptions.key?(place) }.map { |type, place, _| "#{type}: #{place}" }).to(eq([]))
  end

  it 'has no exception for a place that has a check, or no exit' do
    expect(exceptions.keys - found.reject(&:last).map { |_, place, _| place }).to(eq([]))
  end
end
