# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Direct::Agent: what the agent does with the process of `ascp`, which is not started.

require_relative '../agent'
require 'bundler/setup'

RSpec.describe(Aspera::Plugins::Direct::Agent) do
  let(:agent) { described_class.new(spawn_timeout_sec: 7) }
  let(:exec_spec) { Aspera::ExecSpec.new(exec: :ascp, env: {'ASPERA_SCP_TOKEN' => '<OLD_TOKEN>'}) }
  let(:process) { instance_double(Aspera::Ascp::ManagedProcess, send_command: nil) }

  before { allow(Aspera::Ascp::ManagedProcess).to(receive(:new).with(exec_spec, monitor: true, spawn_timeout_sec: 7).and_return(process)) }

  # @param description [String] Description of the final error of `ascp`
  # @return [String] Token in the environment for the next start
  def token_after_error(description, session)
    allow(Aspera::Log.log).to(receive(:warn))
    allow(process).to(receive(:last_event).and_return('Type' => 'ERROR', 'Description' => description))
    allow(process).to(receive(:run)) { |state_cb:| state_cb.call(:failed) }
    agent.start_and_monitor_process(session: session, exec_spec: exec_spec)
    exec_spec.env['ASPERA_SCP_TOKEN']
  end

  it 'has the management port in the session while it is connected' do
    session = {io: nil}
    agent.instance_variable_get(:@sessions).push(session)
    allow(process).to(receive(:run)) do |state_cb:, &block|
      state_cb.call(:started)
      expect { agent.send_command({'type' => 'DONE'}) }.to(raise_error(Aspera::Transfer::Error, /not connected/))
      state_cb.call(:connected)
      expect(session[:io]).to(be(process))
      agent.send_command({'type' => 'DONE'})
      block.call({'Type' => 'INIT', 'SessionId' => 's1'})
      state_cb.call(:disconnected)
    end
    agent.start_and_monitor_process(session: session, exec_spec: exec_spec)
    expect(process).to(have_received(:send_command).with({'type' => 'DONE'}).once)
    expect(session).to(include(id: 's1'))
    expect(session).not_to(have_key(:io))
  end

  it 'renews the bearer token refused by the server, for the next start' do
    session = {token_regenerator: -> { '<NEW_TOKEN>' }}
    expect(token_after_error('Other error', session)).to(eq('<OLD_TOKEN>'))
    expect(token_after_error('Invalid bearer token', {})).to(eq('<OLD_TOKEN>'))
    expect(token_after_error('Invalid bearer token', session)).to(eq('<NEW_TOKEN>'))
  end

  it 'gives the error of a session to its transfer only, also when its thread raises it' do
    results = [RuntimeError.new('not a transfer error'), nil].map do |error|
      allow(agent).to(receive(:start_and_monitor_process)) { raise error unless error.nil? }
      session = {exec_spec: exec_spec}
      session[:thread] = Thread.new do
        Thread.current.report_on_exception = false
        agent.send(:transfer_thread_entry, session)
      end
      agent.instance_variable_get(:@sessions).push(session)
      agent.wait_for_completion
    end
    expect(results.first.exception.message).to(eq('not a transfer error'))
    expect(results.last).to(be_a(Aspera::Transfer::Result::Success))
  end
end
