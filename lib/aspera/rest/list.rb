# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'parameters'
require_relative 'paging'
require_relative '../mime'
require_relative '../assert'
require_relative '../log'

module Aspera
  module Rest
    # List and lookup methods for Rest::Client
    # To be included in classes inheriting Rest::Client that require those methods.
    module List
      # `max`: special query parameter: max number of items for list command
      MAX_ITEMS = 'max'
      # `pmax`: special query parameter: max number of pages for list command
      MAX_PAGES = 'pmax'

      # Maximum number of partial matches given in an error
      MAX_PARTIAL_MATCHES = 5
      private_constant :MAX_PARTIAL_MATCHES

      # Find an entity by the exact value of a field, without regard to case, with the search of the API (parameter `q`).
      # The search gives also partial matches, on several fields: they are never taken, even a single one, but given in the error.
      #
      # @param entity [String] Path of entity in API
      # @param value  [String] Value of field of searched entity
      # @param field  [String, Array<String>] Field compared with the value; several ones: the first one with a match decides
      # @param query  [Hash]   Optional additional search query parameters
      # @yieldreturn  [Hash]   Entity to use when none matches (e.g. created), without block: error
      # @return [Hash] The entity
      # @raise [EntityNotFound] If no entity matches (without block), or several ones
      def lookup_with_q(entity, value:, field: 'name', query: {})
        Aspera.assert_type(query, Hash) { 'query' }
        fields = Array(field)
        Aspera.assert_array_all(fields, String) { 'field' }
        value = value.to_s
        # All pages: the exact match may follow many partial matches
        found, = read_list(entity, query: query.merge('q' => value))
        fields.each do |name|
          matches = found.select { |item| item[name]&.to_s&.casecmp?(value) }
          # AoC does not allow 2 entities with same case insensitive name, except for some, e.g. packages
          raise EntityNotFound, %Q{#{entity}: Multiple entities with #{name}: "#{value}". Please use the identifier instead.} if matches.length > 1
          return matches.first unless matches.empty?
        end
        message = %Q{No such #{entity}: "#{value}"}
        message = "#{message}, only partial matches: #{List.partial_matches(found, fields)}. Give the exact #{fields.join(' or ')}." unless found.empty?
        raise EntityNotFound, message unless block_given?
        Log.log.warn(message) unless found.empty?
        yield
      end

      # @param items  [Array<Hash>]   Items found by a search
      # @param fields [Array<String>] Fields that identify an item for the user
      # @return [String] First items, and number of other ones
      def partial_matches(items, fields)
        labels = items.first(MAX_PARTIAL_MATCHES).map do |item|
          main, *others = item.values_at(*fields).compact.uniq
          next "id #{item['id']}" if main.nil?
          others.empty? ? main : "#{main} (#{others.join(', ')})"
        end
        others = items.length - labels.length
        "#{labels.join(', ')}#{" and #{others} more" if others.positive?}"
      end

      # Read the pages of a list, with a spinner.
      # @param paging    [Paging::Page, Paging::Offset, Paging::Token] Paging protocol of the API
      # @param query     [Hash, nil]   Query of the first page, not modified. Not sent to the API: `max` (number of items) and `pmax` (number of pages)
      # @param items_key [String, nil] Key of the items in the data, `nil`: the data is the list of items
      # @param into      [Array, nil]  Receives the items of each page, also if a next page fails, `nil`: not kept (the block processes them)
      # @param finish    [Boolean]     `false`: the caller stops the spinner (several lists)
      # @yieldparam  query [Hash] Query of one page
      # @yieldreturn [Array(Object, Object)] Data and HTTP response, i.e. `ret: :both` of `Rest::Client#call`
      # @return [Array(Array, Integer)] Items, and total number of items on the server, `nil` if unknown
      # @raise [ParameterError] If `max` or `pmax` is not a number
      def read_pages(paging, query: nil, items_key: nil, into: [], finish: true)
        query = query.to_h.dup
        max_items, max_pages = [MAX_ITEMS, MAX_PAGES].map { |key| extract_max(query, key) || Float::INFINITY }
        spinner = Parameters.instance.spinner_cb
        count = pages = 0
        total = nil
        action = :success
        until query.nil? || count >= max_items || pages >= max_pages
          spinner.call([count, total].compact.join(' / '))
          data, http = yield(query)
          items = items_key.nil? ? data : data[items_key]
          Aspera.assert_type(items, Array) { 'list of items' }
          into&.concat(items)
          count += items.length
          pages += 1
          total ||= paging.total(data, http)
          query = paging.next_query(query, items: items, count: count, total: total, data: data, http: http)
        end
        into&.pop(count - max_items) if count > max_items
        return into, total
      rescue StandardError
        action = :fail
        raise
      ensure
        # Also when the block leaves the method (`return`, `break`)
        spinner&.call(action: action) if finish || action.eql?(:fail)
      end

      # Remove a maximum from a query: a caller that filters the items applies it after the filter
      # @param query [Hash]   Modified
      # @param key   [String] Special query parameter
      # @return [Integer, nil] Maximum, `nil` if not given
      # @raise [ParameterError] If it is not a number
      def extract_max(query, key = MAX_ITEMS)
        value = query.delete(key)
        value.nil? ? nil : Integer(value)
      rescue ArgumentError, TypeError
        raise ParameterError, "query: #{key} must be an integer: #{value}"
      end

      # Lookup entity by field and value.
      # Extracts a single result from the list returned by the block.
      #
      # @param field  [String] Field to match in the hashes.
      # @param value  [String] Value to match against the field (exact match with `eql?`: case and type sensitive).
      # @param entity [String] Type of entity to lookup (typically, API path, only used for exception)
      # @yieldreturn [Array<Hash>] The list of entities to search (block is mandatory).
      # @return [Hash] The unique matching object.
      # @raise  [EntityNotFound] If 0 or >1 matches are found.
      def lookup_entity_generic(field:, value:, entity:)
        Aspera.assert(block_given?, 'block required for lookup_entity_generic')
        found = yield
        Aspera.assert_array_all(found, Hash)
        found = found.select { |i| i[field].eql?(value) }
        return found.first if found.length.eql?(1)
        raise EntityNotFound, "#{entity} with #{field}=#{value}: #{found.empty? ? 'not found' : "found #{found.length}"}"
      end

      # List and lookup for an API with parameters `offset` and `limit`, and the total number of items in the answer.
      # A client that includes it declares this protocol: `Cli::Plugins::Base#entity_list` reads all pages.
      module LimitOffset
        # Default number of items per page
        PER_PAGE_DEFAULT = 1000
        # Paging protocol
        PAGING = Paging::Offset.new(size: PER_PAGE_DEFAULT)
        private_constant :PER_PAGE_DEFAULT, :PAGING

        # @return [Paging::Offset] See `Client#paging`
        def paging = PAGING

        # See `Client#read_list`
        def read_list(entity, query: nil, items_key: nil)
          list_entities_limit_offset_total_count(entity: entity, items_key: items_key, query: query)
        end

        # Get a (full or partial) list of all entities of a given type.
        # @param entity    [String,Symbol] API endpoint of entity to list
        # @param items_key [String]        Key in the result to get the list of items (Default: same as `entity`)
        # @param query     [Hash,nil]      Additional query parameters
        # @return [Array<(Array<Hash>, Integer)>] items, total_count
        def list_entities_limit_offset_total_count(
          entity:,
          operation: 'GET',
          items_key: nil,
          query: nil
        )
          entity = entity.to_s
          List.read_pages(paging, query: paging.first_query(query.to_h.merge('offset' => 0)), items_key: items_key || paging.items_key(entity)) do |page_query|
            call(operation: operation, subpath: entity, query: page_query, headers: {'Accept' => Mime::JSON}, ret: :both)
          end
        end

        # Lookup an entity id from its name.
        # Uses query `q` if `query` is `:default` and `field` is `name`.
        # @param entity    [String] Type of entity to lookup, by default it is the path, and it is also the field name in result
        # @param value     [String] Value to lookup
        # @param field     [String] Field to match, by default it is `'name'`
        # @param items_key [String] Key in the result to get the list of items (override entity)
        # @param query     [Hash]   Additional query parameters (Default: `:default`)
        def lookup_entity_by_field(entity:, value:, field: 'name', items_key: nil, query: :default)
          if query.eql?(:default)
            Aspera.assert_values(field, ['name']) { 'Default query field' }
            query = {'q'=> value}
          end
          List.lookup_entity_generic(field: field, value: value, entity: entity) { list_entities_limit_offset_total_count(entity: entity, items_key: items_key, query: query).first }
        end
      end

      module_function :read_pages, :extract_max, :lookup_entity_generic, :partial_matches
    end
  end
end
