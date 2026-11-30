# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/transfer/parameters'
require 'bundler/setup'

module Aspera
  module Transfer
    RSpec.describe(Parameters) do
      let(:job_spec) do
        {'direction' => 'send', 'remote_host' => 'h', 'remote_user' => 'u', 'paths' => [{'source' => 'a'}], 'destination_root' => '/d'}
      end

      # @return [Array<String>] arguments of `ascp` for the given parameters added to the job spec
      def ascp_args(**parameters)
        described_class.new(job_spec.merge(parameters.transform_keys(&:to_s)), file_list: false).ascp_args.args
      end

      describe 'ssh_args' do
        it 'gives one --ssh-arg per argument, value attached, as an argument starts with a dash' do
          expect(Log.log).not_to(receive(:warn))
          args = ascp_args(ssh_args: ['-oBatchMode=yes', '-v'])
          expect(args.grep(/^--ssh-arg/)).to(eq(['--ssh-arg=-oBatchMode=yes', '--ssh-arg=-v']))
          # before the source and destination arguments
          expect(args.index('--ssh-arg=-v')).to(be < args.index('a'))
        end

        it 'refuses an argument that is not a string' do
          expect { ascp_args(ssh_args: [1]) }.to(raise_error(ParameterError, /ssh_args/))
        end
      end
    end
  end
end
