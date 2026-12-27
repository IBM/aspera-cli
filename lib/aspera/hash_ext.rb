# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  # Methods added to `Hash`, only in the files that activate them with: `using Aspera::HashExt`
  # Class `Hash` is not changed: an application that uses the library may have its own methods of the same name (e.g. Rails, whose `deep_merge` takes a block).
  module HashExt
    refine ::Hash do
      # Recursively merge another hash, with nested hashes merged deeply
      # @param second [Hash] Hash to merge into self
      # @return [Hash] New merged hash
      def deep_merge(second)
        merge(second) { |_key, v1, v2| v1.is_a?(::Hash) && v2.is_a?(::Hash) ? v1.deep_merge(v2) : v2 }
      end

      # Recursively merge another hash in-place, with nested hashes merged deeply
      # @param second [Hash] Hash to merge into self
      # @return [Hash] self
      def deep_merge!(second)
        merge!(second) { |_key, v1, v2| v1.is_a?(::Hash) && v2.is_a?(::Hash) ? v1.deep_merge!(v2) : v2 }
      end

      # Recursively iterate through hash and execute block on leaf values
      # @param memory [Object, nil] Optional memory object passed to block
      # @yieldparam hash [Hash] The current hash
      # @yieldparam key [Object] The current key
      # @yieldparam value [Object] The current value (non-Hash)
      # @yieldparam memory [Object, nil] The memory object
      def deep_do(memory = nil, &block)
        each do |key, value|
          if value.is_a?(::Hash)
            value.deep_do(memory, &block)
          else
            yield(self, key, value, memory)
          end
        end
      end

      # @return [Hash] New hash with keys converted to `Symbol`
      def symbolize_keys = transform_keys(&:to_sym)

      # Convert the keys to `Symbol` in-place
      # @return [Hash] self
      def symbolize_keys! = transform_keys!(&:to_sym)

      # @return [Hash] New hash with keys converted to `String`
      def stringify_keys = transform_keys(&:to_s)

      # Convert the keys to `String` in-place
      # @return [Hash] self
      def stringify_keys! = transform_keys!(&:to_s)
    end
  end
end
