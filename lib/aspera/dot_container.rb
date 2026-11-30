# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'

module Aspera
  # Convert dotted-path to/from nested Hash/Array container
  class DotContainer
    class << self
      # Insert extended value `value` into struct `result` at `path`
      # @param path   [Array<String>] Path in container
      # @param value  [Object]        Value to insert in deep container
      # @param result [nil, Hash, Array] Current container to use (or nil to create a new one)
      # @return [Hash, Array] Container
      def dotted_to_container(path, value, result = nil)
        Aspera.assert_array_all(path, String)
        # Typed keys
        keys = path.map { |k| int_or_string(k) }
        # Create, or re-use first level container
        current = (result ||= new_hash_or_array_from_key(keys.first))
        # walk the path, and create sub-containers if necessary
        keys.each_cons(2) do |k, next_k|
          array_requires_integer_index!(current, k)
          current = (current[k] ||= new_hash_or_array_from_key(next_k))
        end
        # Assign value at last index
        array_requires_integer_index!(current, keys.last)
        current[keys.last] = value
        result
      end

      private

      # Convert `String` to `Integer`, or keep `String` if not `Integer`
      def int_or_string(value)
        Integer(value, exception: false) || value
      end

      # Assert that if `container` is an `Array`, then `index` is an `Integer`
      # @param container [Hash, Array]
      # @param index     [String, Integer]
      def array_requires_integer_index!(container, index)
        Aspera.assert(container.is_a?(Hash) || index.is_a?(Integer), 'Using String index when Integer index used previously')
      end

      # Create a new `Hash` or `Array` depending on type of `key`
      def new_hash_or_array_from_key(key)
        key.is_a?(Integer) ? [] : {}
      end
    end

    # @param container [Hash,Array] Container object
    def initialize(container)
      Aspera.assert_type(container, Hash)
      # tail (pop,push) contains the next element to display
      # elements are [path, value]
      @stack = container.empty? ? [] : [[[], container]]
    end

    # Convert nested Hash/Array container to dotted-path Hash
    # A `nil` value is kept (displayed as `<null>`), an empty `Hash` or `Array` is kept as is.
    # @return [Hash] Dotted-path Hash
    def to_dotted
      result = {}
      until @stack.empty?
        # path: Array, current: Array or Hash or other
        path, current = @stack.pop
        key = path.join(SEPARATOR)
        # empty things are left intact
        if current.respond_to?(:empty?) && current.empty?
          result[key] = current
          next
        end
        case current
        when Hash
          add_elements(path, current)
        when Array
          # Array has no nested structures: list of Strings
          if current.none? { |i| i.is_a?(Array) || i.is_a?(Hash) }
            result[key] = current.map(&:to_s)
          # Array of Hashes with only 'name' keys: list of Strings
          elsif current.all? { |i| i.is_a?(Hash) && i.keys == ['name'] }
            result[key] = current.map { |i| i['name'] }
          # Array of Hashes with only 'name' and 'value' keys: Hash of key/values
          elsif current.all? { |i| i.is_a?(Hash) && i.key?('name') && i.key?('value') && i.length <= 3 }
            # if there is an extra key, other than 'name' and 'value', insert that key as is
            add_elements(path, current.flat_map { |h| h.except('name', 'value').to_a })
            # Insert name/value pairs as Hash
            add_elements(path, current.to_h { |h| h.values_at('name', 'value') })
          else
            add_elements(path, current.each_with_index.map { |v, i| [i, v] })
          end
        else
          # Scalar value, including `nil`
          result[key] = current
        end
      end
      result
    end

    private

    # Add elements of enumerator to the @stack, in reverse order
    def add_elements(path, enum)
      enum.reverse_each do |key, value|
        @stack.push([path + [key.to_s], value])
      end
      nil
    end

    # Dot-path separator: `.`
    SEPARATOR = '.'
  end
end
