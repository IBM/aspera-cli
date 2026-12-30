# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'

module Aspera
  # Keep data in the memory of the process: same interface as `PersistencyFolder`, nothing is written on the file system.
  # Used by several threads.
  class PersistencyMemory
    # Value and time of the last save
    Item = Struct.new(:value, :saved_at)
    private_constant :Item

    def initialize
      @items = {}
      @mutex = Mutex.new
      # Lock of each item, see {#synchronize}
      @item_locks = {}
    end

    # Get value of an item
    # @param object_id [String] Identifier of the item
    # @return [String, nil] Value, or `nil` if not found
    def get(object_id) = @mutex.synchronize { @items[object_id]&.value }

    # Set value of an item
    # @param object_id [String] Identifier of the item
    # @param value     [String] Value
    # @return [nil]
    def put(object_id, value)
      Aspera.assert_type(value, String)
      @mutex.synchronize { @items[object_id] = Item.new(value.dup.freeze, Time.now) }
      nil
    end

    # Delete an item
    # @param object_id [String] Identifier of the item
    # @return [nil]
    def delete(object_id)
      @mutex.synchronize { @items.delete(object_id) }
      nil
    end

    # Execute the block while no other thread does it for the same item
    # @param object_id [String] Identifier of the item
    # @return [Object] Result of the block
    def synchronize(object_id, &block)
      @mutex.synchronize { @item_locks[object_id] ||= Mutex.new }.synchronize(&block)
    end

    # Delete the items of a category, optionally older than a given age, or selected by a block
    # @param persist_category [String]       Prefix of the identifiers of the category
    # @param max_age_seconds  [Integer, nil] If set, only delete items older than this many seconds
    # @yieldparam value    [String] Value
    # @yieldparam saved_at [Time]   Time of the last save
    # @yieldreturn [Boolean] `true` to delete the item
    # @return [Array<String>] Identifiers of the deleted items
    def garbage_collect(persist_category, max_age_seconds = nil)
      now = Time.now
      garbage = items_of(persist_category).select do |_id, item|
        (max_age_seconds.nil? || now - item.saved_at > max_age_seconds) && (!block_given? || yield(item.value, item.saved_at))
      end
      # An item saved again in the meantime is kept
      @mutex.synchronize { garbage.each { |id, item| @items.delete(id) if @items[id].equal?(item) } }
      garbage.keys
    end

    # @param persist_category [String] Prefix of the identifiers of the category
    # @return [Hash{String => String}] Values of the category, by identifier
    def current_items(persist_category) = items_of(persist_category).transform_values(&:value)

    private

    # @return [Hash{String => Item}] Copy of the items of a category
    def items_of(persist_category) = @mutex.synchronize { @items.select { |id, _| id.start_with?(persist_category) } }
  end
end
