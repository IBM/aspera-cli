# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/persistency_folder'
require_relative '../lib/aspera/persistency_memory'
require 'bundler/setup'

RSpec.describe(Aspera::PersistencyMemory) do
  subject(:memory) { described_class.new }

  it 'has the methods of the persistency in files' do
    methods = Aspera::PersistencyFolder.public_instance_methods(false) - %i[current_files]
    expect(described_class.public_instance_methods(false)).to(match_array(methods))
  end

  it 'keeps, replaces and deletes a value' do
    expect(memory.get('a')).to(be_nil)
    memory.put('a', '1')
    memory.put('a', '2')
    expect(memory.get('a')).to(eq('2'))
    memory.delete('a')
    expect(memory.get('a')).to(be_nil)
  end

  it 'keeps its own copy of a value' do
    value = +'1'
    memory.put('a', value)
    value << '2'
    expect(memory.get('a')).to(eq('1'))
  end

  it 'lists and deletes the items of a category' do
    memory.put('token_a', '1')
    memory.put('token_b', '2')
    memory.put('other', '3')
    expect(memory.current_items('token')).to(eq({'token_a' => '1', 'token_b' => '2'}))
    expect(memory.garbage_collect('token', 60)).to(eq([]))
    expect(memory.garbage_collect('token') { |value, saved_at| value.eql?('1') && saved_at <= Time.now }).to(eq(%w[token_a]))
    expect(memory.garbage_collect('token')).to(eq(%w[token_b]))
    expect(memory.get('other')).to(eq('3'))
  end
end
