# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Description of the web API of command `preview server`: valid, and same errors, fields and limits as the code.
# The other specs of the server compare each of its answers with it (see `ServerApi::Checked`).

require 'spec_helper'
require_relative '../../../schema/registry'
require_relative '../stream_servlet'
require_relative 'server_api'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(ServerApi) do
        document = described_class::DOCUMENT

        # Constants of the code, also private
        def constant(owner, name) = owner.const_get(name)

        # @return [Array] HTTP status and error codes of an operation
        def error_codes(operation)
          operation['responses'].filter_map do |status, response|
            schema = described_class.resolve(response).dig('content', 'application/json', 'schema')
            schema = described_class.resolve(schema) unless schema.nil?
            schema&.dig('properties', 'error', 'enum')&.map { |code| [status.to_i, code] }
          end.flatten(1)
        end

        it 'is a valid OpenAPI document, in the registry of schemas' do
          expect(JSONSchemer.openapi(document).validate.map { |error| error['error'] }).to(be_empty)
          expect(Schema::Registry.instance.reader('preview_server_api').current['info']).to(eq(document['info']))
        end

        %w[/sessions /images].each do |path|
          it "has the errors of the code: #{path}" do
            expected = constant(StreamServlet, :ERRORS).values + [[401, 'unauthorized']]
            expect(error_codes(document['paths'][path]['post'])).to(match_array(expected))
          end
        end

        it 'has the fields of the sources and the codecs of the code' do
          fields = constant(AscpSource, :SPEC_TYPES).to_h { |name, type| [name, type.name.downcase] }
          described = document['components']['schemas']['AscpSource']['properties'].except('type', 'path', 'size')
          expect(described.transform_values { |property| property['type'] }).to(eq(fields))
          codecs = ImageFormats::SIGNATURES.values.map(&:last) + ImageFormats::RAW_EXTENSIONS + constant(ImageFormats, :HEADERS).values.map(&:first)
          headers = document['paths']['/images']['post']['responses']['200']['headers']
          expect(headers['X-Image-Codec']['schema']['enum']).to(match_array(codecs.uniq))
        end

        it 'has the limits of the code' do
          defaults = Schema::Registry.instance.reader('preview_server').current['properties'].transform_values { |property| property['default'] }
          expect(document['info']['description']).to(include(
            "in #{constant(StreamEngine, :OPEN_TIMEOUT_SEC)} seconds",
            "`idle_sec`, #{defaults['idle_sec']} seconds",
            "`max_sessions`, #{defaults['max_sessions']} by default",
            "`max_images`, #{defaults['max_images']} by default",
            "#{constant(ImageConverter, :MAX_FILE_SIZE) / (1024 * 1024)} MiB",
            "#{constant(ImageConverter, :LIMITS)[:area].to_i} million pixels"
          ))
          side = constant(ImageConverter, :MAX_SIDE)
          expect(document['paths']['/images']['post']['description']).to(include("#{side} x #{side} pixels"))
          expect(document['paths']['/play/{id}/{file}']['get']['description']).to(include(
            "segments of #{constant(StreamSession, :SEGMENT_SEC)} seconds", "for #{constant(StreamSession, :SEGMENT_TIMEOUT_SEC)} seconds at most"
          ))
        end

        ascp = {'type' => 'ascp', 'path' => '/a.mov', 'size' => 1, 'remote_host' => 'hsts.example.com', 'remote_user' => 'xfer'}
        {
          'file'              => [true,  {'type' => 'file', 'path' => '/a.mov'}],
          'ascp'              => [true,  ascp.merge('token' => 'abc', 'ssh_port' => 33_001, 'fasp_port' => 33_001)],
          'no type'           => [false, {'path' => '/a.mov'}],
          'field of ascp'     => [false, {'type' => 'file', 'path' => '/a.mov', 'remote_host' => 'hsts.example.com'}],
          'no size'           => [false, ascp.except('size')],
          'option of ascp'    => [false, ascp.merge('remote_user' => '-x')],
          'other parameter'   => [false, ascp.merge('ssh_args' => ['-oProxyCommand=x'])],
          'type of the value' => [false, ascp.merge('ssh_port' => '22 -x')]
        }.each do |title, (valid, source)|
          it "#{valid ? 'accepts' : 'refuses'} a source: #{title}" do
            expect(described_class.errors(source, {'schema' => {'$ref' => '#/components/schemas/Source'}}).empty?).to(be(valid))
          end
        end
      end
    end
  end
end
