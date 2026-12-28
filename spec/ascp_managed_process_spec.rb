# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Ascp::ManagedProcess: a fake program (Ruby script) connects to the management port.

require_relative '../lib/aspera/ascp/managed_process'
require_relative '../lib/aspera/ascp/progress_events'
require_relative '../lib/aspera/exec_spec'
require 'bundler/setup'
require 'rbconfig'
require 'tmpdir'

# The fake program is a script with a shebang, interrupted by a signal: not on Windows
RSpec.describe(Aspera::Ascp::ManagedProcess, if: !Gem.win_platform?) do
  # Path of the file written by the fake program
  let(:marker) { File.join(@dir, 'marker') }
  let(:states) { [] }
  let(:events) { [] }

  around(:each) do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  # @return [String] Messages of the management port
  def frames(*list)
    list.map { |fields| "FASPMGR 2\n#{fields.map { |name, value| "#{name}: #{value}\n" }.join}\n" }.join
  end

  # @param body [String] Code of the fake program: `socket` is connected to the management port, `mark` writes the marker
  # @param exec [Symbol] `:ascp` or `:async`
  # @return [Aspera::Ascp::ManagedProcess] Process that runs the fake program
  def fake_process(body, exec: :ascp, connect: true, args: [], env: {}, **)
    fake = File.join(@dir, exec.to_s)
    File.write(fake, <<~RUBY)
      #!#{RbConfig.ruby}
      require 'socket'
      def mark(text) = File.write(#{marker.inspect}, text)
      Signal.trap('INT') { mark('interrupted'); exit!(3) }
      if #{connect}
        port = ARGV.first.eql?('-M') ? ARGV[1] : ARGV.first.delete_prefix('--exclusive-mgmt-port=')
        socket = TCPSocket.new('127.0.0.1', port.to_i)
      end
      #{body}
    RUBY
    File.chmod(0o755, fake)
    allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(exec).and_return(fake))
    described_class.new(Aspera::ExecSpec.new(exec: exec, args: args, env: env), spawn_timeout_sec: 10, **)
  end

  def run(process)
    process.run(state_cb: ->(state) { states.push(state) }) { |event| events.push(event) }
  end

  # Code of a fake program that sends messages, then waits to be interrupted
  def send_and_wait(*list) = "socket.write(#{frames(*list).inspect}); socket.close; sleep(30)"

  it 'gives the events, and the changes of state' do
    process = fake_process("socket.write(#{frames({'Type' => 'INIT'}, {'Type' => 'STOP', 'File' => 'é'}, {'Type' => 'DONE'}).inspect}); Signal.trap('INT', 'IGNORE')")
    expect(run(process)).to(be_nil)
    expect(events).to(eq([{'Type' => 'INIT'}, {'Type' => 'STOP', 'File' => 'é'}, {'Type' => 'DONE'}]))
    expect(events[1]['File'].encoding).to(eq(Encoding::UTF_8))
    expect(states).to(eq(%i[started connected disconnected]))
    expect(process.last_event).to(eq('Type' => 'DONE'))
  end

  it 'gives the management port before the arguments, and the environment' do
    ends = "mark((ARGV + [ENV['TEST_VALUE']]).join(' ')); socket.write(#{frames({'Type' => 'DONE'}).inspect}); Signal.trap('INT', 'IGNORE')"
    run(fake_process(ends, args: %w[-a b], env: {'TEST_VALUE' => 'v'}))
    expect(File.read(marker)).to(match(/\A-M \d+ -a b v\z/))
    run(fake_process(ends, exec: :async, args: %w[-a b], env: {'TEST_VALUE' => 'v'}))
    expect(File.read(marker)).to(match(/\A--exclusive-mgmt-port=\d+ -a b v\z/))
  end

  it 'sends commands while the management port is connected' do
    # answers when a complete command is received
    process = fake_process(<<~RUBY)
      socket.write(#{frames({'Type' => 'SESSION'}).inspect})
      lines = []
      lines.push(socket.gets.chomp) until lines.last.eql?('')
      mark(lines.join('|'))
      Signal.trap('INT', 'IGNORE')
      socket.write(#{frames({'Type' => 'DONE'}).inspect})
    RUBY
    command = {'type' => 'START', 'source' => '/a'}
    expect { process.send_command(command) }.to(raise_error(Aspera::Transfer::Error, /not connected/))
    process.run { |event| process.send_command(command) if event['Type'].eql?('SESSION') }
    expect(File.read(marker)).to(eq('FASPMGR 2|Type: START|Source: /a|'))
    expect { process.send_command(command) }.to(raise_error(Aspera::Transfer::Error, /not connected/))
  end

  it 'raises the error of the program with its code, and tells it before' do
    process = fake_process(send_and_wait({'Type' => 'ERROR', 'Code' => '19', 'Description' => 'refused'}))
    expect { run(process) }.to(raise_error(Aspera::Transfer::Error, 'refused') { |error| expect(error.err_code).to(eq(19)) })
    expect(states).to(eq(%i[started connected failed disconnected]))
    expect(process.last_event['Description']).to(eq('refused'))
  end

  it 'interrupts a program without final status: retryable error (code 16)' do
    process = fake_process(send_and_wait({'Type' => 'INIT'}))
    expect { run(process) }.to(raise_error(Aspera::Transfer::Error, 'ascp ended without final status (last event: INIT)') { |error| expect(error.err_code).to(eq(16)) })
    expect(File.read(marker)).to(eq('interrupted'))
  end

  it 'interrupts ascp after DONE, and waits for the end of async (continuous mode)' do
    expect { run(fake_process(send_and_wait({'Type' => 'DONE'}))) }.to(raise_error(Aspera::Transfer::Error, /\Aascp failed/))
    expect(File.read(marker)).to(eq('interrupted'))
    run(fake_process("socket.write(#{frames({'Type' => 'DONE'}).inspect}); socket.close; sleep(0.5); mark('ended')", exec: :async))
    expect(File.read(marker)).to(eq('ended'))
  end

  it 'interrupts the program, and keeps the exception, if the block fails' do
    process = fake_process(send_and_wait({'Type' => 'INIT'}))
    expect { process.run { |_event| raise(IOError, 'mine') } }.to(raise_error(IOError, 'mine'))
    expect(File.read(marker)).to(eq('interrupted'))
  end

  it 'fails if the program does not connect in time' do
    fake = File.join(@dir, "ascp")
    File.write(fake, "#!/bin/sh\nexec sleep 30\n")
    File.chmod(0o755, fake)
    allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(:ascp).and_return(fake))
    process = described_class.new(Aspera::ExecSpec.new(exec: :ascp), spawn_timeout_sec: 0.2)
    expect { run(process) }.to(raise_error(Aspera::Transfer::Error, 'timeout waiting mgt port connect (select not readable)'))
    expect(states).to(eq(%i[started]))
  end

  it 'gives the exit code of a program that ends before its first event' do
    trap = "Signal.trap('INT', 'IGNORE')"
    expect { run(fake_process("#{trap}; exit(4)")) }.to(raise_error(Aspera::Transfer::Error, /\Aascp ended before the start of the session: ascp failed \(pid \d+ exit 4\)\z/))
    expect { run(fake_process("#{trap}; exit(4)", exec: :async)) }.to(raise_error(Aspera::Transfer::Error, /\Aasync ended .* exit 4\)\z/))
    # Not connected
    process = fake_process("#{trap}; exit(4)", connect: false)
    # Time to start the program: JRuby is slower
    process.instance_variable_set(:@spawn_timeout_sec, defined?(JRUBY_VERSION) ? 10 : 1)
    expect { run(process) }.to(raise_error(Aspera::Transfer::Error, /\Atimeout waiting mgt port connect .*: ascp failed \(pid \d+ exit 4\)\z/))
  end

  it 'only waits for the end of the program without management port' do
    run(fake_process("mark(ARGV.join(' '))", connect: false, monitor: false, args: %w[-a]))
    expect(File.read(marker)).to(eq('-a'))
    expect { run(fake_process('exit(2)', connect: false, monitor: false)) }.to(raise_error(Aspera::Transfer::Error, /\Aascp failed .*exit 2/))
    expect(events).to(be_empty)
    expect(states).to(eq(%i[started started]))
  end

  it 'fails if the program cannot be started' do
    allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(:ascp).and_return(File.join(@dir, 'missing')))
    expect { run(described_class.new(Aspera::ExecSpec.new(exec: :ascp))) }.to(raise_error(Aspera::Transfer::Error, /No such file/))
    expect(states).to(be_empty)
  end
end

RSpec.describe(Aspera::Ascp::ProgressEvents) do
  it 'accepts an error as first event, with an empty state' do
    notified = []
    described_class.new { |type, **| notified.push(type) }.process({}, {'Type' => 'ERROR', 'Description' => 'refused'})
    expect(notified).to(eq(%i[skip transfer session_end]))
  end
end
