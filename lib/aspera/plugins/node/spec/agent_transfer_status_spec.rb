# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests for Aspera::Plugins::Node::Agent.transfer_status class method (async re-query interface),
# and for the status loop of Aspera::Plugins::Node::Agent.
# All external I/O (REST) is doubled — no real daemons required.

require 'spec_helper'
require_relative '../../../rest'
require_relative '../../../transfer/error'
require_relative '../agent'
require 'bundler/setup'
require 'securerandom'

# ── Node ──────────────────────────────────────────────────────────────────────

RSpec.describe('Aspera::Plugins::Node::Agent.transfer_status') do
  before do
    rest_double = instance_double('Aspera::Rest::Client')
    allow(Aspera::Rest::Client).to(receive(:new).and_return(rest_double))
    allow(rest_double).to(receive(:read)) do |path|
      case path
      when %r{ops/transfers/tid-running}
        {'status' => 'running', 'bytes_transferred' => 1024, 'error_desc' => ''}
      when %r{ops/transfers/tid-completed}
        {'status' => 'completed', 'bytes_transferred' => 4096, 'error_desc' => ''}
      when %r{ops/transfers/tid-failed}
        {'status' => 'failed', 'bytes_transferred' => 0, 'error_desc' => 'disk full'}
      when %r{ops/transfers/tid-canceled}
        {'status' => 'canceled', 'bytes_transferred' => 512, 'error_code' => 28, 'error_desc' => 'User aborted session'}
      when %r{ops/transfers/tid-paused}
        {'status' => 'paused', 'bytes_transferred' => 256, 'error_desc' => ''}
      end
    end
  end

  let(:params) { {'url' => 'https://node.example.com', 'username' => 'u', 'password' => SecureRandom.alphanumeric(12)} }

  it 'returns running status' do
    result = Aspera::Plugins::Node::Agent.transfer_status('tid-running', params)
    expect(result['status']).to(eq('running'))
    expect(result['bytes_transferred']).to(eq(1024))
  end

  it 'tells which parameter is missing: the password is not saved with the job' do
    expect { Aspera::Plugins::Node::Agent.transfer_status('tid-running', params.except('password')) }
      .to(raise_error(Aspera::ParameterError, 'missing in option transfer: password'))
  end

  it 'returns completed status with ended_at' do
    result = Aspera::Plugins::Node::Agent.transfer_status('tid-completed', params)
    expect(result['status']).to(eq('completed'))
    expect(result['ended_at']).not_to(be_nil)
    expect(result['bytes_transferred']).to(eq(4096))
  end

  it 'returns failed status with error message' do
    result = Aspera::Plugins::Node::Agent.transfer_status('tid-failed', params)
    expect(result['status']).to(eq('failed'))
    expect(result['error']).to(eq('disk full'))
    expect(result['ended_at']).not_to(be_nil)
  end

  it 'returns cancelled status with ended_at' do
    result = Aspera::Plugins::Node::Agent.transfer_status('tid-canceled', params)
    expect(result['status']).to(eq('cancelled'))
    expect(result['ended_at']).not_to(be_nil)
    expect(result['bytes_transferred']).to(eq(512))
  end

  it 'returns running status when paused' do
    result = Aspera::Plugins::Node::Agent.transfer_status('tid-paused', params)
    expect(result['status']).to(eq('running'))
    expect(result['ended_at']).to(be_nil)
  end
end

RSpec.describe('Aspera::Plugins::Node::Agent#wait_for_transfers_completion') do
  let(:events) { [] }
  # Records event types, and `info` of `:end`
  let(:progress) { double('progress').tap { |recorder| allow(recorder).to(receive(:event)) { |type, info: nil, **| events.push(type.eql?(:end) ? [type, info] : type) } } }

  # @param statuses [Array<Hash>] transfer read at each poll
  def agent_reading(*statuses)
    rest_double = instance_double('Aspera::Rest::Client')
    allow(Aspera::Rest::Client).to(receive(:new).and_return(rest_double))
    allow(rest_double).to(receive(:read).and_return(*statuses)) unless statuses.empty?
    Aspera::Plugins::Node::Agent.new(url: 'https://node.example.com', username: 'u', password: SecureRandom.alphanumeric(12), progress: progress).tap { |agent| allow(agent).to(receive(:sleep)) }
  end

  it 'gives an error result when the transfer is canceled' do
    agent = agent_reading(
      {'status' => 'running', 'bytes_transferred' => 1024, 'error_desc' => ''},
      {'status' => 'canceled', 'bytes_transferred' => 1024, 'error_code' => 28, 'error_desc' => 'User aborted session'}
    )
    result = agent.wait_for_completion
    expect(result).to(be_a(Aspera::Transfer::Result::Error))
    expect(result.exception).to(be_a(Aspera::Transfer::Error).and(have_attributes(message: /status: canceled.*User aborted session/)))
    expect(events.last(2)).to(eq([:session_end, [:end, false]]))
  end

  it 'waits while the transfer is paused' do
    agent = agent_reading({'status' => 'paused', 'bytes_transferred' => 0, 'error_desc' => ''}, {'status' => 'completed', 'bytes_transferred' => 1024})
    expect(agent.wait_for_completion).to(be_a(Aspera::Transfer::Result::Success))
    expect(events).to(eq([:sessions_init, :session_end, [:end, true]]))
  end

  describe 'when the status cannot be read' do
    let(:clock) { [0] }

    # @param code [String, nil] HTTP code of the answer, `nil`: no answer
    # @param step [Integer] Seconds between two requests
    # @param failures [Integer, nil] Number of failures before completion, `nil`: always
    def result_for(code, step:, failures: nil)
      agent = agent_reading
      error = code.nil? ? Errno::ECONNREFUSED.new : Aspera::Rest::CallError.new(messages: ['refused'], response: instance_double(Net::HTTPResponse, code: code))
      count = 0
      allow(agent.send(:node_api_)).to(receive(:read)) do
        count += 1
        raise error if failures.nil? || count <= failures
        {'status' => 'completed'}
      end
      allow(agent).to(receive(:sleep)) { clock[0] += step }
      allow(::Process).to(receive(:clock_gettime).and_call_original)
      allow(::Process).to(receive(:clock_gettime).with(::Process::CLOCK_MONOTONIC)) { clock.first }
      allow(Aspera::Log.log).to(receive(:warn))
      agent.wait_for_completion
    end

    it 'goes on after a short interruption' do
      expect(result_for(nil, step: 100, failures: 3)).to(be_a(Aspera::Transfer::Result::Success))
    end

    it 'ends with the error if the node does not answer for too long' do
      expect(result_for(nil, step: 100).exception).to(be_a(Errno::ECONNREFUSED))
      expect(clock.first).to(eq(Aspera::Rest::PollReader::MAX_UNAVAILABLE_SEC))
    end

    it 'ends sooner if the node refuses the request' do
      expect(result_for('401', step: 10).exception).to(be_a(Aspera::Rest::CallError))
      expect(clock.first).to(eq(Aspera::Rest::PollReader::MAX_REFUSED_SEC))
    end

    it 'does not take too many requests, or an error of the server, as a refusal' do
      %w[429 503].each do |code|
        expect(result_for(code, step: 50, failures: 5)).to(be_a(Aspera::Transfer::Result::Success))
      end
    end
  end
end
