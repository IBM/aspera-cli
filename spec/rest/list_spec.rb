# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/rest'
require_relative '../../lib/aspera/rest/list'

RSpec.describe(Aspera::Rest::List) do
  describe '#lookup_with_q' do
    let(:queries) { [] }

    # @param items [Array<Hash>] Results of the search of the API: partial matches, on several fields
    # @param size  [Integer]     Number of items per page
    def lookup(items, value, size: 1000, **, &)
      api = Aspera::Rest::Client.new(base_url: 'https://localhost', paging: Aspera::Rest::Paging::Page.new(size: size)).extend(described_class)
      allow(api).to(receive(:call)) do |query:, **|
        queries.push(query)
        [items[(query['page'] - 1) * size, size] || [], {}]
      end
      api.lookup_with_q('users', value: value, **, &)
    end

    it 'finds the item whose name is the text, without regard to case, among partial matches' do
      expect(lookup([{'name' => 'Bobby'}, {'name' => 'BOB'}, {'email' => 'bob@example.com'}], 'bob', query: {'a' => 1})).to(eq({'name' => 'BOB'}))
      expect(queries).to(eq([{'a' => 1, 'q' => 'bob', 'page' => 1, 'per_page' => 1000}]))
    end

    it 'does not take a single partial match, and tells its name' do
      expect { lookup([{'name' => 'Bobby'}], 'bob') }.to(raise_error(Aspera::EntityNotFound, 'No such users: "bob", only partial matches: Bobby. Give the exact name.'))
    end

    it 'finds the item after the first page of partial matches' do
      items = Array.new(5) { |i| {'name' => "bob#{i}"} }.push({'name' => 'bob'})
      expect(lookup(items, 'bob', size: 2)).to(eq({'name' => 'bob'}))
      expect(queries.length).to(be >= 3)
    end

    it 'limits the number of partial matches in the error, and tells the identifier of an item without name' do
      items = [{'id' => '12'}] + Array.new(9) { |i| {'name' => "bob#{i}"} }
      expect { lookup(items, 'bob') }.to(raise_error(Aspera::EntityNotFound, /partial matches: id 12, bob0, bob1, bob2, bob3 and 5 more\./))
    end

    it 'compares several fields, the first one with a match decides' do
      items = [{'name' => 'bob@example.com', 'email' => 'eve@example.com'}, {'name' => 'Bob', 'email' => 'bob@example.com'}]
      fields = %w[email name]
      expect(lookup(items, 'BOB@example.com', field: fields)).to(eq(items.last))
      expect(lookup(items, 'bob', field: fields)).to(eq(items.last))
      expect(lookup(items, 'bob@example.com', field: fields.reverse)).to(eq(items.first))
      expect { lookup(items, 'example.com', field: fields) }.to(raise_error(Aspera::EntityNotFound, /eve@example.com \(bob@example.com\), bob@example.com \(Bob\)\. Give the exact email or name\./))
    end

    it 'raises when nothing matches, or gives the result of the block' do
      expect { lookup([], 'bob') }.to(raise_error(Aspera::EntityNotFound, 'No such users: "bob"'))
      expect(lookup([], 'bob') { :created }).to(eq(:created))
      expect(lookup([{'name' => 'Bobby'}], 'bob') { :created }).to(eq(:created))
    end

    it 'raises when several items have this name, also with a block' do
      items = [{'name' => 'bob', 'id' => '1'}, {'name' => 'Bob', 'id' => '2'}]
      expect { lookup(items, 'bob') { :created } }.to(raise_error(Aspera::EntityNotFound, /Multiple entities with name: "bob"/))
    end
  end

  describe '.lookup_entity_generic' do
    let(:items) { [{'name' => 'a', 'id' => 1}, {'name' => 'b', 'id' => 2}, {'name' => 'b', 'id' => 3}] }

    it 'returns exact match' do
      expect(described_class.lookup_entity_generic(field: 'name', value: 'a', entity: 'x') { items }).to(eq(items.first))
    end

    it 'raises when not found or ambiguous' do
      expect { described_class.lookup_entity_generic(field: 'name', value: 'c', entity: 'x') { items } }.to(raise_error(Aspera::EntityNotFound, 'x with name=c: not found'))
      expect { described_class.lookup_entity_generic(field: 'name', value: 'b', entity: 'x') { items } }.to(raise_error(Aspera::EntityNotFound, 'x with name=b: found 2'))
    end
  end
end
