# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require 'date'
require 'json'
require 'uri'
require 'yaml'

module Aspera
  module Rest
    module OpenApi
      # OpenAPI document 3.x: its operations, and for one of them, what is needed to ask its parameters and to make its request (see `Request`).
      #
      # An operation is reduced to a small Hash (`operation`), that can be saved in JSON: the document is not needed any more to call it.
      class Document
        # HTTP methods of a path
        METHODS = %w[get put post delete options head patch trace].freeze
        # Types of a JSON schema
        TYPES = %w[string integer number boolean array object].freeze
        # JSON, also with a suffix (`application/merge-patch+json`)
        JSON_MEDIA = %r{\Aapplication/(?:[\w.-]+\+)?json(?:\s*;|\z)}
        FORM_MEDIA = 'application/x-www-form-urlencoded'
        MULTIPART_MEDIA = 'multipart/form-data'
        # Content of a file
        BINARY_MEDIA = 'application/octet-stream'
        # Media types of a body, in order of preference
        PREFERRED_MEDIA = [JSON_MEDIA, /\A#{Regexp.escape(FORM_MEDIA)}/, /\A#{Regexp.escape(MULTIPART_MEDIA)}/, //].freeze
        # Maximum depth of schemas made of others (`$ref`, `allOf`...)
        MAX_DEPTH = 20
        # Maximum length of a description in the result
        MAX_DESCRIPTION = 200
        private_constant :PREFERRED_MEDIA, :MAX_DEPTH, :MAX_DESCRIPTION

        # @param text [String] Document, in YAML or JSON
        # @param url  [String, nil] URL of the document, for the relative URLs in it
        # @raise [Error] Not an OpenAPI document 3.x. The message does not repeat the content: it can be any file.
        def initialize(text, url: nil)
          @root = parse(text)
          raise Error, 'not an OpenAPI document' unless @root.is_a?(Hash) && (@root.key?('openapi') || @root.key?('swagger'))
          raise Error, 'version 2.0 (Swagger) of OpenAPI is not supported: convert the document to version 3' if @root.key?('swagger')
          raise Error, "version #{@root['openapi']} of OpenAPI is not supported: expected 3.x" unless @root['openapi'].to_s.start_with?('3.')
          @url = url
        end

        # @return [Hash{String => String}] Operations: `operationId`, else method and path → description
        def operations
          each_operation.to_h { |method, path, _, operation| [operation['operationId'] || "#{method.upcase} #{path}", summary(operation['summary'] || operation['description']) || "#{method.upcase} #{path}"] }
        end

        # @param name [String] `operationId`, or method and path, for example `GET /items/{id}`
        # @return [Hash{String => Object}] What is needed to call the operation, without `nil`:
        #   `method`, `path`, `summary`, `server` (base URL, if the document has a complete one), `servers` (as written in the document),
        #   `parameters`: list of `name` (in the API, empty for a body that is not a list of fields), `in` (`path`, `query`, `header`, `body`),
        #   `type` (one of `TYPES`), `required`, `description`, `items` (type of the elements of an array), `any` (type not given by the document),
        #   `secret` (password), `style`, `explode`, `file` (the value is the path of a file, or paths),
        #   `media_type` (body), `body` (`json`, `form`, `multipart`, `raw`), `body_required`,
        #   `security`: list of ways to authenticate, each one a list of schemes to use together: `type`, `scheme`, `name`, `in`, `token_urls` (grant → URL),
        #   `grants`, `scopes`
        # @raise [Error] No such operation, or not supported
        def operation(name)
          method, path, item, operation = each_operation.find { |verb, route, _, content| content['operationId'].eql?(name) || "#{verb} #{route}".casecmp?(name) }
          raise Error, "no operation #{name} in the document" if operation.nil?
          parameters = parameters_of(item, operation)
          body = body_of(operation)
          {
            'method'     => method.upcase,
            'path'       => path,
            'summary'    => summary(operation['summary'] || operation['description']),
            **servers(item, operation),
            'parameters' => parameters + body.delete('fields'),
            **body,
            'security'   => security(operation)
          }.compact
        end

        private

        # @param text [String] YAML or JSON
        # @return [Object] Content
        def parse(text)
          text = text.dup.force_encoding(Encoding::UTF_8).delete_prefix("\uFEFF")
          raise Error, 'not a text in UTF-8' unless text.valid_encoding?
          return JSON.parse(text) if text.lstrip.start_with?('{')
          YAML.safe_load(text, permitted_classes: [Date, Time], aliases: true)
        rescue JSON::ParserError, Psych::Exception, ArgumentError
          raise Error, 'not an OpenAPI document: neither JSON nor YAML'
        end

        # @yieldparam method    [String] Lower case
        # @yieldparam path      [String] Path
        # @yieldparam item      [Hash]   Path item: parameters and servers common to its operations
        # @yieldparam operation [Hash]   Operation
        # @return [Enumerator] Without block
        def each_operation
          return enum_for(:each_operation) unless block_given?
          (@root['paths'] || {}).each do |path, item|
            # Extension of the document (`x-...`)
            next unless path.to_s.start_with?('/')
            item = resolve(item)
            item.slice(*METHODS).each { |method, operation| yield(method, path, item, operation) }
          end
        end

        # Follows the references of a node
        # @param node [Hash, Boolean] Node. `true`: schema that accepts anything (OpenAPI 3.1)
        # @return [Hash] Node without `$ref`: the keys next to it (for example `description`) replace those of the target
        # @raise [Error] Reference to another document, without target, or in a loop
        def resolve(node)
          return {} if node.eql?(true)
          MAX_DEPTH.times do
            return node unless node.is_a?(Hash) && node['$ref'].is_a?(String)
            reference = node['$ref']
            raise Error, "reference to another document is not supported: #{reference}: make a single document (bundle)" unless reference.start_with?('#/')
            target = reference.delete_prefix('#/').split('/').reduce(@root) { |current, key| child(current, URI.decode_uri_component(key).gsub('~1', '/').gsub('~0', '~')) }
            raise Error, "reference without target: #{reference}" unless target.is_a?(Hash)
            node = target.merge(node.except('$ref'))
          end
          raise Error, 'references in a loop'
        rescue ArgumentError
          raise Error, "reference not valid: #{node['$ref']}"
        end

        # @return [Object, nil] Child of a node of the document
        def child(node, key)
          case node
          when Hash then node[key]
          when Array then node[key.to_i]
          end
        end

        # ── Parameters ───────────────────────────────────────────────────────────

        # @return [Array<Hash>] Parameters of an operation, with those of its path
        def parameters_of(item, operation)
          all = [*item['parameters'], *operation['parameters']].map { |parameter| resolve(parameter) }
          # Those of the operation replace those of the path. Headers that OpenAPI says to ignore: from the media types, and from the authentication.
          all = all.to_h { |parameter| [parameter.values_at('in', 'name'), parameter] }.values
          all.reject! { |parameter| parameter['in'].eql?('header') && %w[accept content-type authorization].include?(parameter['name'].downcase) }
          cookies, others = all.partition { |parameter| parameter['in'].eql?('cookie') }
          required = cookies.find { |parameter| parameter['required'] }
          raise Error, "parameter in a cookie is not supported: #{required['name']}" if required
          others.map { |parameter| parameter_field(parameter) }
        end

        # @param parameter [Hash] Parameter of the document
        # @return [Hash] Parameter of the result
        # @raise [Error] Location or style not supported
        def parameter_field(parameter)
          json = !parameter.key?('schema') && parameter.key?('content')
          schema = json ? parameter['content'].values.first['schema'] : parameter['schema']
          location = parameter.fetch('in')
          raise Error, "location of parameter #{parameter['name']} is not supported: #{location}" unless %w[path query header].include?(location)
          raise Error, "style of parameter #{parameter['name']} is not supported: #{parameter['style']}" if %w[label matrix].include?(parameter['style'])
          field(parameter.fetch('name'), location, schema || {}, required: location.eql?('path') || parameter['required'].eql?(true), description: parameter['description'])
            .merge({'style' => json ? 'json' : parameter['style'], 'explode' => parameter['explode']}.compact)
        end

        # @param name        [String]      Name in the API
        # @param location    [String]      `path`, `query`, `header` or `body`
        # @param schema      [Hash]        Schema of the value
        # @param required    [Boolean]     `true` if the API needs it
        # @param description [String, nil] Description, instead of the one of the schema
        # @return [Hash] Parameter of the result
        def field(name, location, schema, required:, description: nil)
          schema = resolve(schema)
          type = type_of(schema)
          items = type_of(resolve(schema['items'])) if type.eql?('array') && schema['items'].is_a?(Hash)
          {
            'name'        => name,
            'in'          => location,
            'type'        => type || 'string',
            'required'    => required,
            'description' => describe(description || schema['description'] || schema['title'], schema),
            'items'       => items,
            'any'         => (true if type.nil?),
            'secret'      => (true if schema['format'].eql?('password'))
          }.compact
        end

        # @param schema [Hash]    Schema, resolved
        # @param depth  [Integer] Depth of schemas made of others
        # @return [String, nil] JSON type, `nil` if the schema does not tell, or allows several
        def type_of(schema, depth = 0)
          return unless schema.is_a?(Hash) && depth < MAX_DEPTH
          types = Array(schema['type']) - ['null']
          return (types.first if types.one? && TYPES.include?(types.first)) unless types.empty?
          return 'object' if schema.key?('properties') || schema.key?('additionalProperties')
          return 'array' if schema.key?('items')
          values = schema['enum'] || (schema.key?('const') ? [schema['const']] : nil)
          return 'string' if values&.all?(String)
          found = %w[allOf oneOf anyOf].flat_map { |key| Array(schema[key]) }.map { |branch| resolve(branch) }
          # A nullable value, and the branches of `allOf` that only describe
          found.reject! { |branch| branch['type'].eql?('null') || (schema.key?('allOf') && type_of(branch, depth + 1).nil?) }
          types = found.map { |branch| type_of(branch, depth + 1) }.uniq
          types.first if types.one?
        end

        # ── Body ─────────────────────────────────────────────────────────────────

        # @return [Hash] `media_type`, `body`, `body_required`, and `fields`: parameters of the body
        def body_of(operation)
          return {'fields' => []} unless operation.key?('requestBody')
          body = resolve(operation['requestBody'])
          required = body['required'].eql?(true)
          media, content = media_of(body['content'] || {})
          return {'fields' => []} if media.nil?
          schema = resolve(content['schema'] || {})
          kind =
            if JSON_MEDIA.match?(media) then 'json'
            elsif media.start_with?(FORM_MEDIA) then 'form'
            elsif media.start_with?(MULTIPART_MEDIA) then 'multipart'
            else 'raw'
            end
          fields = kind.eql?('raw') ? [] : body_fields(schema, required: required, files: kind.eql?('multipart'))
          # Not a list of fields
          fields = [whole_body(kind, media, schema, required: required, description: body['description'])] if fields.empty?
          {'media_type' => media, 'body' => kind, 'body_required' => required, 'fields' => fields}
        end

        # @param content [Hash] Media type → content
        # @return [Array(String, Hash), nil] Media type used: JSON, else a form, else the first one
        def media_of(content)
          PREFERRED_MEDIA.each do |preferred|
            found = content.find { |media, _| preferred.match?(media) }
            return found if found
          end
          nil
        end

        # @return [Hash] Parameter of a body that is one value
        # @raise [Error] Form without fields
        def whole_body(kind, media, schema, required:, description:)
          raise Error, "body #{media} without properties is not supported" if %w[form multipart].include?(kind)
          binary = kind.eql?('raw') && (media.start_with?(BINARY_MEDIA) || binary?(schema))
          result = field('', 'body', schema, required: required, description: description)
          # Nothing in the document about the content: an object, the usual one
          result = result.except('any').merge('type' => 'object') if kind.eql?('json') && schema.empty?
          result['type'] = 'string' if kind.eql?('raw')
          binary ? result.merge('file' => true) : result
        end

        # @param schema   [Hash]    Schema of the body, resolved
        # @param required [Boolean] `true` if the operation needs a body: else no field is required
        # @param files    [Boolean] `true` if the body can have files: in JSON or in a form, a binary value is a text
        # @return [Array<Hash>] Parameters: properties of the first level
        def body_fields(schema, required:, files:)
          properties, names = properties_of(schema)
          properties.filter_map do |name, content|
            # Property that must not be there (OpenAPI 3.1)
            next if content.eql?(false)
            content = resolve(content)
            next if content['readOnly'].eql?(true)
            result = field(name, 'body', content, required: required && names.include?(name))
            result['file'] = true if files && (binary?(content) || (content['items'].is_a?(Hash) && binary?(resolve(content['items']))))
            result
          end
        end

        # @param schema [Hash]    Schema, resolved
        # @param depth  [Integer] Depth of schemas made of others
        # @return [Array(Hash, Array<String>)] Properties, and names of the required ones. With variants (`oneOf`, `anyOf`): those of all, required if all require it.
        def properties_of(schema, depth = 0)
          raise Error, 'schema of the body too deep' if depth > MAX_DEPTH
          properties = (schema['properties'] || {}).dup
          names = Array(schema['required'])
          Array(schema['allOf']).each do |branch|
            others, required = properties_of(resolve(branch), depth + 1)
            # In the order of the document, with the first description of each one
            properties = properties.merge(others) { |_, first, _| first }
            names |= required
          end
          %w[oneOf anyOf].each do |key|
            variants = Array(schema[key]).map { |branch| properties_of(resolve(branch), depth + 1) }
            next if variants.empty?
            variants.map(&:first).each { |others| properties = properties.merge(others) { |_, first, _| first } }
            names |= variants.map(&:last).reduce(:&)
          end
          [properties, names]
        end

        # @return [Boolean] `true` if the value is the content of a file: `format` (OpenAPI 3.0), or a media type that is not a text, without encoding (3.1)
        def binary?(schema)
          return true if schema['format'].eql?('binary')
          media = schema['contentMediaType']
          media.is_a?(String) && !schema.key?('contentEncoding') && !media.start_with?('text/') && !JSON_MEDIA.match?(media)
        end

        # ── Descriptions ───────────────────────────────────────────────

        # @param text   [String, nil] Description of the document
        # @param schema [Hash]        Schema of the value
        # @return [String, nil] Description: first line, allowed values, default
        def describe(text, schema)
          values = schema['enum'] || (schema['items']['enum'] if schema['items'].is_a?(Hash))
          parts = [summary(text)]
          parts << "One of: #{values.compact.join(', ')}" if values.is_a?(Array)
          parts << "Default: #{schema['default']}" if schema.key?('default') && !schema['default'].nil?
          parts = parts.compact.map { |part| part.delete_suffix('.') }
          "#{parts.join('. ')}."[0, MAX_DESCRIPTION] unless parts.empty?
        end

        # @param text [String, nil] Text
        # @return [String, nil] Its first line, cut, `nil` if none
        def summary(text)
          line = text.to_s.strip.lines.first.to_s.strip
          line[0, MAX_DESCRIPTION] unless line.empty?
        end

        # ── Server and authentication ────────────────────────────────────────────

        # @return [Hash] `servers`: as written in the document. `server`: the first one, if it is complete: one with variables has only example values,
        #   and credentials must not go to an example host.
        def servers(item, operation)
          urls = (operation['servers'] || item['servers'] || @root['servers'] || []).filter_map { |server| server['url'] }
          {'servers' => urls, 'server' => urls.first && absolute(urls.first)}
        end

        # @param url [String, nil] URL in the document, relative to the document
        # @return [String, nil] Complete URL, `nil` if it has variables, or if the document has no URL
        def absolute(url)
          return if url.nil? || url.include?('{')
          url = URI.join(@url, url).to_s unless url.match?(%r{\Ahttps?://}i) || @url.nil?
          url if url.match?(%r{\Ahttps?://[^/]}i)
        rescue URI::Error
          nil
        end

        # @return [Array<Array<Hash>>] Ways to authenticate that the operation accepts, each one with the schemes to use together. Empty if none is needed.
        def security(operation)
          schemes = @root.dig('components', 'securitySchemes') || {}
          ways = (operation['security'] || @root['security'] || []).uniq.map do |requirement|
            requirement.slice(*schemes.keys).map { |name, scopes| security_scheme(resolve(schemes[name]), scopes) }
          end
          ways.reject(&:empty?)
        end

        # @param scheme [Hash]          Scheme of the document
        # @param scopes [Array<String>] Scopes that the operation needs
        # @return [Hash] Scheme of the result
        def security_scheme(scheme, scopes)
          flows = (scheme['flows'] || {}).select { |_, flow| flow.is_a?(Hash) }
          urls = flows.transform_values { |flow| absolute(flow['tokenUrl']) }.compact
          {
            'type'       => scheme['type'],
            'scheme'     => scheme['scheme']&.downcase,
            'name'       => scheme['name'],
            'in'         => scheme['in'],
            'token_urls' => (urls unless urls.empty?),
            'grants'     => (flows.keys unless flows.empty?),
            'scopes'     => (scopes unless Array(scopes).empty?)
          }.compact
        end
      end
    end
  end
end
