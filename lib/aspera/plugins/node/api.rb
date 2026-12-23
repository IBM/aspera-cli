# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../link_header'
require_relative '../../transfer/spec'
require_relative '../../rest'
require_relative '../../rest/aspera_errors'
require_relative '../../oauth/client/factory'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../inflate'
require_relative '../../secret/hider'
require_relative '../../environment'
require_relative '../../rainbow'
require 'base64'
require 'openssl'
require 'pathname'
require 'zlib'
using Rainbow

module Aspera
  module Plugins
    module Node
      # Combination of Node API with access key and file identifier on that node
      class NodeFileId
        # @param api [Aspera::Plugins::Node::Api] API client
        attr_reader :node_api
        # @param id [String] File identifier
        attr_reader :file_id

        # Initialize a new instance of NodeFileId
        # @param api [Aspera::Plugins::Node::Api] API client
        # @param id [String] File identifier in access key
        def initialize(api, id)
          @node_api = api
          @file_id = id
        end
      end

      # Aspera Node API client
      # with gen4 extensions (access keys)
      class Api < Rest::Client
        # Names of the error handlers of the Node API (registered below), for `Rest::Client.new(errors:)`
        ERROR_TRANSFER_SPECS = 'node: transfer_specs[].error'
        ERROR_LICENSE = 'node: license failure'
        ERROR_HANDLERS = [ERROR_TRANSFER_SPECS, ERROR_LICENSE].freeze
        # Format of node scope : node.<access key>:<scope>
        module Scope
          # Node sub-scopes
          USER = 'user:all'
          ADMIN = 'admin:all'
          # Separator between node.AK and user:all
          SEPARATOR = ':'
          NODE_PREFIX = 'node.'

          extend self

          # Encode node API scope
          # @param access_key [String] Access Key
          # @param scope [String] internal scope
          # @return [String] full node scope
          def join(access_key:, scope:)
            ["#{NODE_PREFIX}#{access_key}", scope].join(SEPARATOR)
          end

          # Decode node scope into access key and scope
          # @param scope [String] scope string to split
          # @return [Hash] decoded scope with access key and scope parts
          def split(scope)
            items = scope.split(Scope::SEPARATOR, 2)
            Aspera.assert(items.length.eql?(2)) { "invalid scope: #{scope}" }
            Aspera.assert(items[0].start_with?(NODE_PREFIX)) { "invalid scope: #{scope}" }
            {access_key: items[0].delete_prefix(NODE_PREFIX), scope: items[1]}
          end
        end
        # Delimiter in decoded node token
        SIGNATURE_DELIMITER = '==SIGNATURE=='
        # Default validity when generating a bearer token "manually"
        BEARER_TOKEN_VALIDITY_DEFAULT = 86400
        # Maximum size of a decoded bearer token (a few kB): it is given by the user, a client, or a server
        BEARER_TOKEN_MAX_INFLATED_SIZE = 65_536
        private_constant :SIGNATURE_DELIMITER, :BEARER_TOKEN_VALIDITY_DEFAULT, :BEARER_TOKEN_MAX_INFLATED_SIZE
        # Node API permissions: delete list mkdir preview read rename write
        ACCESS_LEVELS = %w[delete list mkdir preview read rename write].freeze
        # Special HTTP Headers
        HEADER_X_ASPERA_ACCESS_KEY = 'X-Aspera-AccessKey'
        HEADER_X_CACHE_CONTROL = 'X-Aspera-Cache-Control'
        HEADER_X_NEXT_ITER_TOKEN = 'X-Aspera-Next-Iteration-Token'
        HEADER_X_TOTAL_COUNT = 'X-Total-Count'
        HEADER_ACCEPT_VERSION = 'Accept-Version'
        # / in cloud
        PATH_SEPARATOR = '/'

        # Register node special token decoder
        OAuth::Factory.instance.register_decoder(lambda { |token| Api.decode_bearer_token(token) })

        # Class instance variable, access with accessors on class
        @api_options = {
          # Set to false to read transfer parameters from download_setup
          standard_ports: true,
          # Set to false to bypass cache in redis
          cache:          true,
          accept_v4:      true
        }
        OPTIONS = @api_options.keys.freeze

        class << self
          attr_reader :api_options
          # @return [OpenSSL::PKey, nil] Private key of the dynamic key authentication (option `dynamic_key`), `nil`: none
          attr_accessor :dynamic_key

          # @param options_hash [Hash] Value of option `node_api`: keys and values checked by its schema (`NodeApiOptions`)
          def api_options=(options_hash)
            Aspera.assert_type(options_hash, Hash)
            options_hash.each do |key, val|
              Aspera.assert(@api_options.key?(key.to_sym)) { "unknown api option: #{key} (#{OPTIONS.join(', ')})" }
              @api_options[key.to_sym] = val
            end
          end

          # Adds cache control header for node API /files/:id
          # as globally specified to read request
          # Use like this: read(..., headers: add_cache_control)
          # @param headers [Hash] optional initial headers to add to
          # @return [Hash] headers with cache control header added if needed
          def add_cache_control(headers = {})
            headers[HEADER_X_CACHE_CONTROL] = 'no-cache' unless api_options[:cache]
            headers
          end

          # Set private key to be used
          # @param pem_content [String] PEM encoded private key
          def use_dynamic_key=(pem_content)
            Aspera.assert_type(pem_content, String)
            self.dynamic_key = OpenSSL::PKey.read(pem_content)
          end

          # Adds fields `public_keys` in provided Hash, if dynamic key is set.
          # @param parameters [Hash] Hash to add public key to
          # @return [Hash] Hash with public key added
          def add_public_key(parameters)
            if @dynamic_key
              # Loaded on use: the API is usable without gem `net-ssh`
              require 'net/ssh/buffer'
              ssh_key = Net::SSH::Buffer.from(:key, @dynamic_key)
              # Get pub key in OpenSSH public key format (authorized_keys)
              parameters['public_keys'] = [
                ssh_key.read_string,
                Base64.strict_encode64(ssh_key.to_s)
              ].join(' ')
            end
            return parameters
          end

          # Adds fields `ssh_private_key` in provided Hash, if dynamic key is set.
          # @param parameters [Hash] Hash to add private key to
          def add_private_key(parameters)
            parameters['ssh_private_key'] = @dynamic_key.to_pem if @dynamic_key
            return parameters
          end

          # Split path into folder + filename
          # @param path [String] file path to split
          # @return [Array(String, String)] containing folder + inside folder/file
          def split_folder(path)
            folder = path.split(PATH_SEPARATOR)
            inside = folder.pop
            [folder.join(PATH_SEPARATOR), inside]
          end

          # Create an Aspera Node bearer token
          # @param access_key [String] Access key identifier
          # @param payload [String] JSON payload to be included in the token
          # @param private_key [OpenSSL::PKey::RSA] Private key to sign the token
          def bearer_token(access_key:, payload:, private_key:)
            Aspera.assert_type(payload, Hash)
            Aspera.assert(payload.key?('user_id'), 'payload must have user_id')
            Aspera.assert_type(payload['user_id'], String)
            Aspera.assert(!payload['user_id'].empty?, 'user_id must not be empty')
            Aspera.assert_type(private_key, OpenSSL::PKey::RSA)
            # Manage convenience parameters
            expiration_sec = payload['_validity'] || BEARER_TOKEN_VALIDITY_DEFAULT
            payload.delete('_validity')
            scope = payload.delete('_scope') || Scope::USER
            payload['scope'] ||= Scope.join(access_key: access_key, scope: scope)
            payload['auth_type'] ||= 'access_key'
            payload['expires_at'] ||= (Time.now + expiration_sec).utc.strftime('%FT%TZ')
            payload_json = JSON.generate(payload)
            token = Base64.strict_encode64(Zlib::Deflate.deflate([
              payload_json,
              SIGNATURE_DELIMITER,
              Base64.strict_encode64(private_key.sign(OpenSSL::Digest.new('sha512'), payload_json)).scan(/.{1,60}/).join("\n"),
              ''
            ].join("\n")))
            # Hidden wherever it appears (logs, results)
            Secret::Hider.instance.add_secret_values(token)
            return token
          end

          # Decode an Aspera Node bearer token
          # @param token [String] Base64 of deflated payload and signature
          # @return [Hash] Payload
          # @raise [ParameterError] If the decoded token is too large
          def decode_bearer_token(token)
            inflated = Inflate.limited(Base64.decode64(token), max_size: BEARER_TOKEN_MAX_INFLATED_SIZE, what: 'Node bearer token')
            return JSON.parse(inflated.partition(SIGNATURE_DELIMITER).first)
          end

          # @return [Hash] Headers to call node API with access key and auth
          def bearer_headers(bearer_auth, access_key: nil)
            # If username is not provided, use the access key from the token
            if access_key.nil?
              access_key = Api::Scope.split(Api.decode_bearer_token(OAuth::Factory.bearer_token(bearer_auth))['scope'])[:access_key]
              Aspera.assert(!access_key.nil?, 'access_key could not be determined from token')
            end
            return {
              HEADER_X_ASPERA_ACCESS_KEY => access_key,
              'Authorization'            => bearer_auth
            }
          end
        end

        # @return [Aoc::Api::AppInfo,nil] set for AoC
        attr_reader :app_info

        # @param app_info  [Aoc::Api::AppInfo,nil] App information, typically AoC
        # @param add_tspec [Hash,nil]   Additional transfer spec
        # @param base_url  [String]     Rest parameters
        # @param auth      [String,nil] Rest parameters
        # @param headers   [String,nil] Rest parameters
        def initialize(app_info: nil, add_tspec: nil, **rest_args)
          # Init Rest, with the error handlers of the Node API
          super(errors: ERROR_HANDLERS, **rest_args.except(:errors))
          @dynamic_key = nil
          @app_info = app_info
          # This is added to transfer spec, for instance to add tags (COS)
          @add_tspec = add_tspec
          @std_t_spec_cache = nil
        end

        # Update transfer spec with special additional tags
        # @param tspec [Hash] Transfer spec to be modified
        # @return [Hash] initial modified tspec
        def add_tspec_info(tspec)
          tspec.deep_merge!(@add_tspec) unless @add_tspec.nil?
          return tspec
        end

        # @return [Api, nil] a Node Api object or nil if no App defined
        def node_id_to_node(node_id)
          if !@app_info.nil?
            return self if node_id.eql?(@app_info.node_info['id'])
            return @app_info.api.node_api_from(
              node_id: node_id,
              workspace_id: @app_info.workspace_id,
              workspace_name: @app_info.workspace_name
            )
          end
          Log.log.warn { "Cannot resolve link with node id #{node_id}, no resolver" }
          return
        rescue Rest::CallError => e
          Log.log.warn { "Cannot resolve link with node id #{node_id}: #{e.message}" }
          return
        end

        # Check if a link entry in folder has target information
        # @param entry [Hash] entry in folder
        # @return [Boolean] true if target information is available
        def entry_has_link_information(entry)
          # If target information is missing in folder, try to get it on entry
          if entry['target_node_id'].nil? || entry['target_id'].nil?
            link_entry = read("files/#{entry['id']}")
            entry['target_node_id'] = link_entry['target_node_id']
            entry['target_id'] = link_entry['target_id']
          end
          return true unless entry['target_node_id'].nil? || entry['target_id'].nil?
          Log.log.warn { "Missing target information for link: #{entry['name']}" }
          return false
        end

        # Read folder content with pagination management for gen4 (non-recursive)
        #
        # Behavior WITHOUT `Accept-Version: 4.0`:
        # - Without `page` and `per_page`: all entries are returned
        # - With `page` or `per_page`: both parameters are required, otherwise returns 400 error
        #
        # Behavior WITH `Accept-Version: 4.0`:
        # - Unavailable query parameters (ignored or return 400 error):
        #   page, sort, min_size, max_size, min_modified_time, max_modified_time,
        #   target_id, target_node_id, files_prefetch_count, name_iglob
        # - Query parameter `include`: accepted but has no effect (access_levels and recursive_counts already included)
        # - Query parameter `iteration_token`: enables pagination
        #   * Response header `X-Aspera-Next-Iteration-Token`: token for next page
        #   * Response header `X-Aspera-Total-Count`: total count of entries
        #
        # @param file_id [String] The folder file identifier
        # @param query [Hash, nil] Optional query parameters for the API request
        # @param exception [Boolean] If true, raises exceptions on errors; if false, logs warnings
        # @param path [String, nil] Optional path for logging purposes
        # @return [Array<Hash>] List of folder entries (files, folders, links)
        def read_folder_content(file_id, query = nil, exception: true, path: nil)
          folder_items = []
          begin
            query ||= {}
            headers = self.class.add_cache_control
            use_v4 = self.class.api_options[:accept_v4]
            return read("files/#{file_id}/files", query, headers: headers) unless use_v4 || query.key?('page') || query.key?('per_page')
            if use_v4
              headers[HEADER_ACCEPT_VERSION] = '4.0'
              query['per_page'] = 1000 unless query.key?('per_page')
            else
              # API v3 requires both `page` (first is 1) and `per_page`
              query['page'] = 1 unless query.key?('page')
              query['per_page'] = 1000 unless query.key?('per_page')
            end
            loop do
              Rest::Parameters.instance.spinner_cb.call(folder_items.count)
              data, http = read("files/#{file_id}/files", query, headers: headers, ret: :both)
              folder_items.concat(data)
              if use_v4
                iteration_token = http[HEADER_X_NEXT_ITER_TOKEN]
                break if iteration_token.nil? || iteration_token.empty?
                query['iteration_token'] = iteration_token
              else
                # Last page: empty, or shorter than requested
                break if data.empty? || (query.key?('per_page') && data.length < query['per_page'].to_i)
                query['page'] = query['page'].to_i + 1
              end
            end
          rescue StandardError => e
            raise e if exception
            Log.log.warn { "#{path || file_id}: #{e.class} #{e.message}" }
            Log.log.debug { (['Backtrace:'] + e.backtrace).join("\n") }
          ensure
            Rest::Parameters.instance.spinner_cb.call(folder_items.count, action: :success)
          end
          folder_items
        end

        # Recursively browse in a folder (with non-recursive method)
        # Entries of folders are processed if the processing method returns true
        # Links are processed on the respective node
        # @param method_sym [Symbol] processing method, arguments: entry, path, state
        # @param state [Object] state object sent to processing method
        # @param top_file_id [String] file id to start at (default = access key root file id)
        # @param top_file_path [String] path of top folder (default = /)
        # @para query [Hash, nil] optional query for `read`
        def process_folder_tree(method_sym:, state:, top_file_id:, top_file_path: '/', query: nil)
          Aspera.assert(!top_file_path.nil?, 'top_file_path not set')
          Log.log.debug { "process_folder_tree: node=#{@app_info ? @app_info.node_info['id'] : 'nil'}, file id=#{top_file_id},  path=#{top_file_path}" }
          # Start at top folder
          folders_to_explore = [{id: top_file_id, path: top_file_path}]
          Log.dump(:folders_to_explore, folders_to_explore)
          until folders_to_explore.empty?
            # Consume first in job list
            current_item = folders_to_explore.shift
            Log.log.debug { "Exploring #{current_item[:path]}".bg(:green) }
            # Get folder content
            folder_contents = read_folder_content(current_item[:id], query, exception: false, path: current_item[:path])
            Log.dump(:folder_contents, folder_contents)
            folder_contents.each do |entry|
              if entry.key?('error')
                Log.log.error(entry['error']['user_message']) if entry['error'].is_a?(Hash) && entry['error'].key?('user_message')
                next
              end
              current_path = File.join(current_item[:path], entry['name'])
              Log.log.debug { "process_folder_tree: checking #{current_path}" }
              # Call block, continue only if method returns true
              next unless send(method_sym, entry, current_path, state)
              # Entry type is file, folder or link
              case entry['type']
              when 'folder'
                folders_to_explore.push({id: entry['id'], path: current_path})
              when 'link'
                if entry_has_link_information(entry)
                  node_id_to_node(entry['target_node_id'])&.process_folder_tree(
                    method_sym:    method_sym,
                    state:         state,
                    top_file_id:   entry['target_id'],
                    top_file_path: current_path
                  )
                end
              end
            end
          end
        end

        # Navigate the path from given file id on current node, and return the node and file id of target.
        # If the path ends with a "/" or process_last_link is true then if the last item in path is a link, it is followed.
        # @param top_file_id [String] id initial file id
        # @param path [String] file or folder path (end with "/" is like setting process_last_link)
        # @param process_last_link [Boolean] if true, follow the last link
        # @return [NodeFileId] Full reference to file on node
        def resolve_api_fid(top_file_id, path, process_last_link = false)
          Aspera.assert_type(top_file_id, String)
          Aspera.assert_type(path, String)
          process_last_link ||= path.end_with?(PATH_SEPARATOR)
          path_elements = path.split(PATH_SEPARATOR).reject(&:empty?)
          return NodeFileId.new(self, top_file_id) if path_elements.empty?
          resolve_state = {path: path_elements, consumed: [], result: nil, process_last_link: process_last_link}
          process_folder_tree(method_sym: :process_api_fid, state: resolve_state, top_file_id: top_file_id)
          Aspera.assert(!resolve_state[:result].nil?, type: ParameterError) { "Entry not found: #{resolve_state[:path].first} in /#{resolve_state[:consumed].join(PATH_SEPARATOR)}" }
          Log.log.debug { "resolve_api_fid: #{path} -> #{resolve_state[:result].node_api.base_url} #{resolve_state[:result].file_id}" }
          return resolve_state[:result]
        end

        # Given a list of paths, finds a common root and list of sub-paths
        # @param top_file_id [String] Root file id
        # @param paths [Array(Hash)] List of paths
        # @return [Array<(NodeFileId, Array<Hash>)>] Tuple containing the file identifier and paths
        #   - [0] NodeFileId: Reference to the file on the node
        #   - [1] Array<Hash>: Transfer paths, each Hash having:
        #     - 'source' [String]: Source path
        #     - 'destination' [String]: Destination path (optional)
        def resolve_api_fid_paths(top_file_id, paths)
          Aspera.assert_type(paths, Array)
          Aspera.assert(paths.size.positive?, 'paths must not be empty')
          split_sources = paths.map { |p| Pathname(p['source']).each_filename.to_a }
          root = []
          split_sources.map(&:size).min.times do |i|
            parts = split_sources.map { |s| s[i] }
            break unless parts.uniq.size == 1
            root << parts.first
          end
          source_folder = File.join(root)
          source_paths = paths.each_with_index.map do |p, i|
            m = {'source' => File.join(split_sources[i][root.size..])}
            m['destination'] = p['destination'] if p.key?('destination')
            m
          end
          apifid = resolve_api_fid(top_file_id, source_folder, true)
          # If a single item
          if source_paths.size.eql?(1)
            # Get precise info in this element
            file_info = apifid.node_api.read("files/#{apifid.file_id}")
            source_paths =
              case file_info['type']
              when 'file'
                # If the single source is a file, we need to split into folder path and filename
                src_dir_elements = source_folder.split(Api::PATH_SEPARATOR)
                filename = src_dir_elements.pop
                apifid = resolve_api_fid(top_file_id, src_dir_elements.join(Api::PATH_SEPARATOR), true)
                # Filename is the last one, source folder is what remains
                [{'source' => filename}]
              when 'link', 'folder'
                # Single source is 'folder' or 'link'
                # TODO: add this ? , 'destination'=>file_info['name']
                [{'source' => '.'}]
              else Aspera.error_unexpected_value(file_info['type']) { 'source type' }
              end
          end
          [apifid, source_paths]
        end

        # Recursively find files matching lambda
        # @param top_file_id [String] Search root
        # @param test_lambda [Proc] Test function
        def find_files(top_file_id, test_lambda)
          Log.log.debug { "find_files: file id=#{top_file_id}" }
          find_state = {found: [], test_lambda: test_lambda}
          process_folder_tree(method_sym: :process_find_files, state: find_state, top_file_id: top_file_id)
          return find_state[:found]
        end

        # Recursively list all files and folders
        def list_files(top_file_id, query: nil)
          find_state = {found: []}
          process_folder_tree(method_sym: :process_list_files, state: find_state, top_file_id: top_file_id, query: query)
          return find_state[:found]
        end

        # Get a base download transfer spec (gen3)
        # @return [Hash] Base transfer spec
        def base_spec
          create(
            'files/download_setup',
            {transfer_requests: [{transfer_request: {paths: [{source: '/'}]}}]}
          )['transfer_specs'].first&.fetch('transfer_spec')
        end

        # Get generic part of transfer spec with transport parameters only
        # @return [Hash] Base transfer spec
        def transport_params
          @std_t_spec_cache ||= base_spec.slice(*Aspera::Transfer::Spec::TRANSPORT_FIELDS).freeze
        end

        # @return [String, nil] Secret of the access key with Basic authentication, which is in the token of the transfers, `nil` for a bearer token
        def access_key_secret
          auth_params[:type].eql?(:basic) ? auth_params[:password] : nil
        end

        # Create transfer spec for gen4
        # @param file_id   [String]   Destination or source folder (id)
        # @param direction [Symbol]   One of Transfer::Spec::DIRECTION_SEND, Transfer::Spec::DIRECTION_RECEIVE
        # @param ts_merge  [Hash,nil] Additional transfer spec to merge
        def transfer_spec_gen4(file_id, direction, ts_merge = nil)
          ak_name = nil
          ak_token = nil
          case auth_params[:type]
          when :basic
            ak_name = auth_params[:username]
            Aspera.assert(auth_params[:password], 'no secret in node object')
            ak_token = Rest.basic_authorization(auth_params[:username], auth_params[:password])
          when :oauth2
            ak_name = params[:headers][HEADER_X_ASPERA_ACCESS_KEY]
            # Get bearer token, possibly use cache
            ak_token = oauth.authorization
          when :none
            ak_name = params[:headers][HEADER_X_ASPERA_ACCESS_KEY]
            ak_token = params[:headers]['Authorization']
          else Aspera.error_unexpected_value(auth_params[:type])
          end
          transfer_spec = {
            'direction' => direction,
            'token'     => ak_token,
            'tags'      => {
              Aspera::Transfer::Spec::TAG_RESERVED => {
                'node' => {
                  'access_key' => ak_name,
                  'file_id'    => file_id
                }
              }
            }
          }
          # Add specials tags (cos)
          add_tspec_info(transfer_spec)
          transfer_spec.deep_merge!(ts_merge) unless ts_merge.nil?
          # Add application specific tags (AoC)
          @app_info&.api&.add_ts_tags(transfer_spec: transfer_spec, app_info: @app_info)
          # Add remote host info
          if self.class.api_options[:standard_ports]
            # Get default TCP/UDP ports and transfer user
            transfer_spec.merge!(Aspera::Transfer::Spec::AK_TSPEC_BASE)
            # By default: same address as node API
            transfer_spec['remote_host'] = URI.parse(base_url).host
            # AoC allows specification of other url (in UI: `Transfer endpoint (optional)`): it receives the token, checked by the application
            transfer_host = @app_info&.transfer_host(secret: access_key_secret)
            transfer_spec['remote_host'] = transfer_host unless transfer_host.nil?
            info = read('info')
            # Get the transfer user from info on access key
            transfer_spec['remote_user'] = info['transfer_user'] if info['transfer_user']
            # Get settings from name.value array to hash key.value
            settings = info['settings']&.to_h { |i| [i['name'], i['value']] }
            # Check WSS ports
            Aspera::Transfer::Spec::WSS_FIELDS.each do |i|
              transfer_spec[i] = settings[i] if settings.key?(i)
            end if settings.is_a?(Hash)
          else
            transfer_spec.merge!(transport_params)
          end
          Aspera.assert_values(transfer_spec['remote_user'], [Aspera::Transfer::Spec::ACCESS_KEY_TRANSFER_USER], type: :warn) { 'transfer user' }
          return transfer_spec
        end

        # Executes `GET` call in loop using `iteration_token` (`/ops/transfers`)
        # @param iteration [Array]   a single element array with the iteration token or nil
        # @param call_args [Hash]    additional arguments to pass to `Rest::Client#call`
        # @return [Array] list of items returned by the API call
        def read_with_paging(subpath, query = nil, iteration: nil, **call_args)
          Aspera.assert_type(iteration, Array, NilClass) { 'iteration' }
          Aspera.assert_type(query, Hash, NilClass) { 'query' }
          Aspera.assert(!call_args.key?(:query), ':query must not be in call_args (use query parameter)')
          query = {} if query.nil?
          query[:iteration_token] = iteration[0] unless iteration.nil? || iteration[0].nil?
          max = query.delete(Rest::List::MAX_ITEMS)
          # Return empty list immediately if max is 0
          return [] if max&.zero?
          item_list = []
          loop do
            data, http = read(subpath, query, **call_args, ret: :both)
            Aspera.assert_type(data, Array) { "Expected data to be an Array, got: #{data.class}" }
            # no data
            break if data.empty?
            item_list.concat(data)
            # Check if we reached the max limit
            if max&.<=(item_list.length)
              item_list = item_list.slice(0, max)
              break
            end
            # Update progress spinner
            Rest::Parameters.instance.spinner_cb.call(item_list.length)
            # Parse Link header according to RFC 8288 to extract next iteration token
            next_url = LinkHeader.parse(http['Link']).find_href(rel: 'next')
            next_iteration_token = nil
            if next_url
              begin
                parsed_uri = URI.parse(next_url)
                query_params = Rest.query_to_h(parsed_uri.query) if parsed_uri.query
                next_iteration_token = query_params['iteration_token'] if query_params
              rescue URI::InvalidURIError => e
                Log.log.warn { "Invalid URI in Link header: #{next_url} - #{e.message}" }
              end
            end
            # Stop if no next token
            break if next_iteration_token.nil?
            # Stop if same token as current (infinite loop protection)
            break if next_iteration_token.eql?(query[:iteration_token])
            # Update token for next iteration
            query[:iteration_token] = next_iteration_token
          end
          # Signal completion
          Rest::Parameters.instance.spinner_cb.call(action: :success)
          # save iteration token if needed
          iteration[0] = query[:iteration_token] unless iteration.nil?
          item_list
        end

        # Read resource content with pagination (page, per_page)
        #
        # @param subpath [String] API Path
        # @param query [Hash, nil] Optional query parameters for the API request
        # @param kwargs [Hash] Other parameters for Rest::Client#read
        #
        # @return [Array<Hash>] List of folder entries (files, folders, links)
        # @raise [Rest::CallError] If a page cannot be read: no partial list is returned
        def read_with_pages(subpath, query = nil, **kwargs)
          items = []
          query ||= {}
          query['per_page'] ||= 500
          query['page'] ||= 1
          suffix = nil
          loop do
            Rest::Parameters.instance.spinner_cb.call("#{items.count}#{suffix}")
            data, http = read(subpath, query, **kwargs, ret: :both)
            items.concat(data)
            break if data.length < query['per_page']
            suffix ||= "/#{http[HEADER_X_TOTAL_COUNT]}" if http[HEADER_X_TOTAL_COUNT]
            query['page'] += 1
          end
          Rest::Parameters.instance.spinner_cb.call(items.count, action: :success)
          items
        rescue StandardError
          Rest::Parameters.instance.spinner_cb.call(action: :fail)
          raise
        end

        private

        # Method called in loop for each entry for `resolve_api_fid`
        # @return [Boolean] `true` to continue digging, `false` to stop processing: set state[:result] if found
        def process_api_fid(entry, path, state)
          # Stop digging here if already found, or if not the next path element directly under the consumed path (not a sibling)
          return false if state[:path].empty? || !path.eql?(File.join(PATH_SEPARATOR, *state[:consumed], state[:path].first))
          # Ok it matches, so we remove the match, and continue digging
          state[:consumed].push(state[:path].shift)
          path_fully_consumed = state[:path].empty?
          case entry['type']
          when 'file'
            # File must be terminal
            raise "#{entry['name']} is a file, expecting folder to find: #{state[:path]}" unless path_fully_consumed
            # It's terminal, we found it
            Log.log.debug { "process_api_fid: found #{path} -> #{entry['id']}" }
            state[:result] = NodeFileId.new(self, entry['id'])
            return false
          when 'folder'
            if path_fully_consumed
              # We found it
              state[:result] = NodeFileId.new(self, entry['id'])
              return false
            end
          when 'link'
            if path_fully_consumed
              if state[:process_last_link]
                # We found it
                other_node = nil
                other_node = node_id_to_node(entry['target_node_id']) if entry_has_link_information(entry)
                Aspera.assert(!other_node.nil?, type: EntityNotFound) { 'Cannot resolve link' }
                state[:result] = NodeFileId.new(other_node, entry['target_id'])
              else
                # We found it but we do not process the link
                state[:result] = NodeFileId.new(self, entry['id'])
              end
              return false
            end
          else Aspera.error_unexpected_value(entry['type'], type: :warn) { 'folder entry type' }
          end
          # Continue to dig folder
          return true
        end

        # Method called in loop for each entry for `find_files`
        def process_find_files(entry, path, state)
          state[:found].push(entry.merge({'path' => path})) if state[:test_lambda].call(entry)
          # Test all files deeply
          return true
        end

        # Method called in loop for each entry for `list_files`
        def process_list_files(entry, path, state)
          state[:found].push(entry.merge({'path' => path}))
          return false
        end
      end
      # Errors of the transfer specs in the answer of `upload_setup` and `download_setup`
      Rest::ErrorAnalyzer.instance.add_handler(Api::ERROR_TRANSFER_SPECS) do |context|
        data = context[:data]
        next unless data.is_a?(Hash) && data['transfer_specs'].is_a?(Array)
        errors = data['transfer_specs'].filter_map { |res| res.dig(*%w[transfer_spec error]) || res['error'] }.grep(Hash)
        next if errors.empty?
        {messages: errors.map { |err| err.values.join(': ') }}
      end
      # `GET /license` answers code 200 with `failure` (e.g. missing ACL of the node user, invalid license)
      Rest::ErrorAnalyzer.instance.add_simple_handler(name: Api::ERROR_LICENSE, path: ['failure'], always: true)
    end
  end
end
