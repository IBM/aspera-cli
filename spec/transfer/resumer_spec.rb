# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/transfer/resumer'
require 'bundler/setup'

module Aspera
  module Transfer
    RSpec.describe(Resumer) do
      subject(:resumer) { described_class.new(iter_max: 2, sleep_initial: 0) }

      # code 4: NO_SUCH_FILE, not retryable
      let(:fatal) { Error.new('Server aborted session: No such file or directory', code: 4) }
      # code 61: SSEAR_RETRYABLE
      let(:retryable) { Error.new('retryable failure', code: 61) }

      before { allow(resumer).to(receive(:sleep)) }

      it 'executes the block once on success' do
        calls = 0
        resumer.execute_with_resume { calls += 1 }
        expect(calls).to(eq(1))
      end

      it 'raises a non-retryable error without a warning: the caller shows it' do
        expect(Log.log).not_to(receive(:warn))
        calls = 0
        expect do
          resumer.execute_with_resume do
            calls += 1
            raise fatal
          end
        end.to(raise_error(fatal))
        expect(calls).to(eq(1))
      end

      it 'warns of a retryable error and retries' do
        expect(Log.log).to(receive(:warn).twice)
        calls = 0
        resumer.execute_with_resume do
          calls += 1
          raise retryable if calls.eql?(1)
        end
        expect(calls).to(eq(2))
      end

      it 'raises when the maximum number of retries is reached' do
        allow(Log.log).to(receive(:warn))
        calls = 0
        expect do
          resumer.execute_with_resume do
            calls += 1
            raise retryable
          end
        end.to(raise_error(Error, 'Maximum number of retry reached: 2'))
        expect(calls).to(eq(3))
      end
    end
  end
end
