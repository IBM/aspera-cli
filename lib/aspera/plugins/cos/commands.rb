# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../cli/plugins/base'
require_relative '../../cli/error'
require_relative '../node/commands'
require_relative 'api'
require_relative 's3'
require_relative '../../rest/list'
require_relative '../../assert'

module Aspera
  module Plugins
    module Cos
      class Commands < Cli::Plugins::Base
        application_name 'IBM Cloud Object Storage'

        # Schema of option `service_credentials`, in the schemas of the bundle (manifest `schemas`)
        SERVICE_CREDENTIALS = 'cos_opts:components.schemas.CosServiceCredentials'

        command :node, description: 'Execute COS node commands',
          mount: {plugin: Node::Commands, instance: :cos_node_plugin, only: Node::Commands::COMMANDS_COS}

        option :bucket,              description: 'Bucket name'
        option :endpoint,            description: 'Storage endpoint (URL)'
        # The API key is sent to the authentication URL, the token obtained with it to the storage endpoint
        option :apikey,              description: 'Storage API key', sent_to: %i[identity endpoint]
        option :crn,                 description: 'Resource instance id (CRN)', sent_to: :endpoint
        option :service_credentials, description: 'IBM Cloud service credentials', allowed: [Hash, NilClass], schema: SERVICE_CREDENTIALS, sent_to: :identity
        option :region,              description: 'Storage region'
        option :identity,            description: "Authentication URL (#{Api::IBM_CLOUD_TOKEN_URL})", default: Api::IBM_CLOUD_TOKEN_URL

        use_options Node::Commands

        option :recursive, description: 'Commands ls, rename and delete: a prefix (key ending with /) with all the objects under it ' \
                                        '(delete: also a prefix that is not empty)',
          allowed: Cli::Option::Type::BOOLEAN, default: false

        KEY_ARGUMENT = {name: :path, description: 'Key of the object (leading / ignored), or prefix (ending with /)'}.freeze
        # Columns of the list of objects
        LS_FIELDS = %w[name type size modified_time].freeze
        private_constant :KEY_ARGUMENT, :LS_FIELDS

        commands_under :bucket, description: 'Buckets of the storage instance' do
          command :list, description: 'List the buckets: name, creation date', read_only: true
        end
        command :ls, description: 'List the objects of a prefix (default: root): name, type, size, modification time. ' \
                                  'Query: recursive (all the objects under the prefix), max (maximum number of items)',
          arguments: [KEY_ARGUMENT.merge(mandatory: false, default: '')], aliases: [:browse], read_only: true
        command :show, description: 'Show an object: size, type, modification time, ETag, metadata', arguments: [KEY_ARGUMENT], read_only: true
        command :cat, description: 'Show the contents of an object', arguments: [KEY_ARGUMENT], read_only: true
        command :mkfile, description: 'Create or replace an object',
          arguments: [KEY_ARGUMENT, {name: :contents, description: 'Contents (default: empty)', mandatory: false, default: nil}]
        command :mkdir, description: 'Create a folder: an empty object, with a key ending with /',
          arguments: [{name: :paths, description: 'Prefixes (/ is added at the end if missing)', multiple: true}]
        command :rename, description: 'Rename an object: copy then delete, not atomic. A prefix (ending with /): option recursive',
          arguments: [{name: :source, description: 'Key or prefix'}, {name: :destination, description: 'New key or prefix'}]
        command :delete, description: 'Delete objects. A prefix (ending with /) only if empty, unless option recursive',
          arguments: [{name: :paths, description: 'Keys or prefixes', multiple: true}]

        # node - mount target: build the COS Node API and plugin from CLI options.
        # @return [Node::Commands] Node plugin instance on the COS bucket
        def cos_node_plugin(**)
          api_node = Api.new(bucket: options.get_option(:bucket, mandatory: true), **storage_parameters)
          Node::Commands.new(context: context, api: api_node)
        end

        def action_bucket_list(**)
          Cli::Result::ObjectList.new(s3.list_buckets, fields: %w[Name CreationDate])
        end

        def action_ls(path:, **)
          key = clean_key(path)
          query = (options.get_option(:query) || {}).dup
          max_items = Rest::List.extract_max(query)
          recursive = query.delete('recursive') || options.get_option(:recursive)
          Aspera.assert(query.empty?, type: Cli::BadArgument) { "unknown query: #{query.keys.join(', ')} (use recursive, max)" }
          if !key.empty? && !key.end_with?('/')
            # a folder is listed, also empty, else the object
            rows = list_rows("#{key}/", recursive, max_items)
            return Cli::Result::ObjectList.new(rows, fields: LS_FIELDS) unless rows.nil?
            return Cli::Result::SingleObject.new(object_details(key))
          end
          Cli::Result::ObjectList.new(list_rows(key, recursive, max_items) || [], fields: LS_FIELDS)
        end

        def action_show(path:, **)
          Cli::Result::SingleObject.new(object_details(clean_key(path)))
        end

        def action_cat(path:, **)
          Cli::Result::Text.new(s3.get(bucket, clean_key(path)))
        end

        def action_mkfile(path:, contents:, **)
          key = clean_key(path)
          s3.put(bucket, key, contents.to_s)
          Cli::Result::Status.new("file created: #{key}")
        end

        def action_mkdir(paths:, **)
          rows = Array(paths).map do |path|
            key = clean_key(path)
            key = "#{key}/" unless key.end_with?('/')
            s3.put(bucket, key)
            {'path' => key, 'result' => 'folder created'}
          end
          Cli::Result::ObjectList.new(rows, fields: %w[path result])
        end

        def action_rename(source:, destination:, **)
          source = clean_key(source)
          destination = clean_key(destination)
          Aspera.assert(!source.empty? && !destination.empty?, type: Cli::BadArgument) { 'source and destination must not be empty' }
          unless source.end_with?('/')
            Aspera.assert(!destination.end_with?('/'), type: Cli::BadArgument) { 'destination of an object must not end with /' }
            # The copy onto itself would be deleted
            Aspera.assert(!destination.eql?(source), type: Cli::BadArgument) { 'source and destination are the same' }
            s3.copy(bucket, source, destination)
            s3.delete(bucket, source)
            return Cli::Result::Status.new("renamed: #{source} to #{destination}")
          end
          Aspera.assert(destination.end_with?('/'), type: Cli::BadArgument) { 'destination of a prefix must end with /' }
          Aspera.assert(!destination.start_with?(source), type: Cli::BadArgument) { 'destination must not be under the source' }
          keys = []
          s3.list_objects(bucket, prefix: source) { |page| keys.concat(page['objects'].map { |o| o['Key'] }) }
          Aspera.assert(options.get_option(:recursive) || keys.reject { |k| k.eql?(source) }.empty?, type: Cli::BadArgument) do
            "prefix #{source} is not empty: option recursive to rename it with its content"
          end
          raise Cli::BadIdentifier.new('prefix', source, field: 'key') if keys.empty?
          keys.each { |k| s3.copy(bucket, k, "#{destination}#{k.delete_prefix(source)}") }
          s3.delete_objects(bucket, keys)
          Cli::Result::Status.new("renamed: #{source} to #{destination} (#{keys.length} objects)")
        end

        def action_delete(paths:, **)
          rows = Array(paths).map do |path|
            key = clean_key(path)
            Aspera.assert(!key.empty?, type: Cli::BadArgument) { 'empty key' }
            {'path' => key, 'result' => key.end_with?('/') ? delete_prefix(key) : delete_key(key)}
          end
          Cli::Result::ObjectList.new(rows, fields: %w[path result])
        end

        private

        # Parameters of the storage from the options: endpoint, API key and instance (or service credentials and region)
        # @return [Hash] `auth_url`, `instance_id`, `api_key`, `endpoint`
        def storage_parameters
          # get service credentials, Hash, e.g. @json:@file:...
          service_credentials = options.get_option(:service_credentials, complete: true)
          params = {
            auth_url: options.get_option(:identity, mandatory: true),
            endpoint: options.get_option(:endpoint)
          }
          if service_credentials.nil?
            Aspera.assert(!params[:endpoint].nil?, 'endpoint required when service credentials not provided', type: Cli::BadArgument)
            params[:api_key] = options.get_option(:apikey, mandatory: true)
            params[:instance_id] = options.get_option(:crn, mandatory: true)
          else
            Aspera.assert(params[:endpoint].nil?, 'endpoint not allowed when service credentials provided', type: Cli::BadArgument)
            params.merge!(Api.parameters_from_svc_credentials(service_credentials, options.get_option(:region, mandatory: true)))
          end
          params
        end

        # @return [S3] S3 API of the storage
        def s3
          @s3 ||= S3.new(**storage_parameters)
        end

        # @return [String] Name of the bucket (option)
        def bucket
          options.get_option(:bucket, mandatory: true)
        end

        # @param path [String] Key given by the user
        # @return [String] Key without leading /
        def clean_key(path)
          path.to_s.sub(%r{\A/+}, '')
        end

        # @return [Array<Hash>, nil] Rows of the objects and prefixes under a prefix, `nil` if no key has this prefix
        def list_rows(prefix, recursive, max_items)
          rows = []
          found = false
          s3.list_objects(bucket, prefix: prefix, delimiter: recursive ? nil : '/') do |page|
            found ||= page['prefixes'].any? || page['objects'].any?
            page['prefixes'].each { |p| rows.push({'name' => p, 'type' => 'folder', 'size' => nil, 'modified_time' => nil}) }
            page['objects'].each do |object|
              # the empty object that represents the folder itself
              next if object['Key'].eql?(prefix)
              rows.push({
                'name'          => object['Key'],
                'type'          => object['Key'].end_with?('/') ? 'folder' : 'file',
                'size'          => object['Size'].to_i,
                'modified_time' => object['LastModified']
              })
            end
            break if !max_items.nil? && rows.length >= max_items
          end
          return unless found
          max_items.nil? ? rows : rows.first(max_items)
        end

        def object_details(key)
          headers = s3.head(bucket, key)
          details = {
            'name'          => key,
            'type'          => key.end_with?('/') ? 'folder' : 'file',
            'size'          => headers['content-length'].to_i,
            'content_type'  => headers['content-type'],
            'modified_time' => headers['last-modified'],
            'etag'          => headers['etag']
          }
          headers.each { |name, value| details[name] = value if name.start_with?('x-amz-meta-') }
          details
        end

        def delete_key(key)
          # S3 answers success for a missing key: HEAD gives the error
          s3.head(bucket, key)
          s3.delete(bucket, key)
          'deleted'
        end

        # Delete the objects under a prefix: all of them with option recursive, else only the empty object that represents the folder
        def delete_prefix(prefix)
          count = 0
          s3.list_objects(bucket, prefix: prefix) do |page|
            keys = page['objects'].map { |o| o['Key'] }
            Aspera.assert(options.get_option(:recursive) || keys.reject { |k| k.eql?(prefix) }.empty?, type: Cli::BadArgument) do
              "prefix #{prefix} is not empty: option recursive to delete it with its content"
            end
            s3.delete_objects(bucket, keys) unless keys.empty?
            count += keys.length
          end
          raise Cli::BadIdentifier.new('prefix', prefix, field: 'key') if count.zero?
          "deleted (#{count} objects)"
        end
      end
    end
  end
end
