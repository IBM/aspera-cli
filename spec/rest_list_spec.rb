# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Rest::List paging — no server needed.

require_relative '../lib/aspera/rest/client'
require_relative '../lib/aspera/rest/list'

module Aspera
  module Rest
    RSpec.describe(List) do
      # API returning the given pages, in order, then empty pages
      let(:api_class) do
        Class.new do
          include List::LimitOffset

          attr_reader :queries

          def initialize(pages)
            @pages = pages
            @queries = []
          end

          def call(query:, **)
            @queries.push(query.dup)
            [@pages.shift || {'items' => [], 'total_count' => 0}, nil]
          end
        end
      end

      def page(items, total_count = nil)
        {'items' => items, 'total_count' => total_count}.compact
      end

      describe '.read_pages' do
        let(:queries) { [] }
        # Calls of the spinner: title, or action
        let(:spinner) { [] }

        before do
          allow(Parameters.instance).to(receive(:spinner_cb).and_return(->(title = nil, action: :spin) { spinner.push(action.eql?(:spin) ? title : action) }))
        end

        # @param pages [Array<Array(Object, Object)>] Data and response of each page, then an error
        # @return [Array(Array, Integer)] Items, total
        def read(paging, *pages, **kwargs)
          described_class.read_pages(paging, **kwargs) do |query|
            queries.push(query)
            pages.shift || raise('no more page')
          end
        end

        it 'increments the page number until the total of the header' do
          expect(read(Paging::Page.new(total_header: 'total'), [[1, 2], {'total' => '3'}], [[3], {'total' => '3'}], query: {'page' => '1', 'per_page' => 2})).to(eq([[1, 2, 3], 3]))
          expect(queries).to(eq([{'page' => '1', 'per_page' => 2}, {'page' => 2, 'per_page' => 2}]))
          expect(spinner).to(eq(['0', '2 / 3', :success]))
        end

        it 'increments the page number until a partial page without total' do
          expect(read(Paging::Page.new, [[1, 2], {}], [[3], {}], query: {'page' => 1, 'per_page' => '2'})).to(eq([[1, 2, 3], nil]))
        end

        it 'increments the offset by the number of items' do
          data = [[1, 2], [3]].map { |items| [{'list' => items, 'total_count' => 3}, nil] }
          expect(read(Paging::Offset.new('skip', 'count'), *data, query: {'count' => 5}, items_key: 'list')).to(eq([[1, 2, 3], 3]))
          expect(queries).to(eq([{'count' => 5}, {'count' => 5, 'skip' => 2}]))
        end

        it 'sends the token until there is none, or the same one' do
          paging = Paging::Token.new('next') { |_data, http| http['token'] }
          expect(read(paging, [[], {'token' => 'a'}], [[1], {'token' => ''}])).to(eq([[1], nil]))
          expect(queries).to(eq([{}, {'next' => 'a'}]))
          expect(read(paging, [[1], {'token' => 'a'}], [[2], {'token' => 'a'}])).to(eq([[1, 2], nil]))
        end

        it 'makes no request when a maximum is 0' do
          expect(read(Paging::Page.new, query: {'max' => 0})).to(eq([[], nil]))
          expect(read(Paging::Page.new, query: {'pmax' => '0'})).to(eq([[], nil]))
        end

        it 'refuses a maximum that is not a number' do
          expect { read(Paging::Page.new, query: {'max' => 'x'}) }.to(raise_error(ParameterError, 'query: max must be an integer: x'))
        end

        it 'raises the error of a page, with the items already read in the given list' do
          items = []
          expect { read(Paging::Page.new, [[1], {}], query: {'page' => 1, 'per_page' => 1}, into: items, finish: false) }.to(raise_error('no more page'))
          expect(items).to(eq([1]))
          expect(spinner).to(eq(%w[0 1] + [:fail]))
        end

        it 'does not keep the items without list, and stops the spinner when the block leaves the method' do
          expect(read(Paging::Page.new, [[1], {}], query: {'page' => 1, 'per_page' => 2}, into: nil)).to(eq([nil, nil]))
          described_class.read_pages(Paging::Page.new) { break }
          expect(spinner).to(eq(['0', :success] * 2))
        end
      end

      describe Paging do
        it 'completes the query of the first page: the values of the caller have priority' do
          query = {'q' => 'x', 'limit' => 5}
          expect(Paging::Offset.new(size: 10).first_query(query)).to(eq({'q' => 'x', 'limit' => 5, 'offset' => 0}))
          expect(query).to(eq({'q' => 'x', 'limit' => 5}))
          expect(Paging::Offset.new.first_query(nil)).to(eq({'offset' => 0}))
          expect(Paging::Page.new(size: 10).first_query({'page' => 3})).to(eq({'page' => 3, 'per_page' => 10}))
        end
      end

      describe 'Client#read_list' do
        let(:queries) { [] }

        # @param paging [Object, nil]    Paging protocol of the client
        # @param pages  [Array<Object>]  Data of each page
        def client(paging, *pages)
          Client.new(base_url: 'https://localhost', paging: paging).tap do |api|
            allow(api).to(receive(:call)) do |query:, **|
              queries.push(query)
              [pages.shift, {}]
            end
          end
        end

        it 'reads all pages, with the items in the key named as the entity, or the given one' do
          api = client(Paging::Offset.new(size: 2), {'things' => [1, 2], 'total_count' => 3}, {'things' => [3], 'total_count' => 3})
          expect(api.read_list('a/things', query: {'q' => 'x'})).to(eq([[1, 2, 3], 3]))
          expect(queries).to(eq([{'q' => 'x', 'limit' => 2, 'offset' => 0}, {'q' => 'x', 'limit' => 2, 'offset' => 2}]))
          expect(client(Paging::Offset.new, {'list' => [1], 'total_count' => 1}).read_list('things', items_key: 'list')).to(eq([[1], 1]))
        end

        it 'reads pages that are a list, and accepts an answer without content' do
          expect(client(Paging::Page.new(size: 2), [1, 2], [3]).read_list('things')).to(eq([[1, 2, 3], nil]))
          expect(client(Paging::Page.new).read_list('things')).to(eq([[], nil]))
          expect(client(Paging::Offset.new).read_list('things')).to(eq([[], nil]))
        end

        it 'needs a paging protocol, kept in the parameters of the client' do
          expect { client(nil).read_list('things') }.to(raise_error(AssertError, /no paging protocol/))
          paging = Paging::Page.new
          expect(Client.new(**client(paging).params).paging).to(be(paging))
        end
      end

      describe '#list_entities_limit_offset_total_count' do
        it 'reads pages until total count' do
          api = api_class.new([page([1, 2], 3), page([3], 3)])
          expect(api.list_entities_limit_offset_total_count(entity: 'items')).to(eq([[1, 2, 3], 3]))
          expect(api.queries.map { |q| q['offset'] }).to(eq([0, 2]))
        end

        it 'stops on an empty page before total count' do
          api = api_class.new([page([1, 2], 5), page([], 5)])
          expect(api.list_entities_limit_offset_total_count(entity: 'items')).to(eq([[1, 2], 5]))
        end

        it 'stops on a partial page without total count' do
          api = api_class.new([page([1, 2]), page([3])])
          expect(api.list_entities_limit_offset_total_count(entity: 'items', query: {'limit' => 2})).to(eq([[1, 2, 3], nil]))
        end

        it 'applies max and pmax, also as String, without modifying the query' do
          query = {'max' => '3', 'limit' => 2}
          api = api_class.new([page([1, 2], 10), page([3, 4], 10)])
          expect(api.list_entities_limit_offset_total_count(entity: 'items', query: query).first).to(eq([1, 2, 3]))
          expect(query).to(eq({'max' => '3', 'limit' => 2}))
          expect(api.queries.first.keys).not_to(include('max'))
          api = api_class.new([page([1, 2], 10), page([3, 4], 10)])
          expect(api.list_entities_limit_offset_total_count(entity: 'items', query: {'pmax' => '1', 'limit' => 2}).first).to(eq([1, 2]))
        end
      end
    end
  end
end
