# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../../persistency_folder'
require_relative '../async_transfer_store'
require 'bundler/setup'
require 'tmpdir'
require 'securerandom'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Xfer::AsyncTransferStore) do
      # Use a real PersistencyFolder backed by a temp directory
      let(:tmpdir) { Dir.mktmpdir('async_store_spec') }
      let(:persistency) { Aspera::PersistencyFolder.new(tmpdir) }
      let(:store) { described_class.new(persistency) }

      after { FileUtils.rm_rf(tmpdir) }

      let(:job_id) { 'aaaaaaaa-0000-0000-0000-000000000001' }
      let(:entry) do
        {
          'job_id'            => job_id,
          'agent_type'        => 'node',
          'transfer_id'       => 'tid-123',
          'agent_params'      => {'url' => 'https://node.example.com', 'username' => 'u', 'password' => SecureRandom.alphanumeric(12)},
          'status'            => 'running',
          'bytes_transferred' => 0,
          'started_at'        => '2024-01-01T00:00:00Z',
          'ended_at'          => nil,
          'error'             => nil
        }
      end

      describe '#add' do
        after { described_class.agent_refs.clear }

        it 'saves a running job with the id and the parameters of an in-process agent, and registers the agent' do
          agent = double('Agent', last_job_id: job_id, transfer_id: job_id, async_params: {'app_id' => 'found'}, in_process?: true)
          expect(store.add(agent, agent_type: 'direct', agent_params: {'quiet' => false, 'app_id' => 'given'})).to(eq(job_id))
          saved = store.read(job_id)
          expect(saved).to(include('job_id' => job_id, 'agent_type' => 'direct', 'transfer_id' => job_id, 'status' => 'running', 'bytes_transferred' => 0, 'ended_at' => nil, 'error' => nil))
          expect(saved['agent_params']).to(eq({'quiet' => false, 'app_id' => 'found'}))
          expect(Time.iso8601(saved['started_at'])).to(be_within(5).of(Time.now))
          expect(store.agent_ref(job_id)).to(be(agent))
        end

        it 'generates the id of the job of a remote agent, which is not registered' do
          agent = double('Agent', last_job_id: nil, transfer_id: 12, async_params: {}, in_process?: false)
          new_id = store.add(agent, agent_type: 'node', agent_params: {})
          expect(new_id).to(match(/\A\h{8}(-\h{4}){3}-\h{12}\z/))
          expect(store.read(new_id)).to(include('job_id' => new_id, 'transfer_id' => '12'))
          expect(store.agent_ref(new_id)).to(be_nil)
        end
      end

      describe '#write and #read round-trip' do
        it 'persists and retrieves an entry by job_id' do
          store.write(job_id, entry)
          result = store.read(job_id)
          expect(result).to(be_a(Hash))
          expect(result['job_id']).to(eq(job_id))
          expect(result['agent_type']).to(eq('node'))
          expect(result['transfer_id']).to(eq('tid-123'))
          expect(result['status']).to(eq('running'))
        end

        it 'does not persist secrets of agent parameters' do
          store.write(job_id, entry)
          expect(store.read(job_id)['agent_params']).to(eq({'url' => 'https://node.example.com', 'username' => 'u'}))
          expect(File.read(Dir.glob(File.join(tmpdir, '*')).first)).not_to(include('password'))
        end

        it 'returns nil for an unknown job_id' do
          expect(store.read('does-not-exist')).to(be_nil)
        end

        it 'overwrites an existing entry on second write' do
          store.write(job_id, entry)
          store.write(job_id, entry.merge('status' => 'completed'))
          expect(store.read(job_id)['status']).to(eq('completed'))
        end
      end

      describe '#list' do
        it 'returns an empty array when nothing is stored' do
          expect(store.list).to(eq([]))
        end

        it 'returns all stored entries' do
          id2 = 'aaaaaaaa-0000-0000-0000-000000000002'
          store.write(job_id, entry)
          store.write(id2, entry.merge('job_id' => id2, 'agent_type' => 'desktop'))
          listed = store.list
          expect(listed.size).to(eq(2))
          types = listed.map { |e| e['agent_type'] }.sort
          expect(types).to(eq(%w[desktop node]))
        end
      end

      describe '#delete' do
        it 'removes a stored entry' do
          store.write(job_id, entry)
          store.delete(job_id)
          expect(store.read(job_id)).to(be_nil)
          expect(store.list).to(be_empty)
        end

        it 'does not raise when deleting a non-existent entry' do
          expect { store.delete('no-such-id') }.not_to(raise_error)
        end
      end

      describe 'references of in-process agents' do
        # Agent of a job, its class gives the status that it has
        let(:agent_class) do
          Class.new do
            class << self
              def transfer_status(_transfer_id, agent_params) = agent_params['_agent_ref'].status
            end
            attr_accessor :status
          end
        end
        let(:agent) { agent_class.new.tap { |a| a.status = {'status' => 'running', 'bytes_transferred' => 1} } }
        let(:other_id) { 'aaaaaaaa-0000-0000-0000-000000000002' }

        before do
          store.write(job_id, entry)
          store.register_agent_ref(job_id, agent)
        end

        after { [job_id, other_id].each { |id| described_class.agent_refs.delete(id) } }

        def register_other
          store.write(other_id, entry.merge('job_id' => other_id))
          store.register_agent_ref(other_id, agent_class.new)
        end

        it 'is kept while the job is running' do
          store.write(job_id, entry.merge('bytes_transferred' => 10))
          register_other
          expect(store.agent_ref(job_id)).to(be(agent))
          expect(store.agent_ref(other_id)).not_to(be_nil)
        end

        %w[completed failed cancelled].each do |status|
          it "is released when status #{status} is saved" do
            store.write(job_id, entry.merge('status' => status))
            expect(store.agent_ref(job_id)).to(be_nil)
          end
        end

        it 'is released when the job is deleted' do
          store.delete(job_id)
          expect(store.agent_ref(job_id)).to(be_nil)
        end

        it 'is released at the next job if the job ended and nobody asked its status, which is saved' do
          agent.status = {'status' => 'failed', 'error' => 'no space', 'bytes_transferred' => 5}
          register_other
          expect(store.agent_ref(job_id)).to(be_nil)
          expect(store.read(job_id)).to(include('status' => 'failed', 'error' => 'no space', 'bytes_transferred' => 5, 'transfer_id' => 'tid-123'))
        end

        it 'has no secret in its error, also declared by a former command (hidden in logs only)' do
          hider = Aspera::Secret::Hider.instance
          saved = hider.declared_values
          secret = SecureRandom.alphanumeric(12)
          hider.add_secret_values(secret)
          hider.declared_values = saved
          expect(store.update_status(store.read(job_id), {'status' => 'failed', 'error' => "refused: #{secret}"})['error']).to(eq("refused: #{hider.hidden_marker}"))
          expect(store.read(job_id)['error']).to(eq("refused: #{hider.hidden_marker}"))
        end

        it 'is released at the next job if the job was deleted by another process' do
          persistency.delete("async_transfer_#{job_id}")
          register_other
          expect(store.agent_ref(job_id)).to(be_nil)
        end

        it 'does not prevent the next job if its agent gives no status' do
          allow(agent_class).to(receive(:transfer_status).and_raise('agent error'))
          expect { register_other }.not_to(raise_error)
          expect(store.agent_ref(job_id)).to(be(agent))
          expect(store.read(job_id)['status']).to(eq('running'))
        end
      end
    end
  end
end
