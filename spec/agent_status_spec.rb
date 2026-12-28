# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'aspera/agent/base'

RSpec.describe(Aspera::Agent::Status) do
  it 'gives the status of an asynchronous transfer' do
    expect(described_class.new(:waiting, message: 'queued').to_async).to(eq('status' => 'running', 'bytes_transferred' => 0))
    expect(described_class.new(:unknown, message: 'x').to_async).to(eq('status' => 'running', 'bytes_transferred' => 0))
    expect(described_class.new(:completed, transferred: 3).to_async).to(match('status' => 'completed', 'bytes_transferred' => 3, 'ended_at' => String))
    expect(described_class.new(:failed, message: 'long: reason', error: 'reason').to_async).to(include('status' => 'failed', 'error' => 'reason'))
  end

  it 'gives the status of a transfer of a local application' do
    states = {
      'initiating' => :waiting, 'queued' => :waiting, 'willretry' => :waiting, 'paused' => :waiting, 'running' => :running,
      'completed' => :completed, 'failed' => :failed, 'cancelled' => :cancelled, 'other' => :unknown
    }
    expect(states.keys.to_h { |status| [status, described_class.from_client_app({'status' => status, 'error_desc' => 'reason'}).state] }).to(eq(states))
  end

  it 'refuses a state that is not of the common terms' do
    expect { described_class.new(:canceled) }.to(raise_error(Aspera::AssertError))
  end

  describe 'followed by an agent' do
    let(:events) { [] }
    let(:agent) do
      recorded = events
      progress = Object.new
      progress.define_singleton_method(:event) { |type, session_id: nil, info: nil| recorded.push([type, session_id, info].compact) }
      agent_class = Class.new(Aspera::Agent::Base) do
        def start_transfer(statuses, token_regenerator: nil)
          @statuses = statuses
          @transfer_id = "t#{@transfer_id.to_s.delete('t').to_i + 1}"
        end

        def wait_for_transfers_completion = poll_until_done { @statuses.shift }
      end
      agent_class.new(progress: progress).tap { |created| allow(created).to(receive(:sleep)) }
    end

    def status(...) = Aspera::Agent::Status.new(...)

    it 'gives start and size once, for each transfer' do
      2.times do
        agent.start_transfer([status(:running, expected: 0), status(:running, expected: 9, transferred: 4), status(:running, expected: 9, transferred: 6), status(:completed)])
        expect(agent.wait_for_transfers_completion).to(eq([:success]))
      end
      one = ->(id) { [[:session_start, id], [:transfer, id, 0], [:session_size, id, 9], [:transfer, id, 4], [:transfer, id, 6], [:transfer, id, 9], [:session_end, id]] }
      expect(events).to(eq(one.call('t1') + one.call('t2')))
    end

    it 'gives an error for each final state other than completed' do
      %i[failed cancelled unknown].each do |state|
        agent.start_transfer([status(state, message: 'reason')])
        expect(agent.wait_for_completion.exception).to(be_a(Aspera::Transfer::Error).and(have_attributes(message: 'reason')))
      end
    end
  end
end
