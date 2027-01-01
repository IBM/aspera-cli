# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../../lib/aspera/rest/open_api'

RSpec.describe(Aspera::Rest::OpenApi::Document) do
  subject(:document) { described_class.new(File.read(File.expand_path('../../fixtures/openapi.yaml', __dir__), encoding: 'UTF-8')) }

  # @return [Array<Array>] Name, location, type, required
  def parameters(name) = document.operation(name)['parameters'].map { |parameter| parameter.values_at('name', 'in', 'type', 'required') }

  # @param operation [Hash] Operation `get` of path `/x`
  # @return [Hash] Its description
  def single(operation, **root) = described_class.new(JSON.generate({openapi: '3.0.3', paths: {'/x': {get: operation}}, **root})).operation('GET /x')

  it 'lists the operations, with their method and path if they have no identifier' do
    expect(document.operations).to(include('listItems' => 'List items', 'getItem' => 'GET /items/{id}', 'DELETE /items/{id}' => 'DELETE /items/{id}'))
    expect(document.operation('get /items/{id}')).to(eq(document.operation('getItem')))
  end

  it 'gives the parameters, with their type' do
    expect(parameters('listItems')).to(eq([
      ['limit', 'query', 'integer', false],
      ['tags', 'query', 'array', false],
      ['ids', 'query', 'array', false],
      ['filter', 'query', 'object', false],
      # Without `Authorization`: it comes from the authentication
      ['X-Request-Id', 'header', 'string', false]
    ]))
    list = document.operation('listItems')['parameters']
    expect(list.map { |parameter| parameter['description'] }).to(eq(['Maximum number. Default: 10.', 'One of: a, b.', nil, nil, nil]))
    expect(list.map { |parameter| parameter['items'] }).to(eq([nil, 'string', 'integer', nil, nil]))
  end

  it 'gives the fields of a body, except those that are read only' do
    expect(parameters('createItem')).to(eq([
      ['name', 'body', 'string', true],
      ['parent', 'body', 'object', false],
      ['size', 'body', 'number', false],
      ['attributes', 'body', 'object', false],
      ['value', 'body', 'string', false]
    ]))
    expect(document.operation('createItem')['parameters'].last).to(include('any' => true))
    expect(document.operation('postForm')['parameters'].map { |parameter| parameter.values_at('name', 'type', 'secret') }).to(eq([['pin', 'string', true], ['tags', 'array', nil]]))
  end

  it 'gives a parameter without name for a body that is not a list of fields' do
    expect(%w[postList putRaw postXml].map { |name| document.operation(name)['parameters'].map { |parameter| parameter.slice('name', 'type', 'file') } }).to(eq([
      [{'name' => '', 'type' => 'array'}],
      [{'name' => '', 'type' => 'string', 'file' => true}],
      [{'name' => '', 'type' => 'string'}]
    ]))
    expect(single({requestBody: {content: {'application/json': {}}}})['parameters']).to(eq([{'name' => '', 'in' => 'body', 'type' => 'object', 'required' => false}]))
  end

  it 'accepts the schemas and the extensions of OpenAPI 3.1' do
    properties = {any: true, never: false, text: {type: 'string', contentEncoding: 'base64', contentMediaType: 'image/png'}, image: {contentMediaType: 'image/png'}}
    fields = ->(media) { single({requestBody: {content: {media => {schema: {properties: properties}}}}})['parameters'].to_h { |parameter| parameter.values_at('name', 'file') } }
    expect(fields.call('multipart/form-data')).to(eq({'any' => nil, 'text' => nil, 'image' => true}))
    expect(fields.call('application/json')).to(eq({'any' => nil, 'text' => nil, 'image' => nil}))
    expect(document.operations.keys).to(all(match(%r{\A\w+\z|\A[A-Z]+ /})))
  end

  it 'requires in a body what all its variants require' do
    variants = [{required: %w[a b], properties: {a: {type: 'string'}, b: {type: 'integer'}}}, {required: %w[a], properties: {a: {type: 'string'}, c: {type: 'boolean'}}}]
    fields = single({requestBody: {required: true, content: {'application/json': {schema: {oneOf: variants}}}}})['parameters'].to_h { |parameter| parameter.values_at('name', 'required') }
    expect(fields).to(eq({'a' => true, 'b' => false, 'c' => false}))
  end

  it 'gives the address and the authentication of the document, but not an address that has variables' do
    operation = document.operation('listItems')
    expect(operation).to(include('server' => 'https://api.example.com/api', 'servers' => ['https://api.example.com/api']))
    expect(operation['security']).to(eq([
      [{'type' => 'oauth2', 'token_urls' => {'clientCredentials' => 'https://api.example.com/oauth/token'}, 'grants' => ['clientCredentials'], 'scopes' => %w[read write]}],
      [{'type' => 'apiKey', 'name' => 'X-Api-Key', 'in' => 'header'}]
    ]))
    public_operation = document.operation('getPublic')
    expect(public_operation).to(include('servers' => ['https://{host}/public'], 'security' => []))
    expect(public_operation).not_to(include('server'))
  end

  it 'completes a relative address with the one of the document' do
    text = JSON.generate({openapi: '3.0.3', servers: [{url: '/v2'}], paths: {'/x': {get: {}}}})
    expect(described_class.new(text, url: 'https://h.example.com/docs/a.json').operation('GET /x')['server']).to(eq('https://h.example.com/v2'))
    expect(described_class.new(text).operation('GET /x')).not_to(include('server'))
  end

  it 'explains what it does not accept, without the content of the file' do
    loop_schemas = {a: {'$ref': '#/components/schemas/b'}, b: {'$ref': '#/components/schemas/a'}}
    json_body = ->(schema) { {requestBody: {content: {'application/json': {schema: schema}}}} }
    {
      -> { described_class.new('private text: [') }                                                                                                           => /\Anot an OpenAPI document: neither JSON nor YAML\z/,
      -> { described_class.new('{"private": ') }                                                                                                              => /\Anot an OpenAPI document: neither JSON nor YAML\z/,
      -> { described_class.new("\xFF\x00") }                                                                                                                  => /not a text/,
      -> { described_class.new('private text') }                                                                                                              => /\Anot an OpenAPI document\z/,
      -> { described_class.new('swagger: "2.0"') }                                                                                                            => /version 2.0 \(Swagger\)/,
      -> { document.operation('other') }                                                                                                                      => /\Ano operation other/,
      -> { single({parameters: [{name: 'c', in: 'cookie', required: true}]}) }                                                                                => /cookie is not supported: c/,
      -> { single({parameters: [{name: 'm', in: 'path', style: 'matrix'}]}) }                                                                                 => /style of parameter m is not supported: matrix/,
      -> { single(json_body.call({'$ref': '#/a%zz'})) }                                                                                                       => /reference not valid/,
      -> { single(json_body.call({'$ref': 'other.yaml#/A'})) }                                                                                                => /another document is not supported: other.yaml/,
      -> { single(json_body.call({'$ref': '#/components/schemas/None'})) }                                                                                    => /reference without target/,
      -> { single(json_body.call({'$ref': '#/components/schemas/a'}), components: {schemas: loop_schemas}) }                                                  => /loop/,
      -> { single(json_body.call({allOf: [{'$ref': '#/components/schemas/a'}]}), components: {schemas: {a: {allOf: [{'$ref': '#/components/schemas/a'}]}}}) } => /too deep/
    }.each { |action, message| expect(&action).to(raise_error(Aspera::Rest::OpenApi::Error, message)) }
  end
end
