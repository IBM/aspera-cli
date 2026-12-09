# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'aspera/agent/factory'
require 'aspera/bundle_registry'

# Contract of `Agent::Base`, checked on each transfer agent of the bundles of the gem:
# an agent added or changed keeps the interface that the transfer layer calls (`Xfer::TransferAgent`, asynchronous jobs, `Cli::Security`).
RSpec.describe('Transfer agents of the gem') do
  # method => parameters, as given by `Method#parameters`
  instance_contract = {
    start_transfer:                [%i[req transfer_spec], %i[key token_regenerator]],
    wait_for_transfers_completion: []
  }.freeze
  class_contract = {
    transfer_status:         [%i[req transfer_id], %i[req agent_params]],
    transfer_cancel:         [%i[req transfer_id], %i[req agent_params]],
    required_security_level: [%i[req options]],
    transfer_spec_url:       [%i[req options]]
  }.freeze
  # Parameters without the `_` of an unused one
  parameters = ->(method) { method.parameters.map { |type, name| [type, name.to_s.delete_prefix('_').to_sym] } }

  Aspera::Agent::Factory::ALL.each_key do |name|
    describe("agent #{name}") do
      let(:agent_class) do
        Aspera::Agent::Factory.instance.agent_class(name)
      rescue Aspera::BundleRegistry::Unavailable => e
        skip(e.message)
      end

      it 'is an Agent::Base' do
        expect(agent_class).to(be < Aspera::Agent::Base)
      end

      it 'implements the methods of a transfer, with the parameters of the caller' do
        instance_contract.each do |method, expected|
          implementation = agent_class.instance_method(method)
          expect(implementation.owner).not_to(eq(Aspera::Agent::Base), "#{method} is not implemented")
          expect(parameters.call(implementation)).to(eq(expected), method.to_s)
        end
      end

      it 'has class methods with the parameters of Agent::Base' do
        class_contract.each do |method, expected|
          expect(parameters.call(agent_class.method(method))).to(eq(expected), method.to_s)
        end
      end

      it 'gives a known security level, or none' do
        expect(agent_class.required_security_level({})).to(be_nil.or(be_a(Symbol)))
      end
    end
  end
end
