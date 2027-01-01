# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../../lib/aspera/rest/open_api'

RSpec.describe(Aspera::Rest::OpenApi::Job) do
  subject(:job) { described_class.new(description) }

  let(:error) { Aspera::Rest::OpenApi::Error }
  let(:description) { {'id' => 'data.jobs.0.id', 'status' => 'state.name', 'success' => %w[DONE SKIPPED], 'failure' => ['FAILED'], 'progress' => 'percent', 'message' => 'errors.1'} }

  it 'finds a value by its path' do
    data = {'a' => [{'b' => false}], '0' => 'zero'}
    expect(['a.0.b', 'a.1.b', 'a.b', 'a.0.b.c', '0', ''].map { |path| described_class.value_at(data, path) }).to(eq([false, nil, nil, nil, 'zero', data]))
    expect(described_class.value_at(nil, 'a')).to(be_nil)
  end

  it 'finds the identifier of the work' do
    expect(job.id_of({'data' => {'jobs' => [{'id' => 12}]}})).to(eq('12'))
    [nil, {}, [], 'text', {'data' => {'jobs' => [{'id' => ''}]}}].each { |data| expect { job.id_of(data) }.to(raise_error(error, /no identifier of the work in the answer: data\.jobs\.0\.id/)) }
  end

  it 'accepts that there is no work to wait for, if the description says it' do
    optional = described_class.new(description.merge('optional' => true))
    expect([nil, {}].map { |data| optional.id_of(data) }).to(eq([nil, nil]))
    expect(optional.id_of({'data' => {'jobs' => [{'id' => 'x'}]}})).to(eq('x'))
  end

  it 'gives the state of the work' do
    states = {'DONE' => :success, 'SKIPPED' => :success, 'FAILED' => :failure, 'done' => :running, 'PAUSED' => :running}
    states.each { |status, state| expect(job.state_of({'state' => {'name' => status}}).to_h).to(eq({state: state, status: status, progress: nil, message: nil})) }
    expect(job.state_of({}).to_h).to(eq({state: :running, status: '', progress: nil, message: nil}))
  end

  it 'gives the progress as a number, and the message if there is one' do
    state = ->(percent, message) { job.state_of({'percent' => percent, 'errors' => [nil, message]}).to_h.values_at(:progress, :message) }
    expect([state.call(50, 'bad'), state.call('12.5', ' '), state.call('many', 3), state.call([], nil)]).to(eq([[50, 'bad'], [12.5, nil], [nil, '3'], [nil, nil]]))
  end

  it 'compares a status that is not a text' do
    flag = described_class.new({'id' => 'name', 'status' => 'done', 'success' => [true]})
    expect([{'done' => true}, {'done' => false}, {}].map { |data| flag.state_of(data).state }).to(eq(%i[success running running]))
  end

  it 'refuses an answer that is not an object' do
    ['<html>', nil, []].each { |data| expect { job.state_of(data) }.to(raise_error(error, /not an object/)) }
  end

  it 'works with a description read from JSON' do
    expect(described_class.new(JSON.parse(JSON.generate(description))).state_of({'state' => {'name' => 'FAILED'}}).state).to(eq(:failure))
  end
end
