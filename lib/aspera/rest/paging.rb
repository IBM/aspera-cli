# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  module Rest
    # Paging protocols of APIs, for `List.read_pages`. Each one gives:
    # - `total`: the total number of items, `nil` if the API does not tell
    # - `next_query`: the query of the next page, `nil` after the last page
    module Paging
      # The position of a page is a query parameter, with another one for the size of a page.
      # Ends on an empty page, or when the total is reached, or without total, on a partial page.
      class Position
        # @param key      [String] Query parameter: position of the page
        # @param size_key [String] Query parameter: number of items per page
        def initialize(key, size_key)
          @key = key
          @size_key = size_key
        end

        # @param query [Hash]         Query of the page just read
        # @param items [Array]        Items of this page
        # @param count [Integer]      Number of items read, all pages
        # @param total [Integer, nil] Total number of items
        # @return [Hash, nil]
        def next_query(query, items:, count:, total:, **)
          return if items.empty? || (total.nil? ? items.length < query[@size_key].to_i : count >= total)
          query.merge(@key => query[@key].to_i + step(items))
        end
      end

      # Page number (the first one is given in the query), total in a header
      class Page < Position
        # @param total_header [String, nil] Header with the total number of items, `nil`: none
        def initialize(total_header: nil)
          super('page', 'per_page')
          @total_header = total_header
        end

        def total(_data, http) = @total_header && http[@total_header]&.to_i

        private

        def step(_items) = 1
      end

      # Offset of the first item, total in the body
      class Offset < Position
        def initialize(key = 'offset', size_key = 'limit') = super

        def total(data, _http) = data['total_count']

        private

        def step(items) = items.length
      end

      # The answer gives a token for the next page: ends without token, or if it does not change. A page may be empty before the end.
      class Token
        # @param key [String] Query parameter: token of the page
        # @yieldparam data [Object] Body of the answer
        # @yieldparam http [Object] HTTP response
        # @yieldreturn [String, nil] Token of the next page
        def initialize(key = 'iteration_token', &next_token)
          @key = key
          @next_token = next_token
        end

        def total(_data, _http) = nil

        # @return [Hash, nil] See `Position#next_query`
        def next_query(query, data:, http:, **)
          token = @next_token.call(data, http)
          query.merge(@key => token) unless token.nil? || token.empty? || token.eql?(query[@key])
        end
      end
    end
  end
end
