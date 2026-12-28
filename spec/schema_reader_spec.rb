# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/assert'
require_relative '../lib/aspera/schema/reader'

RSpec.describe(Aspera::Schema::Reader) do
  describe '.from_query_params' do
    let(:params) do
      [
        {
          'name'        => 'status',
          'in'          => 'query',
          'description' => 'Filter by package status.',
          'required'    => false,
          'schema'      => {'type' => 'string', 'enum' => %w[completed pending]}
        },
        {
          'name'        => 'per_page',
          'in'          => 'query',
          'description' => 'Number of results per page.',
          'required'    => false,
          'schema'      => {'type' => 'integer'}
        },
        {
          'name'        => 'mandatory_param',
          'in'          => 'query',
          'description' => 'A required param.',
          'required'    => true,
          'schema'      => {'type' => 'string'}
        },
        {
          'name'   => 'path_param',
          'in'     => 'path',
          'schema' => {'type' => 'string'}
        }
      ]
    end

    subject(:reader) { described_class.from_query_params(params) }

    it 'returns a Reader instance' do
      expect(reader).to(be_a(described_class))
    end

    it 'builds a synthetic object schema' do
      expect(reader.current['type']).to(eq('object'))
    end

    it 'includes only in:query params as properties' do
      expect(reader.current['properties'].keys).to(contain_exactly('status', 'per_page', 'mandatory_param'))
    end

    it 'excludes in:path params' do
      expect(reader.current['properties']).not_to(have_key('path_param'))
    end

    it 'copies the schema type into each property' do
      expect(reader.current['properties']['status']['type']).to(eq('string'))
      expect(reader.current['properties']['per_page']['type']).to(eq('integer'))
    end

    it 'copies enum values into the property schema' do
      expect(reader.current['properties']['status']['enum']).to(eq(%w[completed pending]))
    end

    it 'copies OAS-level description into the property when schema has none' do
      expect(reader.current['properties']['status']['description']).to(eq('Filter by package status.'))
    end

    it 'lists required param names in the required array' do
      expect(reader.current['required']).to(eq(['mandatory_param']))
    end

    it 'omits the required key when no params are required' do
      optional_only = params.reject { |p| p['required'] }
      r = described_class.from_query_params(optional_only)
      expect(r.current).not_to(have_key('required'))
    end

    it 'works with each_property (traversable by Schema::Documentation)' do
      names = []
      reader.each_property { |_schema, name, _full| names << name }
      expect(names).to(contain_exactly('status', 'per_page', 'mandatory_param'))
    end

    context 'when schema has its own description' do
      let(:params_with_schema_desc) do
        [{
          'name'        => 'q',
          'in'          => 'query',
          'description' => 'OAS-level description',
          'required'    => false,
          'schema'      => {'type' => 'string', 'description' => 'Schema-level description'}
        }]
      end

      it 'keeps the schema-level description (does not overwrite it)' do
        r = described_class.from_query_params(params_with_schema_desc)
        expect(r.current['properties']['q']['description']).to(eq('Schema-level description'))
      end
    end

    context 'with an empty list' do
      it 'returns a reader with no properties' do
        r = described_class.from_query_params([])
        expect(r.current['properties']).to(be_empty)
        expect(r.current).not_to(have_key('required'))
      end
    end

    it 'follows $ref of a parameter in the document' do
      document = {'components' => {'schemas' => {'kind' => {'type' => 'string', 'enum' => %w[a b]}}}}
      param = [{'name' => 'kind', 'in' => 'query', 'schema' => {'$ref' => '#/components/schemas/kind'}}]
      fields = []
      described_class.from_query_params(param, document).each_property { |schema, _name, full, _required| fields.push([full, schema.current['enum']]) }
      expect(fields).to(eq([['kind', %w[a b]]]))
      expect { described_class.from_query_params(param).each_property { nil } }.to(raise_error(Aspera::AssertError, %r{schema #/components/schemas/kind}))
    end
  end

  describe '#each_property' do
    let(:root) do
      {
        'components' => {
          'schemas' => {
            'Address' => {'type' => 'object', 'properties' => {'city' => {'type' => 'string'}}},
            'Cat'     => {'title' => 'A cat', 'properties' => {'meow' => {'type' => 'boolean'}}},
            'Dog'     => {'properties' => {'bark' => {'type' => 'boolean'}}}
          }
        },
        'type'       => 'object',
        'properties' => {
          'address' => {'$ref' => '#/components/schemas/Address'},
          'pet'     => {
            'oneOf'         => [
              {'$ref' => '#/components/schemas/Cat'},
              {'$ref' => '#/components/schemas/Dog'},
              {'properties' => {'other' => {'type' => 'string'}}}
            ],
            'discriminator' => {'propertyName' => 'kind', 'mapping' => {'cat' => '#/components/schemas/Cat', 'dog' => '#/components/schemas/Dog'}}
          },
          'both'    => {
            'allOf' => [
              {'$ref' => '#/components/schemas/Address'},
              {'properties' => {'zip' => {'type' => 'string'}}}
            ]
          }
        }
      }
    end

    subject(:reader) { described_class.new(root) }

    def full_names(reader)
      names = []
      reader.each_property { |_schema, _name, full| names << full }
      names
    end

    it 'follows $ref when digging' do
      expect(reader.dig('properties', 'address').current).to(eq(root['components']['schemas']['Address']))
    end

    it 'rejects $ref outside of document' do
      bad = described_class.new({'properties' => {'x' => {'$ref' => 'other.json#/x'}}})
      expect { bad.dig('properties', 'x') }.to(raise_error(Aspera::AssertError, /must start with/))
      expect { bad.resolve_ref('other.json#/x') }.to(raise_error(Aspera::AssertError, /must start with/))
    end

    it 'traverses $ref, allOf branches and nested objects' do
      expect(full_names(reader)).to(eq(%w[address address.city pet both both.city both.zip]))
    end

    it 'traverses each oneOf variant with its discriminant value' do
      variants = []
      names = []
      reader.dig('properties', 'pet').each_property(
        on_variant: ->(variant, property, value) { variants << [variant.current['title'], property, value] }
      ) { |_schema, name, _full| names << name }
      expect(names).to(eq(%w[meow bark other]))
      expect(variants).to(eq([['A cat', 'kind', 'cat'], [nil, 'kind', 'dog'], [nil, 'kind', nil]]))
    end

    it 'traverses oneOf without discriminator' do
      no_disc = described_class.new({'oneOf' => [{'properties' => {'a' => {}}}, {'properties' => {'b' => {}}}]})
      values = []
      no_disc.each_property(on_variant: ->(_variant, property, value) { values << [property, value] }) { |*_| nil }
      expect(values).to(eq([[nil, nil], [nil, nil]]))
    end

    it 'traverses nullable objects and arrays (type list)' do
      nullable = described_class.new({
        'properties' => {
          'owner' => {'type' => %w[object null], 'properties' => {'name' => {'type' => 'string'}}},
          'items' => {'type' => %w[array null], 'items' => {'properties' => {'id' => {'type' => 'string'}}}}
        }
      })
      expect(full_names(nullable)).to(eq(%w[owner owner.name items items[].id]))
    end

    it 'lists once a property declared again in a later allOf branch' do
      redeclared = described_class.new(root.merge(
        'allOf' => [
          {'$ref' => '#/components/schemas/Address'},
          {'additionalProperties' => false, 'properties' => {'city' => {}, 'zip' => {'type' => 'string'}}}
        ]
      ))
      schemas = {}
      redeclared.each_property { |schema, _name, full| (schemas[full] ||= []) << schema.current }
      expect(schemas.keys).to(eq(%w[city zip]))
      expect(schemas['city']).to(eq([{'type' => 'string'}]))
    end

    describe 'required flag' do
      def required_flags(reader)
        flags = {}
        reader.each_property { |_schema, _name, full, required| flags[full] = required }
        flags
      end

      it 'is set from required of the parent object only' do
        nested = described_class.new({
          'required'   => ['owner'],
          'properties' => {
            'owner' => {'type' => 'object', 'required' => ['name'], 'properties' => {'name' => {}, 'owner' => {}}},
            'note'  => {}
          }
        })
        expect(required_flags(nested)).to(eq({'owner' => true, 'owner.name' => true, 'owner.owner' => false, 'note' => false}))
      end

      it 'is set when any allOf branch, or the allOf node, requires the property' do
        all_of = described_class.new({
          'required' => ['zip'],
          'allOf'    => [
            {'properties' => {'city' => {}, 'zip' => {}, 'street' => {}}},
            {'required' => ['city']}
          ]
        })
        expect(required_flags(all_of)).to(eq({'city' => true, 'zip' => true, 'street' => false}))
      end

      it 'is set when the oneOf node requires the property' do
        one_of = described_class.new({
          'required' => ['kind'],
          'oneOf'    => [
            {'properties' => {'kind' => {}, 'meow' => {}}},
            {'required' => ['bark'], 'properties' => {'kind' => {}, 'bark' => {}}}
          ]
        })
        flags = []
        one_of.each_property { |_schema, name, _full, required| flags << [name, required] }
        expect(flags).to(eq([['kind', true], ['meow', false], ['kind', true], ['bark', true]]))
      end
    end
  end

  describe '#to_rows' do
    subject(:rows) do
      described_class.new({
        'required'   => ['id'],
        'properties' => {
          'id'    => {'type' => %w[string integer], 'description' => 'Identifier'},
          'owner' => {'type' => 'object', 'properties' => {'name' => {'type' => 'string', 'default' => 'me'}}},
          'tags'  => {'type' => 'array', 'items' => {'type' => 'string'}, 'enum' => %w[a b]}
        }
      }).to_rows
    end

    it 'lists fields with union types, nested objects, defaults and enums' do
      expect(rows).to(eq([
        {'name' => 'id', 'type' => 'string, integer', 'required' => true, 'description' => 'Identifier'},
        {'name' => 'owner', 'type' => 'object', 'required' => false, 'description' => ''},
        {'name' => 'owner.name', 'type' => 'string', 'required' => false, 'description' => '', 'default' => 'me'},
        {'name' => 'tags', 'type' => 'Array[string]', 'required' => false, 'description' => '', 'enum' => %w[a b]}
      ]))
    end

    it 'recurses into nullable objects and arrays (type list)' do
      nullable_rows = described_class.new({
        'properties' => {
          'owner' => {'type' => %w[object null], 'properties' => {'name' => {'type' => 'string'}}},
          'items' => {'type' => %w[array null], 'items' => {'properties' => {'id' => {'type' => 'string'}}}}
        }
      }).to_rows
      expect(nullable_rows.map { |row| [row['name'], row['type']] }).to(eq([
        ['owner', 'object, null'], ['owner.name', 'string'], ['items', 'array, null'], ['items[].id', 'string']
      ]))
    end

    it 'merges allOf branches, a property once with its first declaration' do
      all_of_rows = described_class.new({
        'components' => {'schemas' => {'Base' => {'required' => ['url'], 'properties' => {'url' => {'type' => 'string'}}}}},
        'allOf'      => [
          {'$ref' => '#/components/schemas/Base'},
          {'properties' => {'url' => {}, 'script' => {'type' => 'string'}}}
        ]
      }).to_rows
      expect(all_of_rows.map { |row| [row['name'], row['type'], row['required']] }).to(eq([
        ['url', 'string', true], ['script', 'string', false]
      ]))
    end
  end

  describe '#key_types' do
    let(:reader) do
      described_class.new({
        'components' => {
          'schemas' => {
            'Node'   => {'properties' => {'password' => {'type' => 'string'}, 'speed' => {'type' => 'integer'}, 'node' => {'$ref' => '#/components/schemas/Node'}}},
                    'Direct' => {'allOf' => [{'properties' => {'speed' => {'type' => %w[string null]}}}, {'properties' => {'speed' => {}}}]}
          }
        },
        'properties' => {
          'agent'  => {'type' => 'string'},
          'any'    => {'description' => 'Any type'},
          'list'   => {'type' => 'array', 'items' => {'type' => 'number'}},
          'expiry' => {'oneOf' => [{'type' => 'integer'}, {'type' => 'boolean'}]},
          'free'   => {'type' => 'object', 'properties' => {'a' => {'type' => 'integer'}}, 'additionalProperties' => {'type' => 'string'}}
        },
        'oneOf'      => [{'$ref' => '#/components/schemas/Node'}, {'$ref' => '#/components/schemas/Direct'}]
      })
    end

    it 'gives the types of a key, in all the variants' do
      expected = {
        'agent' => %w[string], 'password' => %w[string], 'speed' => %w[integer string], 'expiry' => %w[integer boolean],
        'node.node.password' => %w[string], 'list' => %w[array], 'list.0' => %w[number], 'free.a' => %w[integer], 'free.b' => %w[string]
      }
      expect(expected.keys.to_h { |path| [path, reader.key_types(path.split('.'))] }).to(eq(expected))
    end

    it 'is nil when the schema does not tell' do
      expect(%w[any unknown agent.x list.x unknown.x].map { |path| reader.key_types(path.split('.')) }).to(all(be_nil))
    end
  end

  describe '.first_sentence' do
    it 'gives the first sentence of the first line, without final period' do
      expect(described_class.first_sentence("Output format.\nSecond line.")).to(eq('Output format'))
      expect(described_class.first_sentence('Maximum time to wait for data. (Net::HTTP) A duration.')).to(eq('Maximum time to wait for data'))
      expect(described_class.first_sentence('One sentence. Two sentences.')).to(eq('One sentence'))
    end

    it 'does not end a sentence at e.g. or i.e., nor before a lower case word' do
      expect(described_class.first_sentence('Folder, e.g. certificate, i.e. Something. End.')).to(eq('Folder, e.g. certificate, i.e. Something'))
      expect(described_class.first_sentence('Version 1.2 and v. two. End.')).to(eq('Version 1.2 and v. two'))
    end

    it 'is nil for an empty text' do
      expect(described_class.first_sentence(nil)).to(be_nil)
      expect(described_class.first_sentence('')).to(be_nil)
    end
  end

  describe '.summary' do
    it 'is the title, else the first sentence of the description' do
      expect(described_class.summary({'title' => 'Short.', 'description' => "- `a`: list.\n- `b`."})).to(eq('Short'))
      expect(described_class.summary({'description' => 'Long text. More.'})).to(eq('Long text'))
      expect(described_class.summary({})).to(be_nil)
    end
  end
end
