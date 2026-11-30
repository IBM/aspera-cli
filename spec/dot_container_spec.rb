# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/dot_container'

module Aspera
  RSpec.describe(DotContainer) do
    describe '#to_dotted' do
      def dotted(container)
        described_class.new(container).to_dotted
      end

      it 'flattens nested hashes with dot-path keys' do
        expect(dotted({'a' => {'b' => 1, 'c' => {'d' => 'x'}}})).to(eq({'a.b' => 1, 'a.c.d' => 'x'}))
      end

      it 'keeps a null value, at any level' do
        expect(dotted({'ni' => nil, 'x' => 1})).to(eq({'ni' => nil, 'x' => 1}))
        expect(dotted({'x' => {'y' => nil, 'z' => 1}})).to(eq({'x.y' => nil, 'x.z' => 1}))
        expect(dotted({'l' => [{'v' => nil}]})).to(eq({'l.0.v' => nil}))
      end

      it 'keeps empty values as they are' do
        expect(dotted({'es' => '', 'ea' => [], 'eh' => {}})).to(eq({'es' => '', 'ea' => [], 'eh' => {}}))
      end

      it 'keeps the order of the keys' do
        expect(dotted({'ni' => nil, 'b' => {'c' => 1}, 'a' => 2}).keys).to(eq(%w[ni b.c a]))
      end

      it 'converts a list of simple values to a list of strings' do
        expect(dotted({'tags' => ['x', 1]})).to(eq({'tags' => %w[x 1]}))
      end

      it 'converts a list of names, and a list of name and value' do
        expect(dotted({'l' => [{'name' => 'a'}, {'name' => 'b'}]})).to(eq({'l' => %w[a b]}))
        expect(dotted({'p' => [{'name' => 'a', 'value' => 1}, {'name' => 'b', 'value' => nil}]})).to(eq({'p.a' => 1, 'p.b' => nil}))
      end

      it 'returns an empty hash for an empty hash' do
        expect(dotted({})).to(eq({}))
      end
    end

    describe '.dotted_to_container' do
      it 'builds nested hashes and arrays' do
        expect(described_class.dotted_to_container(%w[a b], 1)).to(eq({'a' => {'b' => 1}}))
        expect(described_class.dotted_to_container(%w[a 0], 'x')).to(eq({'a' => ['x']}))
      end
    end
  end
end
