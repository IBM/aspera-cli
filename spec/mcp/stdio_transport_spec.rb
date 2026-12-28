# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

# The server runs in its own process: its standard streams are the stream of the protocol
RSpec.describe('mcp server, transport stdio') do
  before { skip('gem mcp not installed') if Gem::Specification.find_all_by_name('mcp').empty? }

  # Start a server at security level `low`, send all the calls at once, then close its input
  # @param calls [Array<Array<String>>] Arguments of each command
  # @return [Array(Array<Hash>, String, Process::Status)] Messages received, one by line of the standard output, standard error, status
  def serve(*calls)
    root = File.expand_path('../..', __dir__)
    messages = calls.each_with_index.map do |args, index|
      {id: index + 1, method: 'tools/call', params: {name: 'execute_ascli_command', arguments: {args: args}}}
    end
    messages.unshift({id: 0, method: 'initialize', params: {protocolVersion: '2025-06-18', capabilities: {}, clientInfo: {name: 'spec', version: '1'}}})
    input = messages.map { |message| "#{JSON.generate({jsonrpc: '2.0', **message})}\n" }.join
    Dir.mktmpdir do |home|
      output, error, status = Open3.capture3(
        {'ASCLI_HOME' => home, 'RUBYLIB' => nil}, RbConfig.ruby, "-I#{File.join(root, 'lib')}", File.join(root, 'bin', 'ascli'),
        'mcp', 'server', '--security.level=low', stdin_data: input
      )
      [output.lines.map { |line| JSON.parse(line) }, error, status]
    end
  end

  # @return [Array<String>] Texts of the response of a call
  def texts(message) = message['result']['content'].map { |block| block['text'] }

  it 'gives one reply for each call, whatever the commands do with the standard streams, and goes on after any error' do
    replies, error, status = serve(
      %w[config echo x --version],
      # Program started by the command
      ['config', 'echo', '@ruby:system("echo CHILD; cat"); "a"'],
      # Constant, not `$stdout`
      ['config', 'echo', '@ruby:STDOUT.puts("CONSTANT"); "b"'],
      ['config', 'echo', '--ui.interactive=yes'],
      %w[config test throw LoadError failure],
      %w[config echo last]
    )
    expect(replies.map { |reply| reply['id'] }).to(eq([0, 1, 2, 3, 4, 5, 6]))
    expect(texts(replies[1]).first).to(match(/\A\d+\.\d+\.\d+/))
    expect(texts(replies[2])).to(eq(['a']))
    expect(texts(replies[3])).to(eq(['b']))
    expect(texts(replies[4]).first).to(include('Unexpected end of standard input'))
    expect(texts(replies[5])).to(eq(['LoadError: failure']))
    expect(texts(replies[6])).to(eq(['last']))
    expect(error).to(include("CHILD\n", "CONSTANT\n"))
    expect(status).to(be_success)
  end
end
