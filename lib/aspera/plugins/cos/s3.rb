# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../rest'
require_relative '../../rest/error_analyzer'
require_relative '../../rest/list'
require 'base64'
require 'cgi/escape'
require 'digest'
require 'xmlsimple'

module Aspera
  module Plugins
    module Cos
      # S3 API of IBM Cloud Object Storage on a storage endpoint.
      # Authorization: the token of the IAM API key as bearer (no signature of requests), header `ibm-service-instance-id`.
      class S3
        IBM_CLOUD_TOKEN_URL = 'https://iam.cloud.ibm.com/identity'
        # Name of the error handler of this API (S3 error: XML object `Error`)
        ERROR_HANDLER = 'cos.s3'
        # Maximum number of keys in a request to delete several objects
        DELETE_MAX_KEYS = 1000
        # Elements that are lists in the XML answers, even with one item
        FORCE_ARRAY = %w[Bucket Contents CommonPrefixes Deleted Error].freeze
        # Fields of the object `Error` of an S3 answer, that are not details of the error
        ERROR_FIELDS = %w[Code Message].freeze
        XML_TYPE = 'application/xml'
        # Paging of the list of objects
        NEXT_PAGE = Rest::Paging::Token.new('continuation-token') do |_objects, result|
          next unless result['IsTruncated'].eql?('true')
          result['NextContinuationToken'].tap { |token| Aspera.assert(!token.nil?) { 'truncated list without continuation token' } }
        end
        private_constant :FORCE_ARRAY, :XML_TYPE, :NEXT_PAGE

        class << self
          # Parse an XML answer of the S3 API
          # @param text [String] XML text
          # @return [Hash] Root element: children by name, list elements always as Array
          def parse_xml(text)
            XmlSimple.xml_in(text, 'ForceArray' => FORCE_ARRAY, 'SuppressEmpty' => '')
          end

          # Percent-encode the key of an object, for the path of a URL (`/` is kept)
          # @param key [String] Key of the object
          # @return [String] Encoded key
          def encode_key(key)
            key.split('/', -1).map { |part| CGI.escape(part).gsub('+', '%20') }.join('/')
          end
        end

        # @param instance_id [String] Resource instance id (CRN)
        # @param api_key     [String] API key of the IAM service
        # @param endpoint    [String] Storage endpoint, with or without scheme
        # @param auth_url    [String] URL of the IAM identity service
        def initialize(instance_id:, api_key:, endpoint:, auth_url: IBM_CLOUD_TOKEN_URL)
          Aspera.assert_type(instance_id, String) { 'resource instance id (crn)' }
          Aspera.assert_type(endpoint, String) { 'endpoint' }
          endpoint = "https://#{endpoint}" unless endpoint.start_with?('http')
          @api = Rest::Client.new(
            base_url:       endpoint,
            not_auth_codes: %w[401 403], # error codes when not authorized
            headers:        {'ibm-service-instance-id' => instance_id},
            errors:         [ERROR_HANDLER],
            auth:           {
              type:          :oauth2,
              grant_method:  :generic,
              base_url:      auth_url,
              grant_type:    'urn:ibm:params:oauth:grant-type:apikey',
              response_type: 'cloud_iam',
              apikey:        api_key
            }
          )
        end

        # @return [Array<Hash>] Buckets of the instance: `Name`, `CreationDate`
        def list_buckets
          result = self.class.parse_xml(request('GET', ''))
          buckets = result['Buckets']
          buckets.is_a?(Hash) ? buckets['Bucket'] : []
        end

        # List the objects of a bucket, page by page (continuation token): the block can stop the listing with `break`
        # @param bucket    [String]       Bucket
        # @param prefix    [String]       Only keys that start with it
        # @param delimiter [String, nil]  Character that groups keys in common prefixes (`/`), `nil`: all keys
        # @yieldparam page [Hash] `objects` (`Key`, `Size`, `LastModified`) and `prefixes` (names of the common prefixes)
        # @return [void]
        def list_objects(bucket, prefix: '', delimiter: nil)
          query = {'list-type' => '2', 'prefix' => prefix, 'delimiter' => delimiter}.compact
          Rest::List.read_pages(NEXT_PAGE, query: query, into: nil) do |page_query|
            result = self.class.parse_xml(request('GET', bucket, query: page_query))
            objects = result.fetch('Contents', [])
            yield({'objects' => objects, 'prefixes' => result.fetch('CommonPrefixes', []).map { |p| p['Prefix'] }})
            [objects, result]
          end
          nil
        end

        # @return [Hash{String => String}] Headers of the answer to HEAD of an object, names in lower case
        def head(bucket, key)
          response = @api.call(operation: 'HEAD', subpath: object_path(bucket, key), ret: :resp)
          response.each_header.to_h
        end

        # @return [String] Content of an object
        def get(bucket, key)
          request('GET', object_path(bucket, key))
        end

        # Create or replace an object
        def put(bucket, key, contents = '')
          request('PUT', object_path(bucket, key), body: contents, headers: {'Content-Type' => 'application/octet-stream'})
          nil
        end

        # Copy an object (in the same bucket)
        def copy(bucket, source_key, destination_key)
          request('PUT', object_path(bucket, destination_key), body: '',
            headers: {'x-amz-copy-source' => "/#{bucket}/#{self.class.encode_key(source_key)}"})
          nil
        end

        def delete(bucket, key)
          request('DELETE', object_path(bucket, key))
          nil
        end

        # Delete objects with one request each `DELETE_MAX_KEYS` keys
        # @param keys [Array<String>] Keys
        # @raise [Rest::CallError] if the service could not delete one of the keys
        def delete_objects(bucket, keys)
          keys.each_slice(DELETE_MAX_KEYS) do |slice|
            body = XmlSimple.xml_out({'Quiet' => 'true', 'Object' => slice.map { |k| {'Key' => k} }}, 'RootName' => 'Delete', 'XmlDeclaration' => true, 'NoAttr' => true)
            # The service requires the digest of the body
            result = self.class.parse_xml(request(
              'POST', bucket, query: {'delete' => nil}, body: body,
              headers: {'Content-Type' => XML_TYPE, 'Content-MD5' => Base64.strict_encode64(Digest::MD5.digest(body))}
            ))
            errors = result.is_a?(Hash) ? result.fetch('Error', []) : []
            next if errors.empty?
            raise Rest::CallError, "could not delete: #{errors.map { |e| "#{e['Key']}: #{e['Code']} #{e['Message']}" }.join(', ')}"
          end
          nil
        end

        # @return [Hash] Parameters of the Aspera transfer service for the bucket: `ATSEndpoint`, `AccessKey` (`Id`, `Secret`)
        def fasp_connection_info(bucket)
          self.class.parse_xml(request('GET', bucket, query: {'faspConnectionInfo' => nil}))
        end

        private

        def object_path(bucket, key)
          "#{bucket}/#{self.class.encode_key(key)}"
        end

        # @return [String] Body of the answer
        def request(operation, subpath, query: nil, body: nil, headers: {})
          @api.call(operation: operation, subpath: subpath, query: query, body: body, headers: {'Accept' => XML_TYPE}.merge(headers), ret: :resp).body.to_s
        end
      end
      # An S3 error is an XML object `Error`, also with a code 2XX for a copy
      Rest::ErrorAnalyzer.instance.add_handler(S3::ERROR_HANDLER) do |context|
        data = context[:data]
        next unless data.is_a?(String) && data.match?(/\A\s*(<\?xml[^>]*\?>\s*)?<Error[>\s]/)
        error = XmlSimple.xml_in(data, 'ForceArray' => false, 'SuppressEmpty' => '')
        details = Rest::ErrorAnalyzer.details(error, S3::ERROR_FIELDS)
        {messages: [error['Message']], code: error['Code'], details: details}
      end
    end
  end
end
