# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Limits of time: see also the specs of agent `node`, which uses it.

require_relative '../lib/aspera/rest/poll_reader'

module Aspera
  module Rest
    RSpec.describe(PollReader) do
      let(:refusal) { CallError.new(messages: ['refused'], response: instance_double(Net::HTTPResponse, code: '404')) }

      before { allow(Log.log).to(receive(:warn)) }

      it 'gives the value read, or nil when it is not available for now' do
        reader = described_class.new('operation')
        expect(reader.read { 1 }).to(eq(1))
        expect(reader.read { raise Errno::ECONNREFUSED }).to(be_nil)
        expect(reader.read { raise refusal }).to(be_nil)
        expect(reader.read { 2 }).to(eq(2))
      end

      it 'raises the error of the first read if the operation is not known to run' do
        reader = described_class.new('operation', started: false)
        expect { reader.read { raise Errno::ECONNREFUSED } }.to(raise_error(Errno::ECONNREFUSED))
        reader.read { 1 }
        expect(reader.read { raise Errno::ECONNREFUSED }).to(be_nil)
      end

      it 'raises a refusal of the server without delay if asked' do
        reader = described_class.new('operation', max_refused_sec: 0)
        expect(reader.read { raise Errno::ECONNREFUSED }).to(be_nil)
        expect { reader.read { raise refusal } }.to(raise_error(CallError))
      end
    end
  end
end
