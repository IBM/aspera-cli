# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Helper of the specs of command `preview server`: the answers of the server are the ones described in `schemas/server_api.yaml`

require 'json'
require 'json_schemer'
require 'yaml'

module Aspera
  module Plugins
    module Preview
      # Description of the web API (OpenAPI)
      module ServerApi
        FILE = File.expand_path('../schemas/server_api.yaml', __dir__)
        DOCUMENT = YAML.load_file(FILE).freeze

        # Extends a `Net::HTTP`: each answer is compared with the description
        module Checked
          def request(request, body = nil, &)
            super.tap { |response| ServerApi.check(request, body || request.body, response) }
          end
        end

        class << self
          # @return [Hash] Node of the document, its `$ref` followed
          def resolve(node) = node.key?('$ref') ? DOCUMENT.dig(*node['$ref'].delete_prefix('#/').split('/')) : node

          # @param node [Hash] with a schema
          # @return [Array<String>] Error messages
          def errors(value, node)
            # in the document, for its references
            JSONSchemer.schema(DOCUMENT.merge('x-checked' => node['schema']), meta_schema: JSONSchemer.openapi31).ref('#/x-checked').validate(value).map { |error| error['error'] }
          end

          # @return [Hash] Operation of a request
          def operation(method, path)
            template = DOCUMENT['paths'].keys.find { |name| Regexp.new("\\A#{name.gsub(/\{\w+\}/, '[^/]+')}\\z").match?(path) }
            DOCUMENT.dig('paths', template, method.downcase)
          end

          # @raise [RuntimeError] if the answer is not described
          def check(request, body, response)
            title = "#{request.method} #{request.path}: #{response.code}"
            operation = operation(request.method, request.path)
            description = operation&.dig('responses', response.code)
            raise "#{title}: not described" if description.nil?
            description = resolve(description)
            found = header_errors(description.fetch('headers', {}), response) + content_errors(description['content'], response)
            # a request accepted by the server is described
            found += errors(JSON.parse(body), resolve(operation['requestBody'])['content']['application/json']) if operation.key?('requestBody') && response.code.start_with?('2')
            raise "#{title}: #{found.join(', ')}" unless found.empty?
          end

          private

          def header_errors(headers, response)
            unknown = response.to_hash.keys.grep(/\A(x-|access-control-|cache-control)/) - headers.keys.map(&:downcase)
            unknown.map { |name| "header #{name} not described" } + headers.flat_map do |name, header|
              header = resolve(header)
              value = response[name]
              next(header['required'] ? ["header #{name} missing"] : []) if value.nil?
              errors(header['schema']['type'].eql?('integer') ? Integer(value) : value, header)
            end
          end

          def content_errors(content, response)
            return response.body.to_s.empty? ? [] : ['body not described'] if content.nil?
            type = response['Content-Type'].to_s.split(';').first
            return ["type #{type} not described"] unless content.key?(type)
            type.eql?('application/json') ? errors(JSON.parse(response.body), content[type]) : []
          end
        end
      end
    end
  end
end
