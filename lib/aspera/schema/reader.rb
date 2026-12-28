# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../assert'

module Aspera
  # base class for plugins modules
  module Schema
    # JSON schema reader
    class Reader
      # Keys of a schema node that provide properties
      PROPERTY_SOURCES = %w[properties allOf oneOf].freeze
      # End of sentence in a description: a period, not of `e.g.` or `i.e.`, followed by a word not in lower case
      REGEX_SENTENCE_END = /(?<!\be\.g|\bi\.e)\.\s+(?=[^a-z])/
      private_constant :PROPERTY_SOURCES, :REGEX_SENTENCE_END

      attr_reader :current

      class << self
        # @param text [String, nil] description, e.g. of a schema node
        # @return [String, nil] first sentence of its first line, without final period, `nil` if empty
        def first_sentence(text)
          line = text.to_s.lines.first.to_s.strip.tr("\t", ' ').split(REGEX_SENTENCE_END).first.to_s.delete_suffix('.')
          line.empty? ? nil : line
        end

        # @param node [Hash] schema node
        # @return [String, nil] one line for help: its `title`, else the first sentence of its `description`
        def summary(node)
          first_sentence(node['title'] || node['description'])
        end

        # Build a synthetic Reader from an OAS `parameters` array (entries with `in: query`).
        # Produces a JSON Schema object whose `properties` map each query param name to its schema,
        # with the OAS-level `description` and `required` merged in.
        # @param params [Array<Hash>] raw OAS parameter objects (may contain path/header params too)
        # @param root   [Hash, nil]   OpenAPI document, for the `$ref` in the schemas of parameters
        # @return [Reader]
        def from_query_params(params, root = nil)
          properties = {}
          required_names = []
          params.each do |param|
            next unless param['in'] == 'query'
            name = param['name']
            prop = (param['schema'] || {}).dup
            prop['description'] = param['description'] if param['description'] && !prop.key?('description')
            properties[name] = prop
            required_names << name if param['required']
          end
          synthetic = {'type' => 'object', 'properties' => properties}
          synthetic['required'] = required_names unless required_names.empty?
          new(root || synthetic, synthetic)
        end
      end

      # Shortcut to access current value at path
      # @param key [String] path element
      # @return [Hash, Array, String, Integer] current value at path
      def [](key)
        @current[key]
      end

      # Find sub path relative to current
      # Honors $ref
      def dig(*path)
        current = @current
        path.each do |p|
          Aspera.assert(current.key?(p)) { "schema: #{p} in #{path}" }
          current = current[p]
          Aspera.assert_type(current, Hash) { 'schema' }
          if current.key?('$ref')
            ref = current['$ref']
            Aspera.assert(ref.start_with?('#/')) { "schema $ref must start with '#/': #{ref}" }
            current = @root.dig(*ref[2..].split('/'))
            Aspera.assert_type(current, Hash) { "schema #{ref}" }
          end
        end
        Reader.new(@root, current)
      end

      # Resolve a $ref string to a Reader
      def resolve_ref(ref)
        Aspera.assert(ref.start_with?('#/')) { "schema $ref must start with '#/': #{ref}" }
        Reader.new(@root, @root.dig(*ref[2..].split('/')))
      end

      # Types of a value of the structure, in all the variants of the schema (`oneOf`, `anyOf`, e.g. parameters of each transfer agent).
      # @param keys [Array<String>] Path of the value: name of a property, or index in an array
      # @return [Array<String>, nil] JSON types, without `null`, e.g. `["string", "integer"]`, `nil` if the schema does not tell
      def key_types(keys)
        nodes = keys.reduce(all_nodes(@current)) { |parents, key| child_nodes(parents, key).flat_map { |node| all_nodes(node) } }
        types = nodes.flat_map { |node| Array(node['type']) }.uniq - ['null']
        types unless types.empty?
      end

      # Read schema from file or from cache
      # @param root [Hash] root schema
      # @param current [Hash, nil] current position in
      # @return [Hash, nil] schema
      def initialize(root, current = nil)
        @root = root
        @current = current || root
      end

      # Recursively traverse schema properties with a block.
      # If the current node has `oneOf`, each variant is traversed in turn and
      # `on_variant` is called (if given) before each variant's properties.
      # @param prefix          [String] Prefix for property names (e.g., 'parent.child.')
      # @param on_variant      [Proc, nil] Called with the variant Reader before its properties
      # @param parent_required [Array<String>] Names required by the enclosing `oneOf` or `allOf` node
      # @yield [property_schema, name, full_name, required] Yields property info to block
      # @yieldparam property_schema [Reader] Schema reader for this property
      # @yieldparam name [String] Property name
      # @yieldparam full_name [String] Full property name with prefix
      # @yieldparam required [Boolean] `true` if listed in `required` of its object, or of the `oneOf` or `allOf` node that includes it
      # @return [nil]
      def each_property(prefix = '', on_variant: nil, parent_required: [], &block)
        required_names = parent_required + Array(@current['required'])
        if @current.key?('oneOf')
          # Build reverse map: $ref -> discriminant value, from discriminator.mapping if present
          discriminant_by_ref = {}
          if @current.dig('discriminator', 'mapping').is_a?(Hash)
            @current['discriminator']['mapping'].each do |value, ref|
              discriminant_by_ref[ref] = value
            end
          end
          discriminant_property = @current.dig('discriminator', 'propertyName')
          # Properties common to the variants, except the selector, given with each variant (`on_variant`)
          each_listed_property(prefix, on_variant, required_names, except: discriminant_property, &block) if @current.key?('properties')
          @current['oneOf'].each do |variant_node|
            ref = variant_node['$ref']
            variant_reader = ref ? resolve_ref(ref) : Reader.new(@root, variant_node)
            discriminant_value = ref ? discriminant_by_ref[ref] : nil
            on_variant&.call(variant_reader, discriminant_property, discriminant_value)
            variant_reader.each_property(prefix, on_variant: on_variant, parent_required: required_names, &block)
          end
          return
        end
        if @current.key?('allOf')
          # Merge all branches: each branch contributes its properties (no variants).
          # A property is listed once, with its first declaration: a later one may be empty,
          # only to allow the property under `additionalProperties: false`.
          # A property is required if any branch requires it.
          branches = @current['allOf'].map { |branch_node| branch_reader(branch_node) }
          required_names += branches.flat_map { |branch| Array(branch.current['required']) }
          listed = Set.new
          branches.each do |branch|
            # A branch may only constrain properties of other branches, e.g. with `required`
            next unless PROPERTY_SOURCES.any? { |key| branch.current.key?(key) }
            branch.each_property(prefix, on_variant: on_variant, parent_required: required_names) do |property_schema, name, full_name, required|
              yield(property_schema, name, full_name, required) if listed.add?(full_name)
            end
          end
          return
        end
        each_listed_property(prefix, on_variant, required_names, &block)
      end

      # Properties listed in `properties` of the current node, and recursively their own properties.
      # @param prefix         [String]        Prefix for property names
      # @param on_variant     [Proc, nil]     See `each_property`
      # @param required_names [Array<String>] Names of required properties
      # @param except         [String, nil]   Name of a property not to list
      # @return [nil]
      def each_listed_property(prefix, on_variant, required_names, except: nil, &block)
        properties = dig('properties')
        properties.current.each_key do |name|
          next if name.eql?(except)
          property_full_name = "#{prefix}#{name}"
          property_schema = properties.dig(name)
          node = property_schema.current

          # Yield current property to block
          yield(property_schema, name, property_full_name, required_names.include?(name))

          # Recursively process nested structures (`type` is a list for a nullable value, e.g. `[array, 'null']`)
          types = Array(node['type'])
          property_schema.each_property("#{property_full_name}.", on_variant: on_variant, &block) if types.include?('object') && node['properties']
          if types.include?('array') && node['items']
            array_item_schema = property_schema.dig('items')
            array_item_schema.each_property("#{property_full_name}[].", on_variant: on_variant, &block) if array_item_schema.current['properties']
          end
          # allOf without explicit type: object — recurse to merge all branches
          property_schema.each_property("#{property_full_name}.", on_variant: on_variant, &block) if node['allOf']
        end
        nil
      end
      private :each_listed_property

      # Convert this schema to a flat array of field descriptors.
      # Returns raw semantic fields with no ANSI or formatting, suitable for
      # JSON/YAML output or MCP consumption. An AI or script can use the result
      # directly to build a valid payload.
      #
      # Each Hash entry contains:
      #   name        [String]  dot/bracket-path of the field (e.g. "recipients[].name")
      #   type        [String]  JSON type string (e.g. "string", "boolean", "Array[object]")
      #   required    [Boolean] true when the field is in its immediate parent's required list
      #   description [String]  human description (may contain Markdown **bold** / `code`)
      #   default     [Object]  (optional) default value as native Ruby type
      #   enum        [Array]   (optional) list of allowed string values
      #   complete    [String]  (optional) kind of value proposed by shell completion (`x-cli-complete`), e.g. `file`
      #
      # @return [Array<Hash>]
      def to_rows
        rows = []
        collect_rows(rows, self, '')
        rows
      end

      private

      # @param node [Hash]        Schema node
      # @param seen [Array<Hash>] Nodes found: a schema can refer to itself
      # @return [Array<Hash>] The node, and the nodes it is made of (`$ref`, `allOf`) or can be (`oneOf`, `anyOf`)
      def all_nodes(node, seen = [])
        return seen if !node.is_a?(Hash) || seen.any? { |other| other.equal?(node) }
        seen.push(node)
        all_nodes(resolve_ref(node['$ref']).current, seen) if node['$ref']
        %w[allOf oneOf anyOf].each { |key| node[key]&.each { |branch| all_nodes(branch, seen) } }
        seen
      end

      # @param parents [Array<Hash>] Nodes of a structure, see `all_nodes`
      # @param key     [String]      Name of a property, or index in an array
      # @return [Array<Hash>] Nodes of the property (in each variant), else of the items of an array, or of the properties not listed
      def child_nodes(parents, key)
        listed = parents.filter_map { |node| node.dig('properties', key) }
        return listed unless listed.empty?
        others = parents.map { |node| node['additionalProperties'] }
        others += parents.map { |node| node['items'] } if key.match?(/\A\d+\z/)
        others.grep(Hash)
      end

      # @param node [Hash] Branch of `allOf` or `oneOf`
      # @return [Reader] Reader on the branch, with `$ref` resolved
      def branch_reader(node)
        node['$ref'] ? resolve_ref(node['$ref']) : Reader.new(@root, node)
      end

      # Recursively collect rows from a schema node, passing each property's own
      # parent `required` array so that only direct-parent membership is checked.
      # Branches of `allOf` are merged: a property is listed once, with its first declaration.
      def collect_rows(rows, reader, prefix)
        reader.current['allOf']&.each do |branch_node|
          branch_rows = []
          collect_rows(branch_rows, branch_reader(branch_node), prefix)
          listed = rows.to_set { |row| row['name'] }
          rows.concat(branch_rows.reject { |row| listed.include?(row['name']) })
        end
        return unless reader.current.key?('properties')
        parent_required = Set.new(Array(reader.current['required']))
        props_reader = reader.dig('properties')
        props_reader.current.each_key do |name|
          prop_reader  = props_reader.dig(name)
          node         = prop_reader.current
          full_name    = "#{prefix}#{name}"
          type_val =
            if node['type'].is_a?(Array)
              node['type'].join(', ')
            elsif node['type'].eql?('array') && node.dig('items', 'type').is_a?(String)
              "Array[#{node.dig('items', 'type')}]"
            else
              node['type'].to_s
            end
          row = {
            'name'        => full_name,
            'type'        => type_val,
            'required'    => parent_required.include?(name),
            'description' => node['description'].to_s
          }
          row['default'] = node['default'] if node.key?('default')
          row['enum']    = node['enum']    if node.key?('enum')
          row['complete'] = node['x-cli-complete'] if node.key?('x-cli-complete')
          rows << row
          # Recurse into nested object or array-of-objects (`type` is a list for a nullable value)
          types = Array(node['type'])
          collect_rows(rows, prop_reader, "#{full_name}.") if types.include?('object') && node['properties']
          if types.include?('array') && node['items']
            item_reader = prop_reader.dig('items')
            collect_rows(rows, item_reader, "#{full_name}[].") if item_reader.current['properties']
          end
          collect_rows(rows, prop_reader, "#{full_name}.") if node['allOf']
        end
      end
    end
  end
end
