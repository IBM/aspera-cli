# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../schema/registry'
require_relative '../../cli/plugins/oauth'
require_relative '../../cli/hints'
require_relative '../../cli/mailer'
require_relative '../node/commands'
require_relative '../ats/commands'
require_relative '../../cli/special_values'
require_relative '../../environment'
require_relative '../../cli/wizard'
require_relative '../node/agent'
require_relative '../../transfer/result'
require_relative '../../transfer/spec'
require_relative 'api'
require_relative 'admin_resources'
require_relative '../node/api'
require_relative '../../persistency_action_once'
require_relative '../../id_generator'
require_relative '../../assert'
require_relative 'graphql'
require_relative '../../rainbow'
require_relative '../xfer/transfer_agent'
require_relative '../faspex4/gateway_options'
require 'securerandom'
require 'date'
using Rainbow

module Aspera
  module Plugins
    module Aoc
      class Commands < Cli::Plugins::Base
        # Keys of the schemas of the bundle (see `plugin.yaml`): AoC API, AoC Automation API, options
        AOC_SCHEMA = 'aoc'
        AUTOMATION_SCHEMA = 'automation'
        PACKAGE_FOLDER_OPTIONS = 'aoc_opts:components.schemas.PackageFolderOptions'
        # default redirect for AoC web auth
        REDIRECT_LOCALHOST = 'http://localhost:12345'
        # admin objects that can be manipulated (see admin_resources.rb)
        ADMIN_OBJECTS = AdminResources::OBJECTS
        # query to list fully received packages
        PACKAGE_RECEIVED_BASE_QUERY = {
          'archived'    => false,
          'has_content' => true,
          'received'    => true,
          'completed'   => true
        }.freeze
        PACKAGE_LIST_DEFAULT_FIELDS = %w[id name created_at files_completed bytes_transferred].freeze

        private_constant :REDIRECT_LOCALHOST, :ADMIN_OBJECTS, :PACKAGE_RECEIVED_BASE_QUERY, :PACKAGE_LIST_DEFAULT_FIELDS
        application_name 'Aspera on Cloud'

        class << self
          # @return [Hash,NilClass]
          def detect(base_url)
            # no protocol ?
            base_url = "https://#{base_url}" unless base_url.match?(%r{^[a-z]{1,6}://})
            # only org provided ?
            base_url = "#{base_url}.#{Api::SAAS_DOMAIN_PROD}" unless base_url.include?('.')
            # AoC is only https
            return unless base_url.start_with?('https://')
            location = Rest::Client.new(base_url: base_url, redirect_max: 0).call(operation: 'GET', subpath: 'auth/ping', exception: false, ret: :resp)['Location']
            return if location.nil?
            redirect_uri = URI.parse(location)
            od = Api.split_org_domain(URI.parse(base_url))
            return unless redirect_uri.path.end_with?("oauth2/#{od[:organization]}/login")
            # either in standard domain, or product name in page
            return {
              version: Api.saas_url?(base_url) ? 'SaaS' : 'Self-managed',
              url:     base_url
            }
          end

          # Get folder path that does not exist
          # @param base   [String]  Base folder path
          # @param always [Boolean] `true` always add number, `false` only if base folder already exists
          # @return [String] Folder path that does not exist, with possible .<number> extension
          def next_available_folder(base, always: false)
            counter = always ? 1 : 0
            loop do
              result = counter.zero? ? base : "#{base}.#{counter}"
              return result unless Dir.exist?(result)
              counter += 1
            end
          end

          # Get folder path that does not exist
          # If it exists, an extension is added
          # or a sequential number if extension == :seq
          # @param package_info       [Hash]   Package information
          # @param destination_folder [String] Base folder
          # @param fld                [Array]  List of fields of package
          # @return [String] Folder path in destination folder
          def unique_folder(package_info, destination_folder, fld: nil, seq: false, opt: false)
            Aspera.assert_array_all(fld, String, type: Cli::BadArgument) { 'fld' }
            Aspera.assert_values(fld.length, [1, 2], type: Cli::BadArgument) { 'fld length' }
            # Existence is checked in the destination folder
            folder = File.join(destination_folder, Environment.instance.sanitized_filename(package_info[fld[0]].to_s))
            if seq
              folder = next_available_folder(folder, always: !opt)
            elsif fld[1] && (Dir.exist?(folder) || !opt)
              # NOTE: it might already exist
              folder = "#{folder}.#{Environment.instance.sanitized_filename(package_info[fld[1]].to_s)}"
            end
            folder
          end

          # @return [String] AoC REST path for an admin resource type
          def aoc_res_path(res)
            cfg = ADMIN_OBJECT_CONFIG.fetch(res, {})
            return cfg[:path] if cfg[:path]
            return res.to_s if cfg[:singleton]
            "#{res}s".gsub(/ys$/, 'ies')
          end

          # Path of an endpoint in the OpenAPI description: AoC accepts the prefix `admin/` on all endpoints, the description has none
          # @param path [String] REST path, e.g. `admin/client_access_keys`
          # @return [String] path in the OpenAPI description, e.g. `client_access_keys`
          def aoc_schema_path(path) = path.delete_prefix('admin/')

          # @return [Hash] {path:, create_path:, schema_path:, ops:, id_result:, require_ws_id:, list_fields:, schema:, modify_schema:, query_component:}
          def aoc_res_cfg(res)
            cfg         = ADMIN_OBJECT_CONFIG.fetch(res, {})
            path        = aoc_res_path(res)
            create_path = cfg[:create_path] || path
            schema_path = aoc_schema_path(path)
            ops         = cfg[:ops] || (cfg[:singleton] ? %i[show] : Cli::Plugins::Base::Operations::ALL + (cfg[:extra_ops] || []))
            in_schema   = cfg[:schema] != false
            {
              path:            path,
              create_path:     create_path,
              schema_path:     schema_path,
              ops:             ops,
              id_result:       cfg[:id_result] || 'id',
              require_ws_id:   cfg[:require_ws_id] || false,
              list_fields:     cfg.key?(:list_fields) ? cfg[:list_fields] : %w[id name],
              schema:          (Schema::Registry.req_body(AOC_SCHEMA, "#{aoc_schema_path(create_path)}.post") if in_schema),
              modify_schema:   (Schema::Registry.req_body(AOC_SCHEMA, "#{schema_path}#{'/{id}' unless cfg[:singleton]}.put") if in_schema),
              query_component: AOC_SCHEMA
            }
          end

          # Optional `Hash` argument of short link create and modify, merged into the request body
          # @param endpoint [String] endpoint of the request body schema, e.g. `short_links.post`
          # @return [Hash] argument declaration
          def short_link_argument(endpoint)
            {
              name: :short_link, type: Hash, mandatory: false, default: {},
              description: 'Merged into the request body, and: `password` (link password), `access_levels` (shared folder only)',
              schema: Schema::Registry.req_body(AOC_SCHEMA, endpoint)
            }
          end

          # DSL class method: declare the 5 short link leaf commands under the given node.
          # The node itself is declared by the caller, with its arguments and setup.
          # @param parent [Symbol, Array<Symbol>] path relative to current scope, e.g. :short_link
          def short_link_commands(parent)
            commands_under(parent) do
              command(
                :create, description: operation_description(:create, 'short link'),
                arguments: [short_link_argument('short_links.post')],
                action: ->(short_link: {}, **ctx) { short_link_create(short_link, **ctx) }
              )
              command(
                :modify, description: operation_description(:modify, 'short link'),
                arguments: [{name: :short_link_id, type: :identifier}, short_link_argument('short_links/{id}.put')],
                action: ->(short_link: {}, **ctx) { short_link_modify(short_link, **short_link_fetch_list(**ctx), **ctx) }
              )
              command(
                :list, description: operation_description(:list, 'short link'), query_schema: SHORT_LINK_QUERY_SCHEMA,
                action: ->(**ctx) { short_link_list(**short_link_fetch_list(**ctx)) }
              )
              command(
                :show, description: operation_description(:show, 'short link'),
                arguments: [{name: :short_link_id, type: :identifier}],
                action: ->(**ctx) { short_link_show(**short_link_fetch_list(**ctx), **ctx) }
              )
              command(
                :delete, description: operation_description(:delete, 'short link'),
                arguments: [{name: :short_link_id, type: :identifier}],
                action: ->(**ctx) { short_link_delete(**short_link_fetch_list(**ctx), **ctx) }
              )
            end
          end
        end

        # @param wizard  [Cli::Wizard] The wizard object
        # @param app_url [String] Tested URL
        # @return [Hash] :preset_value, :test_args
        def wizard(wizard, app_url)
          pub_link_info = Api.link_info(app_url)
          # public link case
          if pub_link_info.key?(:token)
            pub_api = Rest::Client.new(base_url: "https://#{URI.parse(pub_link_info[:url]).host}/api/v1")
            pub_info = pub_api.read('env/url_token_check', {token: pub_link_info[:token]})
            preset_value = {link: app_url}
            preset_value[:password] = options.get_option(:password, mandatory: true) if pub_info['password_protected']
            return {
              preset_ids:   [],
              preset_value: preset_value,
              test_args:    'organization'
            }
          end
          # make username mandatory for jwt, this triggers interactive input
          wiz_username = options.get_option(:username, mandatory: true)
          wizard.check_email(wiz_username)
          # Set the pub key and jwt tag in the user's profile automatically
          auto_set_pub_key = false
          auto_set_jwt = false
          # use browser authentication to bootstrap
          use_browser_authentication = false
          private_key = wizard.ask_private_key(
            user: wiz_username,
            url: app_url,
            page: [Environment.char('👤'), 'Account Settings', 'Profile', 'Public Key']
          )
          client_id = options.get_option(:client_id)
          client_secret = options.get_option(:client_secret)
          if client_id.nil? || client_secret.nil?
            use_generic_client = options.get_option(:use_generic_client)
            # Default depends on URL
            use_generic_client = Api.saas_url?(app_url) if use_generic_client.nil?
            if use_generic_client
              client_id = client_secret = nil
              formatter.display_status('Using global client_id.')
            else
              formatter.display_status('Using organization specific client_id.')
              formatter.display_status('Please login to your Aspera on Cloud instance.'.red)
              wizard.display_navigation(Environment.char('𓃑'), 'Admin', 'Integrations', 'API Clients')
              formatter.display_status('Check or create in integration:')
              formatter.display_status('- name: cli')
              formatter.display_status("- redirect uri: #{REDIRECT_LOCALHOST}")
              formatter.display_status('- origin: localhost')
              formatter.display_status('Use the generated client id and secret in the following prompts.'.red)
              Environment.instance.open_uri("#{app_url}/admin/integrations/api-clients")
              client_id = options.get_option(:client_id, mandatory: wizard.required)
              client_secret = options.get_option(:client_secret, mandatory: wizard.required)
              # use_browser_authentication = true
            end
          end
          if use_browser_authentication
            formatter.display_status('We will use web authentication to bootstrap.')
            auto_set_pub_key = true
            auto_set_jwt = true
            Aspera.error_not_implemented
            # aoc_api.oauth.grant_method = :web
            # aoc_api.oauth.scope = Api::Scope::ADMIN
            # aoc_api.oauth.specific_parameters[:redirect_uri] = REDIRECT_LOCALHOST
          end
          myself = aoc_api.read('self')
          if auto_set_pub_key
            Aspera.assert(myself['public_key'].empty?, 'Public key is already set in profile (use wizard key override=yes)', type: Cli::Error) unless option_override
            formatter.display_status('Updating profile with the public key.')
            aoc_api.update("users/#{myself['id']}", {'public_key' => pub_key_pem})
          end
          if auto_set_jwt
            formatter.display_status('Enabling JWT for client')
            aoc_api.update("clients/#{options.get_option(:client_id)}", {'jwt_grant_enabled' => true, 'explicit_authorization_required' => false})
          end
          return {
            preset_ids:   [myself['email'], client_id].compact,
            preset_value: {
              url:           app_url,
              username:      myself['email'],
              auth:          :jwt.to_s,
              private_key:   private_key,
              client_id:     client_id,
              client_secret: client_secret
            }.compact,
            test_args:    'user profile show'
          }
        end

        option :workspace,         description: 'Name of workspace', allowed: [String, NilClass], default: Api::DEFAULT_WORKSPACE
        option :new_user_option,   description: 'New user creation option for unknown package recipients', allowed: [Hash, NilClass]
        option :validate_metadata, description: 'Validate shared inbox metadata', allowed: Cli::Option::Type::BOOLEAN, default: true
        option :package_folder,    schema: PACKAGE_FOLDER_OPTIONS
        option :use_generic_client, description: 'Wizard: AoC: use global or org specific jwt client id (default: global for SaaS URL)', allowed: Cli::Option::Type::BOOLEAN

        use_options Node::Commands
        # After `use_options`: options of the plugin, then of `Oauth`
        include Cli::Plugins::Oauth
        describe_option :url, 'URL of the organization, e.g. https://<ORG>.ibmaspera.com, or a public or private link'
        describe_option :username, 'Email of the user (subject of the token for `jwt`)'
        describe_option :password, 'Password of a protected public link, or cookie of the session (authentication `boot`)'

        def initialize(**_)
          super
          @cache_workspace_info = nil
          @cache_home_node_file = nil
          @cache_api_aoc = nil
          @scope = Api::Scope::USER
        end

        # Change API scope for subsequent calls, re-instantiate API object
        # @param new_scope [String] New scope
        def change_api_scope(new_scope)
          # Discard cache
          @cache_api_aoc = nil
          @scope = new_scope
          nil
        end

        # Create an API object with the options from CLI, but with a different subpath
        # @param base_path [String] Base path for APIs.
        # @return [Api] API object for AoC (is Rest::Client)
        def api_from_options(base_path)
          # Get all existing OAuth kwargs from `options`.
          api = Api.new(
            scope:         @scope,
            subpath:       base_path,
            secret_finder: context.secret_finder,
            **Cli::Plugins::Oauth.kwargs_from_options(options)
          )
          Cli::Security.instance.service_url(api.base_url, from: options.get_option(:url)) # not at the URL of the organization
          # User set a workspace ?
          # @type [String, nil]
          workspace = options.get_option(:workspace)
          if !workspace.nil? && (m = Cli::Parser.percent_selector(workspace))
            case m[:field]
            when 'name' then api.ws_ids[:name] = m[:value]
            when 'id' then api.ws_ids[:id] = m[:value]
            else Aspera.error_unexpected_value(m[:field]) { 'workspace selector: only `name` or `id`' }
            end
          else
            api.ws_ids[:name] = workspace
          end
          api
        end

        # AoC Rest object
        # @return [Api] API object for AoC (is Rest::Client)
        def aoc_api
          if @cache_api_aoc.nil?
            @cache_api_aoc = api_from_options(Api::API_V1)
            transfer.httpgw_url_cb = lambda do
              organization = @cache_api_aoc.read('organization')
              # @cache_api_aoc.current_user_info['connect_disabled']
              organization['http_gateway_server_url'] if organization['http_gateway_enabled'] && organization['http_gateway_server_url']
            end
          end
          return @cache_api_aoc
        end

        # Generate or update Hash with workspace id and name (option), if not already set
        # @param hash   [Hash,nil] Optional base `Hash` (modified)
        # @param string [Boolean] `true` to set key as `String`, else as `Symbol`
        # @param name   [Boolean] Include name
        # @return [Hash{Symbol, String => String}] the modified hash containing:
        #   * `workspace_id` [String] the unique identifier.
        #   * `workspace_name` [String] (optional) the name, included if `name` is true.
        # @note The key type (String or Symbol) depends on the `string` parameter.
        def workspace_id_hash(hash = nil, string: false, name: false)
          info = aoc_api.workspace_info
          hash = {} if hash.nil?
          fields = %i[id]
          fields.push(:name) if name
          fields.each do |i|
            k = "workspace_#{i}"
            k = k.to_sym unless string
            hash[k] = info[i] unless info[i].nil? || hash.key?(k)
          end
          return hash
        end

        # List all entities, given additional, default and user's queries
        # @param resource_class_path [String]     path to query on API
        # @param fields              [Array, nil] fields to display
        # @param base_query          [Hash]       a query applied always
        # @param default_query       [Hash]       default query unless overridden by user
        # @param query_component     [String, nil] registry component key; when set, --query=help shows filter schema
        # @yieldparam query [Hash] The user's or default query for modification
        # @param schema_path [String, nil] path in the API description, when the REST path has identifiers (e.g. `packages/{id}/download_counts`)
        def result_list(resource_class_path, fields: nil, base_query: {}, default_query: {}, query_component: nil, schema_path: nil)
          Aspera.assert_type(base_query, Hash)
          Aspera.assert_type(default_query, Hash)
          qs_path = query_component ? Schema::Registry.query_params(query_component, schema_path || aoc_schema_path(resource_class_path)) : nil
          query = query_read_delete(default: default_query, schema: qs_path)
          # caller may add specific modifications or checks to query
          yield(query) if block_given?
          result = aoc_api.read_with_paging(resource_class_path, with_base_query(base_query, query).compact)
          return Cli::Result::ObjectList.new(result[:items], fields: fields, total: result[:total])
        end

        # Query of a command: the parameters that it sets (e.g. the identifier of its argument) cannot be changed by the query of the user
        # @param base_query [Hash]      Parameters set by the command
        # @param query      [Hash, nil] Query of the user (option `query`), or default query
        # @return [Hash] Both, with `String` keys: for a parameter with several values (name ending with `[]`, e.g. `embed[]`), the values of the user are added
        # @raise [Cli::BadArgument] If the query of the user gives another value to a parameter set by the command
        def with_base_query(base_query, query)
          result = base_query.transform_keys(&:to_s)
          return result if query.nil?
          Aspera.assert_type(query, Hash, type: Cli::BadArgument) { 'query' }
          query.each do |key, value|
            key = key.to_s
            if !result.key?(key) || result[key].eql?(value)
              result[key] = value
            elsif key.end_with?('[]')
              result[key] = (Array(result[key]) + Array(value)).uniq
            else
              raise Cli::BadArgument, "query: parameter #{key} is set by the command (#{result[key]}): remove it from option query"
            end
          end
          result
        end

        # Translates `dropbox_name` to `dropbox_id` and fills current workspace_id
        def resolve_dropbox_name_default_ws_id(query)
          if query.key?('dropbox_name')
            # convenience: specify name instead of id
            Aspera.assert(!query.key?('dropbox_id'), type: Cli::BadArgument) { 'Use field dropbox_name or dropbox_id, not both' }
            # TODO : craft a query that looks for dropbox only in current workspace
            query['dropbox_id'] = aoc_api.lookup_with_q('dropboxes', value: query.delete('dropbox_name'))['id']
          end
          workspace_id_hash(query, string: true)
          # by default show dropbox packages only for dropboxes
          query['exclude_dropbox_packages'] = !query.key?('dropbox_id') unless query.key?('exclude_dropbox_packages')
        end

        # List all packages from the API using the current `--query` option.
        # The special `max` key is extracted *before* the API call and returned separately,
        # so callers that apply a post-API filter (e.g. once_only) can enforce the limit
        # after filtering rather than before.
        # @return [Array(Hash, Integer, nil)] [{items:,total:} paging result, max (or nil)]
        def list_all_packages_with_query
          query = query_read_delete(default: {}, schema: Schema::Registry.query_params(AOC_SCHEMA, 'packages'))
          Aspera.assert_type(query, Hash, type: Cli::BadArgument) { 'query' }
          PACKAGE_RECEIVED_BASE_QUERY.each { |k, v| query[k] = v unless query.key?(k) }
          resolve_dropbox_name_default_ws_id(query)
          # Extract `max` before paging so callers can apply it after post-API filtering
          max_items = query.delete(Rest::List::MAX_ITEMS)&.to_i
          return aoc_api.read_with_paging('packages', query.compact), max_items
        end

        # Arguments of the node-to-node `transfer` command (files, admin node do, shared folder node)
        TRANSFER_ARGS = [{name: :direction, allowed: %i[push pull]}, {name: :source_folder}].freeze
        # Mount of the Node plugin Gen4 commands (`node access_keys do <id> ...`), instance: set per mount point
        NODE_GEN4_MOUNT = AdminResources::NODE_GEN4_MOUNT
        # Package identifier argument, `%name:` selector (lookup method shared with `admin package`)
        PACKAGE_ID_ARG = {name: :package_id, type: :identifier, lookup: :lookup_aoc_package_id}.freeze
        # Resource of analytics events (`admin analytics transfers|files`)
        EVENT_RESOURCE_TYPE_ARG = {name: :event_resource_type, allowed: %i[organizations users nodes]}.freeze
        EVENT_RESOURCE_ID_ARG = {name: :event_resource_id, description: 'Resource identifier, empty for the one of the current user'}.freeze
        private_constant :TRANSFER_ARGS, :NODE_GEN4_MOUNT, :PACKAGE_ID_ARG, :EVENT_RESOURCE_TYPE_ARG, :EVENT_RESOURCE_ID_ARG

        # Node API on a Gen4 node, and its root file id.
        # @param node_id [String]      Node identifier
        # @param file_id [String, nil] Root file id; if nil, the access key root file id is used
        # @param scope   [String, nil] node scope (Node::Api::Scope::USER/ADMIN), or nil (requires secret)
        # @return [Array(Node::Api, String)]
        def nodegen4_root(node_id, file_id: nil, scope: nil)
          node_api = aoc_api.node_api_from(
            node_id:        node_id,
            scope:          scope,
            **workspace_id_hash(name: true)
          )
          file_id = node_api.read("access_keys/#{node_api.app_info.node_info['access_key']}")['root_file_id'] if file_id.nil?
          [node_api, file_id]
        end

        # Node plugin for Gen4 commands on a node, with the seed ctx of its `access_keys do` sub-tree.
        # Used as `instance:` of mounts of NODE_GEN4_MOUNT.
        # @return [Array(Node, Hash)]
        def nodegen4_plugin(node_id, file_id: nil, scope: nil)
          node_api, file_id = nodegen4_root(node_id, file_id: file_id, scope: scope)
          [Node::Commands.new(context: context, api: node_api), {do_root_file_id: file_id}]
        end

        # Node-to-node transfer: client side is agent, server side is transfer server, in same workspace.
        # @param direction     [Symbol] :push or :pull
        # @param source_folder [String] source folder
        # @return [Result]
        def nodegen4_transfer(node_id, direction:, source_folder:, file_id: nil, scope: nil)
          top_node_api, file_id = nodegen4_root(node_id, file_id: file_id, scope: scope)
          case direction
          when :push
            client_direction = Aspera::Transfer::Spec::DIRECTION_SEND
            client_folder = source_folder
            server_folder = transfer.destination_folder(client_direction)
          when :pull
            client_direction = Aspera::Transfer::Spec::DIRECTION_RECEIVE
            client_folder = transfer.destination_folder(client_direction)
            server_folder = source_folder
          else Aspera.error_unexpected_value(direction) { 'direction' }
          end
          client_apifid = top_node_api.resolve_api_fid(file_id, client_folder)
          server_apifid = top_node_api.resolve_api_fid(file_id, server_folder)
          # The transfer spec of the server node, with its token, goes to the client node (URL given by AoC)
          server_node = server_apifid.node_api
          aoc_api.check_token_receiver(node_info: server_node.app_info.node_info, secret: server_node.access_key_secret, receiver: client_apifid.node_api.base_url)
          # force node as transfer agent
          transfer.agent_instance = Node::Agent.new(
            url:      client_apifid.node_api.base_url,
            username: client_apifid.node_api.app_info.node_info['access_key'],
            password: client_apifid.node_api.oauth.authorization,
            root_id:  client_apifid.file_id
          )
          # additional node to node TS info
          add_ts = {
            'remote_access_key'   => server_apifid.node_api.app_info.node_info['access_key'],
            'destination_root_id' => server_apifid.file_id,
            'source_root_id'      => client_apifid.file_id
          }
          Xfer::TransferAgent.result_transfer(transfer.start(server_apifid.node_api.transfer_spec_gen4(
            server_apifid.file_id,
            client_direction,
            add_ts
          ), direction: client_direction))
        end

        # Per-resource configuration for admin CRUD resources (see admin_resources.rb)
        ADMIN_OBJECT_CONFIG = AdminResources::CONFIG
        private_constant :ADMIN_OBJECT_CONFIG

        # Instance delegators so instance methods can call aoc_res_path/aoc_res_cfg/aoc_schema_path without self.class.
        def aoc_res_path(res)     = self.class.aoc_res_path(res)
        def aoc_res_cfg(res)      = self.class.aoc_res_cfg(res)
        def aoc_schema_path(path) = self.class.aoc_schema_path(path)

        # Known fixed set of AoC application types (verified against API: activity, automation, files, packages)
        APP_TYPES = %i[activity automation files packages].freeze

        ADMIN_ACTIONS = (%i[bearer_token application ats usage_reports analytics subscription auth_providers integrations] + ADMIN_OBJECTS).freeze

        # Build analytics REST API (shared by action_admin_analytics_*)
        def build_analytics_api
          Rest::Client.new(**aoc_api.params.deep_merge({
            base_url: "#{aoc_api.base_url.gsub('/api/v1', '')}/analytics/v2",
            auth:     {params: {scope: Api::Scope::ADMIN_USER}}
          }))
        end

        # Purpose of a short link, by link type (the purpose of its URL token depends on the shared resource)
        SHORT_LINK_PURPOSES = {public: 'token_auth_redirection', private: 'shared_folder_auth_link'}.freeze
        # Query parameters of short link list
        SHORT_LINK_QUERY_SCHEMA = Schema::Registry.query_params(AOC_SCHEMA, 'short_links')

        # Build the list_params hash used by delete/list/show/modify short link operations.
        # @return [Hash]
        def short_link_list_params(shared_data:, link_type:, token_purpose:, short_link_purpose:, **ctx)
          query = if link_type.eql?(:private)
            shared_data
          else
            {url_token_data: {data: shared_data, purpose: token_purpose}}
          end
          # String keys: the user's `--query` overrides them
          list_params = {'json_query' => query.to_json, 'purpose' => short_link_purpose, 'sort' => '-created_at'}
          # `edit_access` requires `file_id` and `node_id`: shared folder links only
          list_params['edit_access'] = true if ctx.key?(:shared_apifid)
          list_params
        end

        # @return [PersistencyActionOnce, nil] persistency object if option `once_only` is used.
        def package_persistency
          return unless options.get_option(:once_only, mandatory: true)
          # TODO: add query info to id
          PersistencyActionOnce.new(
            manager: persistency,
            data: [],
            id: IdGenerator.from_list(
              'aoc_recv',
              options.get_option(:url, mandatory: true),
              aoc_api.workspace_info[:id],
              aoc_api.additional_persistence_ids
            )
          )
        end

        def reject_packages_from_persistency(all_packages, skip_ids_persistency)
          return if skip_ids_persistency.nil?
          skip_package = skip_ids_persistency.data.to_h { |i| [i, true] }
          all_packages.reject! { |pkg| skip_package[pkg['id']] }
        end

        # --- DSL command declarations ---

        # Root-level commands
        command :reminder, description: 'Send reminder email with list of orgs'
        command(
          :servers, description: 'List AoC servers (no auth)',
          action: lambda do |**|
            no_auth_api = Api.new(url: options.get_option(:url), auth: :none)
            Cli::Result::ObjectList.new(no_auth_api.read('servers'))
          end
        )
        command :bearer_token,      description: 'Show bearer token',
          action: ->(**) { Cli::Result::Text.new(aoc_api.oauth.authorization) }
        command :organization,      description: 'Show organization info',
          action: ->(**) { Cli::Result::SingleObject.new(aoc_api.read('organization')) }
        command :tier_restrictions, description: 'Show tier restrictions',
          action: ->(**) { Cli::Result::SingleObject.new(aoc_api.read('tier_restrictions')) }
        command :user,              description: 'Manage current user'
        # Node Gen4 read-only commands on packages: `packages <command> <package_id> ...`
        command :packages,          description: 'Manage packages', setup: :setup_workspace_display,
          mount: NODE_GEN4_MOUNT.merge(instance: :package_node_plugin, only: Node::Commands::NODE4_READ_ACTIONS, arguments: [PACKAGE_ID_ARG])
        command :files,             description: 'Manage files (workspace-aware)', setup: :setup_workspace_display,
          mount: NODE_GEN4_MOUNT.merge(instance: :files_node_plugin)
        command :admin, description: 'Administer AoC', setup: :setup_admin_scope
        commands_under :admin do
          command :bearer_token,   description: 'Show admin bearer token',
            action: ->(**) { Cli::Result::Text.new(aoc_api.oauth.authorization) }
          command :application,    description: 'Manage applications'
          command :ats, description: 'Manage ATS (Aspera Transfer Service)',
            mount: {plugin: Ats::Commands, instance: :build_ats_plugin}
          command :usage_reports,  description: 'List usage reports',
            action: ->(**) { result_list('usage_reports', base_query: workspace_id_hash) }
          command :auth_providers, description: 'Manage auth providers'
          command :integrations,   description: 'List integrations, find the user of a watermark'
          command :subscription,   description: 'Show subscription info'
          command :analytics,      description: 'Query analytics'
          ADMIN_OBJECTS.each do |res|
            cfg            = ADMIN_OBJECT_CONFIG.fetch(res, {})
            op_setup       = cfg[:op_setup] || {}
            op_mount       = cfg[:op_mount] || {}
            extra_op_args  = cfg[:extra_op_args] || {}
            is_singleton   = cfg[:singleton]
            id_arg_spec    = is_singleton ? [] : [{name: :"#{res}_id", type: :identifier, lookup: :"lookup_aoc_#{res}_id"}]
            ops            = aoc_res_cfg(res)[:ops]
            command res, description: "Manage #{entity_noun(res, singular: false)}"
            commands_under res do
              ops.each do |op|
                extra_setup = op_setup[op]
                base_attrs = extra_setup ? {setup: extra_setup} : {}
                base_attrs[:mount] = op_mount[op] if op_mount.key?(op)
                extra_arg_list =
                  if !is_singleton && op.eql?(:create)
                    c = aoc_res_cfg(res)
                    [{name: res, type: Hash, bulk: true, schema: c[:schema]}]
                  elsif op.eql?(:modify)
                    c = aoc_res_cfg(res)
                    [{name: res, type: Hash, schema: c[:modify_schema]}]
                  elsif extra_op_args.key?(op)
                    extra_op_args[op]
                  else
                    []
                  end
                # For non-global ops, prepend the identifier spec
                arg_list = (Operations::GLOBAL.include?(op) ? [] : id_arg_spec) + extra_arg_list
                merged = arg_list.empty? ? base_attrs : base_attrs.merge(arguments: arg_list)
                # Attach query_schema (full path) to :list Command so --help shows the tip
                if op.eql?(:list)
                  c = aoc_res_cfg(res)
                  merged = merged.merge(query_schema: Schema::Registry.query_params(c[:query_component], c[:schema_path]))
                end
                description = cfg.dig(:op_descriptions, op) ||
                  (Operations::ALL.include?(op) ? operation_description(op, entity_noun(res, singular: false)) : op.to_s.tr('_', ' ').capitalize)
                command op, description: description, **merged
              end
            end
          end
        end
        # admin > workspace > shared_folder sub-tree
        commands_under %i[admin workspace shared_folder] do
          command :list,   description: 'List shared folders',
            action: ->(shared_folders:, **) { Cli::Result::ObjectList.new(shared_folders, fields: %w[id node_name node_id file_id file.path tags.aspera.files.workspace.share_as]) }
          command :node,   description: 'Execute node command on shared folder',
            arguments: [{name: :shared_folder_id, type: :identifier}],
            setup: :setup_admin_workspace_shared_folder_node,
            mount: NODE_GEN4_MOUNT.merge(instance: :admin_workspace_shared_folder_node_plugin)
          command :member, description: 'Show folder members',
            arguments: [{name: :shared_folder_id, type: :identifier}],
            setup: :setup_admin_workspace_shared_folder_member
        end
        # admin > workspace > shared_folder > node: Gen4 commands are mounted, plus node-to-node transfer
        commands_under %i[admin workspace shared_folder node] do
          command :transfer, description: 'Transfer files (node-to-node)', arguments: TRANSFER_ARGS,
            action: ->(sf_item:, direction:, source_folder:, **) { nodegen4_transfer(sf_item['node_id'], file_id: sf_item['file_id'], scope: Node::Api::Scope::ADMIN, direction: direction, source_folder: source_folder) }
        end
        commands_under %i[admin workspace shared_folder member] do
          command :list, description: 'List members of a shared folder'
        end
        # admin > workspace > dropbox sub-tree
        commands_under %i[admin workspace dropbox] do
          command(
            :list, description: 'List dropboxes in workspace',
            action: lambda do |ws_res_id:, **|
              query = query_read_delete(default: {}, schema: Schema::Registry.query_params(AOC_SCHEMA, 'dropboxes'))
              Cli::Result::ObjectList.new(aoc_api.read('dropboxes', query.merge({'workspace_id' => ws_res_id})), fields: %w[id name description])
            end
          )
        end
        # admin > node > do: Gen4 commands are mounted (op_mount), plus node-to-node transfer
        commands_under %i[admin node do] do
          command :transfer, description: 'Transfer files (node-to-node)', arguments: TRANSFER_ARGS,
            action: ->(node_id:, direction:, source_folder:, **) { nodegen4_transfer(node_id, scope: Node::Api::Scope::ADMIN, direction: direction, source_folder: source_folder) }
        end
        # API path of the preferences of a user, by command
        USER_PREF_PATHS = {preferences: 'user_interaction_preferences', notifications: 'notification_preferences'}.freeze
        private_constant :USER_PREF_PATHS
        # admin > user > preferences|notifications sub-trees
        USER_PREF_PATHS.each do |pref, pref_path|
          commands_under [:admin, :user, pref] do
            command :show,   description: "Show user #{pref}"
            command :modify, description: "Modify user #{pref}",
              arguments: [{name: pref, type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, "users/{id}/#{pref_path}.put")}]
          end
        end
        # admin > dropbox > join_request (dropbox_id: argument of the join_request node)
        commands_under %i[admin dropbox join_request] do
          join_request_id = {name: :join_request_id, type: :identifier}
          jr_path = ->(dropbox_id) { "admin/dropboxes/#{dropbox_id}/dropbox_join_requests" }
          command :list, description: 'List the join requests', query_schema: Schema::Registry.query_params(AOC_SCHEMA, 'dropboxes/{id}/dropbox_join_requests'),
            action: ->(dropbox_id:, **) { result_list(jr_path.call(dropbox_id), fields: %w[id name email], query_component: AOC_SCHEMA, schema_path: 'dropboxes/{id}/dropbox_join_requests') }
          command :show, description: 'Show a join request', arguments: [join_request_id],
            action: ->(dropbox_id:, join_request_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("#{jr_path.call(dropbox_id)}/#{join_request_id}")) }
          command :approve, description: 'Approve a join request (emails sent)', arguments: [join_request_id],
            action: ->(dropbox_id:, join_request_id:, **) { aoc_api.create("#{jr_path.call(dropbox_id)}/#{join_request_id}/approve", {}).then { Cli::Result::Status.new('approved') } }
          command :delete, description: 'Reject a join request (email sent)', arguments: [join_request_id],
            action: ->(dropbox_id:, join_request_id:, **) { aoc_api.delete("#{jr_path.call(dropbox_id)}/#{join_request_id}").then { Cli::Result::Status.new('deleted') } }
        end
        # admin > network_policy > initiation_rule|access_control_rule (network_policy_id: argument of the rule node)
        target_node_arg = {name: :target_node_id, type: :identifier, lookup: :lookup_aoc_node_id}
        {
          initiation_rule:     ['initiation_policies', [target_node_arg]],
          access_control_rule: ['access_control_policies', [target_node_arg, {name: :policy_setting, allowed: %i[allow disallow], mandatory: false}]]
        }.each do |rule, (rule_path, create_args)|
          commands_under [:admin, :network_policy, rule] do
            command :list, description: 'List the rules of the policy',
              action: ->(network_policy_id:, **) { Cli::Result::ObjectList.new(aoc_api.read("admin/network_policies/#{network_policy_id}").fetch(rule_path)) }
            command :create, description: 'Add a node to the rules of the policy',
              arguments: create_args,
              action: lambda { |network_policy_id:, target_node_id:, policy_setting: nil, **|
                rule_body = {'target_node_id' => target_node_id}
                rule_body['policy_setting'] = (policy_setting || access_control_setting(network_policy_id)).to_s if rule.eql?(:access_control_rule)
                Cli::Result::SingleObject.new(aoc_api.create("admin/network_policies/#{network_policy_id}/#{rule_path}", rule_body))
              }
            command :delete, description: 'Delete a rule of the policy', arguments: [{name: :rule_id}],
              action: ->(network_policy_id:, rule_id:, **) { aoc_api.delete("admin/network_policies/#{network_policy_id}/#{rule_path}/#{rule_id}").then { Cli::Result::Status.new('deleted') } }
          end
        end
        commands_under %i[admin integrations] do
          command :list, description: 'List the integrations available, with their options',
            action: ->(**) { Cli::Result::ObjectList.new(aoc_api.read('admin/integrations')) }
          command :watermark_identity, description: 'Find the user of a watermark identity', arguments: [{name: :identity_id}],
            action: ->(identity_id:, **) { Cli::Result::ObjectList.new(aoc_api.read('admin/integrations/watermark/identities', {'identity_id' => identity_id}).fetch('identities')) }
        end
        # Without `source_type`, the global templates (one page)
        commands_under %i[admin email_template] do
          command :effective, description: 'List the email templates used for a source', query_schema: Schema::Registry.query_params(AOC_SCHEMA, 'effective_templates'),
            action: lambda { |**|
              query = query_read_delete(default: {}, schema: Schema::Registry.query_params(AOC_SCHEMA, 'effective_templates'))
              Cli::Result::ObjectList.new(aoc_api.read('admin/effective_templates', query), fields: %w[id email_type source_type source_id subject])
            }
        end
        commands_under %i[admin auth_providers] do
          auth_provider_id = {name: :auth_provider_id, type: :identifier}
          command :list, description: operation_description(:list, 'auth provider'), query_schema: Schema::Registry.query_params(AOC_SCHEMA, 'auth_providers'),
            action: ->(**) { result_list('admin/auth_providers', query_component: AOC_SCHEMA) }
          command :show, description: operation_description(:show, 'auth provider'), arguments: [auth_provider_id],
            action: ->(auth_provider_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("admin/auth_providers/#{auth_provider_id}")) }
          command :modify, description: operation_description(:modify, 'auth provider'),
            arguments: [auth_provider_id, {name: :auth_provider, type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, 'auth_providers/{id}.put')}],
            action: ->(auth_provider_id:, auth_provider:, **) { aoc_api.update("admin/auth_providers/#{auth_provider_id}", auth_provider).then { Cli::Result::Status.new('modified') } }
        end
        commands_under %i[admin subscription] do
          command(
            :account, description: 'Show subscription account',
            action: lambda do |**|
              org = aoc_api.read('organization')
              result = GraphQL.execute(api_from_options('bss/platform/graphql'), 'bss_subscription_account', {organization_id: org['id']})
              Cli::Result::SingleObject.new(result['aoc']['bssSubscription'])
            end
          )
          command :usage, description: 'Show subscription usage',
            arguments: [
              {name: :aggregate,   mandatory: false, default: :ALL, allowed: %i[ALL MONTHLY]},
              {name: :start_date,  mandatory: false, default: nil},
              {name: :end_date,    mandatory: false, default: nil}
            ]
        end
        commands_under %i[admin analytics] do
          command(
            :application_events, description: 'List application events',
            action: lambda do |**|
              events = build_analytics_api.read("organizations/#{aoc_api.current_user_info['organization_id']}/application_events")['application_events']
              Cli::Result::ObjectList.new(events)
            end
          )
          command :transfers,          read_only: true, description: 'List transfer events',
            arguments: [
              EVENT_RESOURCE_TYPE_ARG,
              EVENT_RESOURCE_ID_ARG.merge(mandatory: false, default: nil)
            ]
          command :files,              description: 'List file events',
            arguments: [
              EVENT_RESOURCE_TYPE_ARG,
              EVENT_RESOURCE_ID_ARG,
              {name: :event_uuid, type: :identifier}
            ]
        end
        # application sub-commands
        commands_under %i[admin application] do
          command :types,      description: 'List application types',
            action: ->(**) { Cli::Result::ObjectList.new(aoc_api.read('admin/apps')) }
          command :settings,   description: 'Manage per-app-type settings'
          command :instance,   description: 'Manage app instances'
          command :membership, description: 'Manage app memberships'
        end
        APP_SETTINGS_PATH = %i[admin application settings].freeze
        APP_INSTANCE_PATH = %i[admin application instance].freeze
        private_constant :APP_SETTINGS_PATH, :APP_INSTANCE_PATH
        commands_under APP_SETTINGS_PATH do
          APP_TYPES.each do |app_type|
            command app_type, description: "Manage settings of #{app_type} app"
            commands_under app_type do
              command :show, description: "Show #{app_type} settings",
                action: ->(**) { Cli::Result::SingleObject.new(aoc_api.read("/apps/#{app_type}/settings")) }
              command(
                :modify, description: "Modify #{app_type} settings",
                arguments: [{name: :settings, type: Hash}],
                action: lambda do |settings:, **|
                  aoc_api.update("/apps/#{app_type}/settings", settings)
                  Cli::Result::Status.new('modified')
                end
              )
            end
          end
        end
        commands_under APP_INSTANCE_PATH do
          command :list, description: 'List app instances'
          APP_TYPES.each do |app_type|
            command app_type, description: "Manage #{app_type} app instance"
            commands_under app_type do
              command :show,   description: "Show #{app_type} instance",
                arguments: [{name: :instance_id, type: :identifier}]
              command :modify, description: "Modify #{app_type} instance",
                arguments: [{name: :instance_id, type: :identifier}, {name: :instance, type: Hash}]
            end
          end
        end
        commands_under %i[admin application membership] do
          command :list, description: 'List app memberships', action: ->(**) { result_list('apps/app_memberships') }
          command :show, description: 'Show an app membership', arguments: [{name: :membership_id, type: :identifier}],
            action: ->(membership_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("apps/app_memberships/#{membership_id}", query_read_delete)) }
          command(
            :delete, description: 'Delete an app membership', arguments: [{name: :membership_id, type: :identifier}],
            action: lambda do |membership_id:, **|
              aoc_api.delete("apps/app_memberships/#{membership_id}")
              Cli::Result::Status.new('deleted')
            end
          )
          command :create, description: 'Create an app membership', arguments: [{name: :membership, type: Hash}]
        end
        command :automation,        description: 'Manage automation'
        command :gateway,           description: 'Start AoC Faspex4 gateway', security: :low,
          arguments: [{name: :parameters, type: Hash, mandatory: false, default: {}, schema: Faspex4::GatewayOptions::SCHEMA}]

        # user sub-commands
        commands_under :user do
          commands_under :workspaces, description: "Manage user's workspaces" do
            command :list,    description: 'List workspaces', action: ->(**) { result_list('workspaces', fields: %w[id name]) }
            command :current, description: 'Show current workspace', action: ->(**) { Cli::Result::SingleObject.new(aoc_api.workspace_info) }
          end
          commands_under :profile, description: "Manage user's profile" do
            command :show, description: 'Show user profile', action: ->(**) { Cli::Result::SingleObject.new(aoc_api.current_user_info(exception: true)) }
            command(
              :modify, description: 'Modify user profile',
              arguments: [{name: :profile, type: Hash}],
              action: lambda do |profile:, **|
                aoc_api.update("users/#{aoc_api.current_user_info(exception: true)['id']}", profile)
                Cli::Result::Status.new('modified')
              end
            )
          end
          command :preferences,   description: 'Manage interaction preferences'
          command :notifications, description: 'Manage notification preferences'
          command :contacts,      description: 'Manage contacts'
          command :file_upload_notifications, description: 'Manage file upload notifications'
          commands_under %i[file_upload_notifications] do
            crud_commands api: :aoc_api, entity: 'file_upload_notifications', name: 'file upload notification', operations: %i[create list modify delete],
              body_component: AOC_SCHEMA, query_component: AOC_SCHEMA
          end
          # user > contacts sub-commands (same as admin > contact)
          commands_under %i[contacts] do
            command :list,   description: operation_description(:list, 'contact')
            command :create, description: operation_description(:create, 'contact'), arguments: [{name: :contact, type: Hash, bulk: true, schema: aoc_res_cfg(:contact)[:schema]}]
          end
          command :settings, description: 'Manage client settings'
          commands_under %i[settings] do
            crud_commands api: :aoc_api, entity: 'client_settings', name: 'client setting'
          end
        end

        # user > preferences|notifications > show|modify (preferences of the current user)
        {preferences: 'user preferences', notifications: 'notification preferences'}.each do |pref, label|
          pref_path = USER_PREF_PATHS[pref]
          commands_under [:user, pref] do
            command :show, description: "Show #{label}",
              action: ->(**) { Cli::Result::SingleObject.new(aoc_api.read("users/#{aoc_api.current_user_info(exception: true)['id']}/#{pref_path}")) }
            command :modify, description: "Modify #{label}",
              arguments: [{name: pref, type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, "users/{id}/#{pref_path}.put")}],
              action: lambda { |**kwargs|
                aoc_api.update("users/#{aoc_api.current_user_info(exception: true)['id']}/#{pref_path}", kwargs.fetch(pref))
                Cli::Result::Status.new('modified')
              }
          end
        end

        # packages sub-commands — instance commands consume package_id
        # Not `crud_commands`: `list` has its own query and `once_only` persistency.
        commands_under :packages do
          command :shared_inboxes, description: 'Manage shared inboxes'
          command :send, description: 'Send a package', transfer_paths: :send,
            arguments: [{name: :package, type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, 'packages.post')}]
          command :receive, description: 'Receive packages', aliases: [:recv], transfer_paths: :receive,
            arguments: [PACKAGE_ID_ARG]
          command :list, description: 'List packages'
          command :show, description: 'Show a package',
            arguments: [PACKAGE_ID_ARG],
            action: ->(package_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("packages/#{package_id}")) }
          command :download_counts, description: 'List the downloads of a package by user', arguments: [PACKAGE_ID_ARG],
            action: ->(**ctx) { action_admin_package_download_counts(**ctx) }
          command :delete, description: 'Delete packages',
            arguments: [PACKAGE_ID_ARG.merge(bulk: true)]
          command(
            :modify, description: 'Modify a package',
            arguments: [PACKAGE_ID_ARG, {name: :package, type: Hash}],
            action: lambda do |package:, package_id:, **|
              aoc_api.update("packages/#{package_id}", package)
              Cli::Result::Status.new('modified')
            end
          )
        end

        commands_under %i[packages shared_inboxes] do
          command :list,       description: 'List shared inboxes'
          command :show,       description: 'Show a shared inbox',
            arguments: [{name: :dropbox_id, type: :identifier, lookup: :lookup_aoc_dropbox_id}],
            action: ->(dropbox_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("dropboxes/#{dropbox_id}")) }
          command :short_link, description: 'Manage shared inbox short links',
            arguments: [{name: :link_type, allowed: %i[public]}, {name: :dropbox_id, type: :identifier, lookup: :lookup_aoc_dropbox_id}],
            setup: :setup_packages_short_link
          short_link_commands :short_link
        end

        # files sub-commands: Gen4 commands are mounted, plus AoC-specific commands
        commands_under :files do
          command :short_link, description: 'Manage file short link',
            arguments: [{name: :folder}, {name: :link_type, allowed: %i[public private]}],
            setup: :setup_files_short_link
          short_link_commands :short_link
          command :transfer, description: 'Transfer files (node-to-node)', arguments: TRANSFER_ARGS,
            action: ->(direction:, source_folder:, **) { nodegen4_transfer(aoc_api.home[:node_id], file_id: aoc_api.home[:file_id], scope: Node::Api::Scope::USER, direction: direction, source_folder: source_folder) }
        end

        # automation sub-commands
        # Automation API: a workflow has ordered steps (step_order), a step has ordered actions (action_order)
        AUTOMATION_CRUD = {api: :@automation_api, body_component: AUTOMATION_SCHEMA}.freeze
        private_constant :AUTOMATION_CRUD
        AOC_AUTOMATION_GUIDE_URLS = [
          'https://raw.githubusercontent.com/laurent-martin/aspera-orchestrator-plugins-doc/main/docs/aoc/aoc-automation-development-guide.md'
        ].freeze
        commands_under :automation do
          command :guide, description: 'AoC Automation Development Guide (from GitHub, no AoC connection needed)'
          command :workflows, description: 'Manage workflows', setup: :setup_automation_api
          command :instances, description: 'Manage workflow instances (jobs)', setup: :setup_automation_api
          command :steps, description: 'Manage workflow steps', setup: :setup_automation_api
          command :actions, description: 'Manage workflow actions', setup: :setup_automation_api

          commands_under :guide do
            command :toc, description: 'List sections of the AoC Automation Development Guide: level, title, anchor',
              arguments: [{name: :level, type: Integer, mandatory: false, default: 3}],
              action: ->(level: 3, **) { automation_guide_toc(level) }
            command :full, description: 'Display the whole AoC Automation Development Guide',
              action: ->(**) { Cli::Result::Text.new(automation_guide_document) }
            command :section, description: 'Display one section of the guide (anchor given by `toc`)',
              arguments: [{name: :anchor, type: String}],
              action: ->(anchor:, **) { automation_guide_section(anchor) }
          end
          commands_under :workflows do
            crud_commands(**AUTOMATION_CRUD, entity: 'workflows', items_key: 'workflows', query_component: AUTOMATION_SCHEMA)
            command :details, description: 'Get full workflow structure with all steps and actions',
              arguments: [{name: :workflow_id, type: :identifier}],
              action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(workflow_details(workflow_id)) }
            command :export, description: 'Export workflow definition to a portable structure',
              arguments: [{name: :workflow_id, type: :identifier}],
              action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(workflow_export_data(workflow_id)) }
            command :import, description: 'Import workflow definition and create steps and actions',
              arguments: [{name: :workflow, type: Hash, description: 'Workflow structure with steps and actions'}],
              action: ->(workflow:, **) { Cli::Result::SingleObject.new(workflow_import_data(workflow)) }
            command :duplicate, description: 'Duplicate workflow and all its steps and actions',
              arguments: [{name: :workflow_id, type: :identifier},
                          {name: :name, type: String, mandatory: false, default: nil, description: 'New workflow name'}],
              action: ->(workflow_id:, name:, **) { Cli::Result::SingleObject.new(workflow_duplicate(workflow_id, new_name: name)) }
            command :launch, description: 'Launch a workflow',
              arguments: [{name: :workflow_id, type: :identifier}],
              action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(@automation_api.create("workflows/#{workflow_id}/launch", {})) }
            command :update_state, description: 'Update state of workflow',
              arguments: [{name: :workflow_id, type: :identifier},
                          {name: :state, type: Hash, schema: Schema::Registry.req_body(AUTOMATION_SCHEMA, 'workflows/{id}/update_state.put')}],
              action: ->(workflow_id:, state:, **) { Cli::Result::SingleObject.new(@automation_api.update("workflows/#{workflow_id}/update_state", state)) }
            command(
              :cancel_instances, description: 'Cancel all jobs of workflow',
              arguments: [{name: :workflow_id, type: :identifier}],
              action: lambda do |workflow_id:, **|
                @automation_api.update("workflows/#{workflow_id}/cancel_instances", {})
                Cli::Result::Status.new('canceled')
              end
            )
            command(
              :delete_instances, description: 'Delete all jobs of workflow',
              arguments: [{name: :workflow_id, type: :identifier}],
              action: lambda do |workflow_id:, **|
                @automation_api.delete("workflows/#{workflow_id}/delete_instances")
                Cli::Result::Status.new('deleted')
              end
            )
            command :action, description: 'Manage actions of workflow',
              arguments: [{name: :workflow_id, type: :identifier}]
            command :permissions, description: 'Manage permissions of workflow',
              arguments: [{name: :workflow_id, type: :identifier}]
          end
          # workflow_id is resolved by the parent command
          commands_under %i[workflows action] do
            command :list,   description: 'List actions of all steps of workflow'
            command :create, description: 'Add a step with one action at the end of workflow',
              arguments: [{name: :action, type: Hash, mandatory: false, default: {}, schema: Schema::Registry.req_body(AUTOMATION_SCHEMA, 'actions.post')}]
          end
          commands_under %i[workflows permissions] do
            # API requires query parameter workflow_id
            command(
              :list, description: 'List permissions of workflow',
              query_schema: Schema::Registry.query_params(AUTOMATION_SCHEMA, 'workflow_permissions'),
              action: lambda do |workflow_id:, **|
                schema = Schema::Registry.query_params(AUTOMATION_SCHEMA, 'workflow_permissions')
                query = (query_read_delete(schema: schema) || {}).merge('workflow_id' => workflow_id)
                Cli::Result::ObjectList.new(@automation_api.read('workflow_permissions', query))
              end
            )
            command(
              :create, description: 'Create a permission on workflow',
              arguments: [{name: :workflow_permission, type: Hash, bulk: true, schema: Schema::Registry.req_body(AUTOMATION_SCHEMA, 'workflow_permissions.post')}],
              action: lambda do |workflow_id:, workflow_permission:, **|
                bulk_result(workflow_permission, command: :create) do |params|
                  @automation_api.create('workflow_permissions', params.merge('workflow_id' => workflow_id))
                end
              end
            )
            crud_commands(**AUTOMATION_CRUD, entity: 'workflow_permissions', name: 'workflow permission', operations: %i[modify delete])
          end
          commands_under :instances do
            crud_commands(
              **AUTOMATION_CRUD, entity: 'workflow_instances', name: 'workflow instance', operations: %i[list delete],
              items_key: 'workflow_instances', query_component: AUTOMATION_SCHEMA
            )
            command :show, description: 'Show a workflow instance (job), by identifier or by UUID',
              arguments: [{name: :workflow_instance_id, type: :identifier}],
              action: ->(workflow_instance_id:, **) { Cli::Result::SingleObject.new(workflow_instance_find(workflow_instance_id)) }
            command :cancel, description: 'Cancel workflow instance',
              arguments: [{name: :workflow_instance_id, type: :identifier}],
              action: ->(workflow_instance_id:, **) { Cli::Result::SingleObject.new(@automation_api.update("workflow_instances/#{workflow_instance_id}", {'status' => 'canceled'})) }
          end
          commands_under :steps do
            crud_commands(**AUTOMATION_CRUD, entity: 'steps', operations: %i[create show modify delete])
          end
          commands_under :actions do
            crud_commands(**AUTOMATION_CRUD, entity: 'actions', operations: %i[create show modify delete])
          end
        end

        # --- setup methods ---

        # Display workspace info before dispatching files/packages sub-commands.
        # Returns {} so it does not inject anything into ctx.
        def setup_workspace_display(**)
          formatter.display_status("Workspace: #{aoc_api.workspace_info[:name].to_s.red}#{' (default)' if aoc_api.default_workspace?}")
          if !aoc_api.private_link.nil?
            folder_name = aoc_api.node_api_from(node_id: aoc_api.home[:node_id]).read("files/#{aoc_api.home[:file_id]}")['name']
            formatter.display_status("Private Folder: #{folder_name}")
          end
          {}
        end

        # Build automation API and store in @automation_api ivar.
        def setup_automation_api(**)
          change_api_scope(Api::Scope::ADMIN_USER)
          @automation_api = Rest::Client.new(**aoc_api.params, base_url: aoc_api.base_url.gsub('/api/', '/automation/'))
          {}
        end

        # --- handler methods ---

        def action_reminder(**)
          user_email = options.get_option(:username, mandatory: true)
          no_auth_api = Api.new(url: options.get_option(:url), auth: :none)
          no_auth_api.create('organization_reminders', {email: user_email})
          return Cli::Result::Status.new("List of organizations user is member of, has been sent by e-mail to #{user_email}")
        end

        # packages > send
        def action_packages_send(package:, **)
          # The package is created before the transfer
          transfer.assert_no_dry_run
          package_data = package
          new_user_option = options.get_option(:new_user_option)
          option_validate = options.get_option(:validate_metadata)
          workspace_id_hash(package_data, string: true) unless package_data.key?('workspace_id')
          if !aoc_api.public_link.nil?
            aoc_api.assert_public_link_types(%w[send_package_to_user send_package_to_dropbox])
            box_type = aoc_api.public_link['purpose'].split('_').last
            package_data['recipients'] = [{'id' => aoc_api.public_link['data']["#{box_type}_id"], 'type' => box_type}]
            package_data['workspace_id'] = aoc_api.public_link['data']['workspace_id']
          end
          package_data['encryption_at_rest'] = true if transfer.user_transfer_spec['content_protection'].eql?('encrypt')
          created_package = aoc_api.create_package_simple(package_data, option_validate, new_user_option)
          return Xfer::TransferAgent.result_object_transfer(created_package[:info], transfer.start(created_package[:spec], direction: Aspera::Transfer::Spec::DIRECTION_SEND, oauth_api: created_package[:node]))
        end

        # packages > receive — package_id: from arguments:(:identifier) (or overridden by public_link)
        def action_packages_receive(package_id:, **)
          ids_to_download = if aoc_api.public_link.nil?
            package_id
          else
            aoc_api.assert_public_link_types(['view_received_package'])
            aoc_api.public_link['data']['package_id']
          end
          skip_ids_persistency = package_persistency
          case ids_to_download
          when Cli::SpecialValues::INIT
            all_packages, = list_all_packages_with_query
            Aspera.assert(skip_ids_persistency, 'INIT requires option once_only', type: Cli::BadArgument)
            skip_ids_persistency.data.clear.concat(all_packages[:items].map { |e| e['id'] })
            skip_ids_persistency.save
            return Cli::Result::Status.new("Initialized skip for #{skip_ids_persistency.data.count} package(s)")
          when Cli::SpecialValues::ALL
            all_packages, max_items = list_all_packages_with_query
            reject_packages_from_persistency(all_packages[:items], skip_ids_persistency)
            all_packages[:items] = all_packages[:items][0, max_items] if max_items
            ids_to_download = all_packages[:items].map { |e| e['id'] }
            formatter.display_status("Found #{ids_to_download.length} package(s).")
          else
            ids_to_download = Array(ids_to_download)
            Aspera.assert_array_all(ids_to_download, String, type: Cli::BadArgument) { 'Package id(s)' }
          end
          ts_paths = transfer.ts_source_paths(default: ['.'])
          per_package_def = options.get_option(:package_folder).symbolize_keys
          save_metadata = per_package_def.delete(:inf)
          destination_folder = transfer.destination_folder(Aspera::Transfer::Spec::DIRECTION_RECEIVE)
          result_transfer = []
          ids_to_download.each do |package_id|
            package_info = aoc_api.read("packages/#{package_id}")
            package_node_api = aoc_api.node_api_from(
              node_id: package_info['node_id'],
              package_info: package_info,
              **workspace_id_hash(name: true)
            )
            transfer_spec = package_node_api.transfer_spec_gen4(
              package_info['contents_file_id'],
              Aspera::Transfer::Spec::DIRECTION_RECEIVE,
              {'paths'=> ts_paths}
            )
            transfer.user_transfer_spec['destination_root'] = self.class.unique_folder(package_info, destination_folder, **per_package_def) unless per_package_def.empty?
            dest_folder = transfer.user_transfer_spec['destination_root'] || destination_folder
            formatter.display_status(%Q{Downloading package: [#{package_info['id']}] "#{package_info['name']}" to [#{dest_folder}]})
            statuses = transfer.start(transfer_spec, direction: Aspera::Transfer::Spec::DIRECTION_RECEIVE, oauth_api: package_node_api)
            # Not after a failure: the folder may not exist, and that error would hide the one of the transfer.
            # Written on the local host, also when the agent writes the files on another host (e.g. `node`)
            File.write(Cli::Security.instance.writable_path(File.join(dest_folder, "#{Environment.plain_filename(package_id)}.info.json")), package_info.to_json) if save_metadata && !statuses.is_a?(Aspera::Transfer::Result::DryRun) && !statuses.is_a?(Aspera::Transfer::Result::Error)
            result_transfer.push({'package' => package_id, Xfer::TransferAgent::STATUS_FIELD => statuses})
            if skip_ids_persistency && statuses.is_a?(Aspera::Transfer::Result::Success)
              skip_ids_persistency.data.push(package_id)
              skip_ids_persistency.save
            end
          end
          return Xfer::TransferAgent.result_transfer_multiple(result_transfer)
        end

        # packages > list
        def action_packages_list(**)
          result, max_items = list_all_packages_with_query
          skip_ids_persistency = package_persistency
          reject_packages_from_persistency(result[:items], skip_ids_persistency)
          result[:items] = result[:items][0, max_items] if max_items
          display_fields = PACKAGE_LIST_DEFAULT_FIELDS
          display_fields += ['workspace_id'] if aoc_api.workspace_info[:id].nil?
          Cli::Result::ObjectList.new(result[:items], fields: display_fields, total: result[:total])
        end

        # packages > delete
        def action_packages_delete(package_id:, **)
          bulk_result(package_id, command: :delete) do |one_id|
            Aspera.assert_type(one_id, String, Integer, type: Cli::BadArgument) { 'identifier' }
            aoc_api.delete("packages/#{one_id}")
          end
        end

        # Used as `instance:` of the mount on packages: node of the package contents
        # @return [Array(Node, Hash)]
        def package_node_plugin(package_id:, **)
          package_info = aoc_api.read("packages/#{package_id}")
          # An id that is not a single path segment (e.g. `/`) reads the list of packages
          Aspera.assert(package_info.is_a?(Hash), type: Cli::BadArgument) { "invalid package id: #{package_id}" }
          nodegen4_plugin(package_info['node_id'], file_id: package_info['contents_file_id'], scope: Node::Api::Scope::USER)
        end

        # setup: files > short_link
        # Resolves the target folder, sets purposes.
        # @return [Hash] ctx keys: shared_data, token_purpose, short_link_purpose, shared_apifid
        def setup_files_short_link(folder:, link_type:, **)
          home_node_api = aoc_api.node_api_from(
            node_id: aoc_api.home[:node_id],
            **workspace_id_hash(name: true)
          )
          shared_apifid = home_node_api.resolve_api_fid(aoc_api.home[:file_id], folder)
          shared_data = {
            node_id: shared_apifid.node_api.app_info.node_info['id'],
            file_id: shared_apifid.file_id
          }
          {
            shared_data:        shared_data,
            token_purpose:      'view_shared_file',
            short_link_purpose: SHORT_LINK_PURPOSES[link_type],
            shared_apifid:      shared_apifid
          }
        end

        # Node permission of a public short link on the shared folder (files > short_link only)
        # @param op            [Symbol]             :create, :update or :delete
        # @param id            [String]             Short link resource id: access_id of the permission
        # @param access_levels [String, Array, nil] Access levels for :create and :update
        def short_link_permission(op, id, access_levels, shared_apifid:, folder:, **)
          case op
          when :create
            perm_data = {
              'file_id'       => shared_apifid.file_id,
              'access_id'     => id,
              'access_type'   => 'user',
              'access_levels' => Api.expand_access_levels(access_levels),
              'tags'          => {
                'url_token'        => true,
                'folder_name'      => File.basename(folder),
                'created_by_name'  => aoc_api.current_user_info['name'],
                'created_by_email' => aoc_api.current_user_info['email'],
                'access_key'       => shared_apifid.node_api.app_info.node_info['access_key'],
                'node'             => shared_apifid.node_api.app_info.node_info['name'],
                **workspace_id_hash(string: true, name: true)
              }
            }
            created_data = shared_apifid.node_api.create('permissions', perm_data)
            aoc_api.permissions_send_event(event_data: created_data, app_info: shared_apifid.node_api.app_info)
          when :update
            found = shared_apifid.node_api.read('permissions', {file_id: shared_apifid.file_id, inherited: false, access_type: 'user', access_id: id}).find { |i| i['access_id'].eql?(id) }
            Aspera.assert(!found.nil?, type: Cli::Error) { "Short link not found: #{id}" }
            shared_apifid.node_api.update("permissions/#{found['id']}", {access_levels: Api.expand_access_levels(access_levels)})
          when :delete
            found = shared_apifid.node_api.read('permissions', {file_id: shared_apifid.file_id, inherited: false, access_type: 'user', access_id: id}).first
            Aspera.assert(!found.nil?, type: Cli::Error) { "Short link not found: #{id}" }
            shared_apifid.node_api.delete("permissions/#{found['id']}")
          else Aspera.error_unexpected_value(op)
          end
        end

        # setup: packages > shared_inboxes > short_link
        # link_type: and dropbox_id: resolved via arguments: on the node, sets purposes.
        # @return [Hash] ctx keys: shared_data, token_purpose, short_link_purpose
        def setup_packages_short_link(link_type:, dropbox_id:, **)
          {
            shared_data:        {dropbox_id: dropbox_id, name: ''},
            token_purpose:      'send_package_to_dropbox',
            short_link_purpose: SHORT_LINK_PURPOSES[link_type]
          }
        end

        # Shared implementation for short_link > create
        def short_link_create(custom_data = {}, shared_data:, link_type:, token_purpose:, short_link_purpose:, **ctx)
          ws_shared_data = workspace_id_hash(shared_data.dup)
          create_payload = {purpose: short_link_purpose, user_selected_name: nil}
          case link_type
          when :private
            create_payload[:data] = ws_shared_data
          when :public
            create_payload[:expires_at]       = nil
            create_payload[:password_enabled] = false
            ws_shared_data[:name] = ''
            create_payload[:data] = {
              aoc:            true,
              url_token_data: {data: ws_shared_data, purpose: token_purpose}
            }
          end
          custom_data = custom_data.dup
          access_levels = custom_data.delete('access_levels')
          if (pass = custom_data.delete('password'))
            create_payload[:data][:url_token_data][:password] = pass
            create_payload[:password_enabled] = true
          end
          create_payload.deep_merge!(custom_data)
          result_create_short_link = aoc_api.create('short_links', create_payload)
          short_link_permission(:create, result_create_short_link['resource_id'], access_levels, **ctx) if link_type.eql?(:public) && ctx.key?(:shared_apifid)
          Cli::Result::SingleObject.new(result_create_short_link)
        end

        # Shared implementation for short_link > delete|list|show|modify: fetch the short_list
        def short_link_fetch_list(shared_data:, **ctx)
          ws_shared_data = workspace_id_hash(shared_data.dup)
          list_params = short_link_list_params(shared_data: ws_shared_data, **ctx)
          {
            short_list:     aoc_api.read_with_paging('short_links', list_params.merge(query_read_delete(default: {}, schema: SHORT_LINK_QUERY_SCHEMA)).compact),
            ws_shared_data: ws_shared_data
          }
        end

        # Shared implementation for short_link > delete
        def short_link_delete(ws_shared_data:, short_list:, link_type:, short_link_id: nil, **ctx)
          one_id = short_link_id
          if link_type.eql?(:public)
            found = short_list[:items].find { |item| item['id'].eql?(one_id) }
            raise Cli::BadIdentifier.new('Short link', one_id) if found.nil?
            short_link_permission(:delete, found['resource_id'], nil, **ctx) if ctx.key?(:shared_apifid)
          end
          # `edit_access` requires `file_id` and `node_id`: shared folder links only
          aoc_api.delete("short_links/#{one_id}", ({edit_access: true, json_query: ws_shared_data.to_json} if ctx.key?(:shared_apifid)))
          Cli::Result::Status.new('deleted')
        end

        # Shared implementation for short_link > list
        def short_link_list(short_list:, **)
          Cli::Result::ObjectList.new(short_list[:items], fields: Cli::Formatter.all_but('data'), total: short_list[:total])
        end

        # Shared implementation for short_link > show
        def short_link_show(short_list:, short_link_id: nil, **)
          one_id = short_link_id
          found = short_list[:items].find { |item| item['id'].eql?(one_id) }
          raise Cli::BadIdentifier.new('Short link', one_id) if found.nil?
          Cli::Result::SingleObject.new(found, fields: Cli::Formatter.all_but('data'))
        end

        # Shared implementation for short_link > modify
        def short_link_modify(custom_data = {}, shared_data:, short_list:, link_type:, short_link_id: nil, **ctx)
          Aspera.assert_values(link_type, [:public], type: Cli::BadArgument) { 'link_type' }
          one_id = short_link_id
          # Identifies the shared resource: `node_id` and `file_id`, or `dropbox_id`
          token_data = shared_data.except(:name)
          # `edit_access` requires `file_id` and `node_id`: shared folder links only
          modify_payload = ctx.key?(:shared_apifid) ? {edit_access: true, json_query: token_data} : {}
          custom_data = custom_data.dup
          if (pass = custom_data.delete('password'))
            modify_payload[:password_enabled] = true
            modify_payload[:data] = {url_token_data: {password: pass, data: token_data}}
          else
            modify_payload[:password_enabled] = false
          end
          if (access_levels = custom_data.delete('access_levels'))
            found = short_list[:items].find { |item| item['id'].eql?(one_id) }
            raise Cli::BadIdentifier.new('Short link', one_id) if found.nil?
            short_link_permission(:update, found['resource_id'], access_levels, **ctx) if ctx.key?(:shared_apifid)
          end
          modify_payload.deep_merge!(custom_data)
          aoc_api.update("short_links/#{one_id}", modify_payload)
          Cli::Result::Status.new('modified')
        end

        # files - mount target: Gen4 commands on the user's home folder
        def files_node_plugin(**)
          nodegen4_plugin(aoc_api.home[:node_id], file_id: aoc_api.home[:file_id], scope: Node::Api::Scope::USER)
        end

        # admin > application > instance > <type> > show|modify
        APP_TYPES.each do |app_type|
          define_action_method([:admin, :application, :instance, app_type, :show]) do |**kwargs|
            app_id = kwargs[:instance_id]
            Cli::Result::SingleObject.new(aoc_api.read("admin/apps_new/#{app_type}/#{app_id}", query_read_delete))
          end

          define_action_method([:admin, :application, :instance, app_type, :modify]) do |instance:, **kwargs|
            app_id = kwargs[:instance_id]
            aoc_api.update("admin/apps_new/#{app_type}/#{app_id}", instance)
            Cli::Result::Status.new('modified')
          end
        end

        def action_admin_application_instance_list(**)
          result_list(
            'admin/apps_new',
            fields:        %w[id app_type available workspace_id],
            default_query: {workspace_id: aoc_api.workspace_info[:id]}
          )
        end

        def action_packages_shared_inboxes_list(**)
          result_list(
            'dropbox_memberships',
            fields: %w[dropbox_id dropbox.name],
            default_query: workspace_id_hash({'embed[]' => 'dropbox', 'aggregate_permissions_by_dropbox' => true, 'sort' => 'dropbox_name'}, string: true)
          )
        end

        def action_admin_application_membership_create(membership:, **)
          data = membership.dup
          app_type = data.delete('app_type')
          Aspera.assert_type(app_type, String, type: Cli::BadArgument) { 'app_type' }
          Aspera.assert_values(app_type.to_sym, APP_TYPES, type: Cli::BadArgument) { 'app_type' }
          Cli::Result::SingleObject.new(aoc_api.create("apps/#{app_type}/app_memberships", data))
        end

        # admin - setup: change API scope to admin once
        def setup_admin_scope(**)
          change_api_scope(Api::Scope::ADMIN)
          {}
        end

        # admin > subscription > usage
        def action_admin_subscription_usage(aggregate:, start_date:, end_date:, **)
          today      = Date.today
          aggregate  = :ALL if aggregate.nil?
          start_date = today.prev_year.strftime('%Y-%m-%d') if start_date.nil?
          end_date   = today.strftime('%Y-%m-%d') if end_date.nil?
          org    = aoc_api.read('organization')
          result = GraphQL.execute(
            api_from_options('bss/platform/graphql'), 'bss_subscription_usage',
            {organization_id: org['id'], aggregate: aggregate, startDate: start_date, endDate: end_date}
          )
          Cli::Result::SingleObject.new(result['aoc'])
        end

        # @return [String] the given resource id, or the one of the current user if empty
        def analytics_resource_id(event_resource_type, event_resource_id)
          return event_resource_id unless event_resource_id.to_s.empty?
          case event_resource_type
          when :organizations then aoc_api.current_user_info['organization_id']
          when :users         then aoc_api.current_user_info['id']
          when :nodes         then aoc_api.current_user_info['read_only_home_node_id']
          else Aspera.error_unreachable_line
          end
        end

        # admin > analytics > transfers
        def action_admin_analytics_transfers(event_resource_type:, event_resource_id:, **)
          event_resource_id = analytics_resource_id(event_resource_type, event_resource_id)
          filter = query_read_delete(default: {})
          filter['limit'] ||= 100
          if options.get_option(:once_only, mandatory: true)
            saved_date = []
            start_date_persistency = PersistencyActionOnce.new(
              manager: persistency,
              data:    saved_date,
              id:      IdGenerator.from_list('aoc_ana_date', options.get_option(:url, mandatory: true), aoc_api.workspace_info[:name], event_resource_type.to_s, event_resource_id)
            )
            start_date_time = saved_date.first
            stop_date_time  = Time.now.utc.strftime('%FT%T.%LZ')
            saved_date[0]   = stop_date_time
            filter['start_time'] = start_date_time unless start_date_time.nil?
            filter['stop_time']  = stop_date_time
          end
          events = build_analytics_api.read("#{event_resource_type}/#{event_resource_id}/transfers", filter)['transfers']
          start_date_persistency&.save
          events.each { |tr_event| context.mailer.send_email_template(values: {ev: tr_event}) } unless Cli::Mailer.notify_to(options).nil?
          Cli::Result::ObjectList.new(events)
        end

        # admin > analytics > files
        def action_admin_analytics_files(event_resource_type:, event_resource_id:, event_uuid:, **)
          event_resource_id = analytics_resource_id(event_resource_type, event_resource_id)
          filter = query_read_delete(default: {})
          filter['limit'] ||= 100
          events = build_analytics_api.read("#{event_resource_type}/#{event_resource_id}/transfers/#{event_uuid}/files", filter)['files']
          Cli::Result::ObjectList.new(events)
        end

        # Lookup methods for arguments:(:identifier) + lookup: on admin resources.
        # One method per non-singleton resource: percent selector searches with `q=<value>`, or in the whole list if `q: false`.
        ADMIN_OBJECTS.reject { |r| ADMIN_OBJECT_CONFIG.dig(r, :singleton) }.each do |res|
          define_method(:"lookup_aoc_#{res}_id") do |field, value, **|
            path = aoc_res_path(res)
            next aoc_api.lookup_with_q(path, value: value)['id'] unless ADMIN_OBJECT_CONFIG.dig(res, :q).eql?(false)
            Rest::List.lookup_entity_generic(field: field, value: value, entity: path) { aoc_api.read_with_paging(path, {})[:items] }['id']
          end
        end

        # admin > <res> > list
        ADMIN_OBJECTS.each do |res|
          define_action_method([:admin, res, :list]) do |**|
            c = aoc_res_cfg(res)
            result_list(c[:path], fields: c[:list_fields], query_component: c[:query_component])
          end
        end

        # admin > <res> > show
        ADMIN_OBJECTS.reject { |r| ADMIN_OBJECT_CONFIG.dig(r, :singleton) }.each do |res|
          define_action_method([:admin, res, :show]) do |**kwargs|
            res_id = kwargs[:"#{res}_id"]
            c = aoc_res_cfg(res)
            Cli::Result::SingleObject.new(aoc_api.read("#{c[:path]}/#{res_id}", query_read_delete), fields: Cli::Formatter.all_but('certificate'))
          end
        end

        # admin > <singleton> > show
        ADMIN_OBJECTS.select { |r| ADMIN_OBJECT_CONFIG.dig(r, :singleton) }.each do |res|
          define_action_method([:admin, res, :show]) do |**|
            Cli::Result::SingleObject.new(aoc_api.read(aoc_res_path(res), query_read_delete), fields: Cli::Formatter.all_but('certificate'))
          end
        end

        # admin > <res> > create
        ADMIN_OBJECTS.reject { |r| ADMIN_OBJECT_CONFIG.dig(r, :singleton) }.each do |res|
          define_action_method([:admin, res, :create]) do |**kwargs|
            data = kwargs.fetch(res)
            c = aoc_res_cfg(res)
            workspace_id = aoc_api.workspace_info[:id] if c[:require_ws_id]
            bulk_result(data, command: :create, id_result: c[:id_result]) do |params|
              params['workspace_id'] = workspace_id if c[:require_ws_id] && workspace_id && !params.key?('workspace_id')
              aoc_api.create(c[:create_path], params)
            end
          end
        end

        # admin > <res> > modify (a singleton has no identifier)
        ADMIN_OBJECTS.select { |r| aoc_res_cfg(r)[:ops].include?(:modify) }.each do |res|
          define_action_method([:admin, res, :modify]) do |**kwargs|
            data = kwargs.fetch(res)
            c = aoc_res_cfg(res)
            aoc_api.update(ADMIN_OBJECT_CONFIG.dig(res, :singleton) ? c[:path] : "#{c[:path]}/#{kwargs[:"#{res}_id"]}", data)
            Cli::Result::Status.new('modified')
          end
        end

        # admin > <res> > delete
        ADMIN_OBJECTS.reject do |r|
          cfg = ADMIN_OBJECT_CONFIG.fetch(r, {})
          cfg[:singleton] || (cfg[:ops] && !cfg[:ops].include?(:delete))
        end.each do |res|
          define_action_method([:admin, res, :delete]) do |**kwargs|
            res_id = kwargs[:"#{res}_id"]
            c = aoc_res_cfg(res)
            bulk_result(res_id, command: :delete) do |one_id|
              aoc_api.delete("#{c[:path]}/#{one_id}")
              {'id' => one_id}
            end
          end
        end

        # user > contacts > list|create (same API path as admin > contact)
        %i[list create].each do |op|
          define_action_method([:user, :contacts, op]) do |**ctx|
            send(Cli::Command.action_method([:admin, :contact, op]), **ctx)
          end
        end

        # automation > workflows > action > list
        # A workflow has ordered steps (step_order), a step has ordered actions (action_order)
        def action_automation_workflows_action_list(workflow_id:, **)
          workflow = @automation_api.read("workflows/#{workflow_id}")
          actions = Array(workflow['step_order']).flat_map do |step_id|
            step = @automation_api.read("steps/#{step_id}")
            Array(step['action_order']).map { |action_id| @automation_api.read("actions/#{action_id}") }
          end
          Cli::Result::ObjectList.new(actions)
        end

        # automation > workflows > action > create
        # Default action type is `manual`
        def action_automation_workflows_action_create(workflow_id:, action:, **)
          workflow = @automation_api.read("workflows/#{workflow_id}")
          step = @automation_api.create('steps', {'workflow_id' => workflow_id})
          @automation_api.update("workflows/#{workflow_id}", {'step_order' => Array(workflow['step_order']) + [step['id']]})
          new_action = @automation_api.create('actions', {'type' => 'manual'}.merge(action).merge('step_id' => step['id']))
          @automation_api.update("steps/#{step['id']}", {'action_order' => [new_action['id']]})
          Cli::Result::SingleObject.new(new_action)
        end

        # automation helper methods

        # Get one job. `GET workflow_instances/<id>` does not answer on the server (the job is searched without an index on `instance_id`),
        # so use the list, which does. The search string `q` matches the UUID (`instance_id`) but not the numeric identifier:
        # in this case, browse the list.
        # @param instance_id [String] Numeric identifier or UUID of the job
        # @return [Hash] The job
        def workflow_instance_find(instance_id)
          instance_id = instance_id.to_s
          is_uuid = instance_id.include?('-')
          limit = 1000
          offset = 0
          loop do
            query = {'limit' => limit, 'offset' => offset, 'sort' => '-state_change_time'}
            query['q'] = instance_id if is_uuid
            page = @automation_api.read('workflow_instances', query)
            found = page['workflow_instances'].find { |job| job[is_uuid ? 'instance_id' : 'id'].eql?(instance_id) }
            return found unless found.nil?
            offset += limit
            raise Cli::BadIdentifier.new('Workflow instance', instance_id) if is_uuid || offset >= page['total_count'].to_i
          end
        end

        def workflow_details(workflow_id)
          workflow = @automation_api.read("workflows/#{workflow_id}")
          steps = Array(workflow['step_order']).map do |step_id|
            step = @automation_api.read("steps/#{step_id}")
            actions = Array(step['action_order']).map { |action_id| @automation_api.read("actions/#{action_id}") }
            step.merge('actions' => actions)
          end
          workflow.merge('steps' => steps)
        end

        def workflow_export_data(workflow_id)
          wf = workflow_details(workflow_id)
          portable_steps = Array(wf['steps']).each_with_index.map do |step, step_idx|
            portable_actions = Array(step['actions']).each_with_index.map do |action, act_idx|
              action_data = action.dup
              orig_action_id = action_data.delete('id')
              action_data.delete('step_id')
              action_data.delete('created_at')
              action_data.delete('updated_at')
              action_data.delete('user_id')
              action_data.delete('organization_id')
              {
                'ref_id' => orig_action_id || "action_#{step_idx + 1}_#{act_idx + 1}",
                'name'   => action_data['name'],
                'type'   => action_data['type'],
                'data'   => action_data['data']
              }.compact
            end
            orig_step_id = step['id']
            {
              'ref_id'  => orig_step_id || "step_#{step_idx + 1}",
              'name'    => step['name'],
              'actions' => portable_actions
            }.compact
          end
          {
            'name'                   => wf['name'],
            'trigger_type'           => wf['trigger_type'] || 'manual',
            'allow_notifications'    => wf['allow_notifications'] || false,
            'workflow_notifications' => wf['workflow_notifications'] || {},
            'steps'                  => portable_steps
          }
        end

        def workflow_import_data(manifest)
          raise Cli::BadArgument, 'Manifest must be a Hash' unless manifest.is_a?(Hash)
          wf_params = {
            'name'                   => manifest['name'] || 'Imported Workflow',
            'trigger_type'           => manifest['trigger_type'] || 'manual',
            'allow_notifications'    => manifest['allow_notifications'] || false,
            'workflow_notifications' => manifest['workflow_notifications'] || {}
          }
          new_wf = @automation_api.create('workflows', wf_params)
          wf_id = new_wf['id']

          step_id_map = {}
          action_id_map = {}
          created_step_ids = []

          begin
            Array(manifest['steps']).each_with_index do |step_data, s_idx|
              step_name = step_data['name'] || "Step #{s_idx + 1}"
              old_step_ref = step_data['ref_id'] || step_data['id'] || "step_#{s_idx + 1}"
              new_step = @automation_api.create('steps', {'workflow_id' => wf_id, 'name' => step_name})
              new_step_id = new_step['id']
              step_id_map[old_step_ref] = new_step_id
              created_step_ids << new_step_id
              # The API refuses an action whose step is not yet in the workflow
              @automation_api.update("workflows/#{wf_id}", {'step_order' => created_step_ids})

              created_action_ids = []
              Array(step_data['actions']).each_with_index do |action_data, a_idx|
                old_action_ref = action_data['ref_id'] || action_data['id'] || "action_#{s_idx + 1}_#{a_idx + 1}"
                action_payload = {
                  'step_id' => new_step_id,
                  'name'    => action_data['name'] || (s_idx.zero? && a_idx.zero? ? 'Trigger' : "Action #{a_idx + 1}"),
                  'type'    => action_data['type'] || 'manual',
                  'data'    => remap_references(action_data['data'] || {}, step_id_map, action_id_map)
                }
                new_act = @automation_api.create('actions', action_payload)
                new_act_id = new_act['id']
                action_id_map[old_action_ref] = new_act_id
                created_action_ids << new_act_id
              end
              @automation_api.update("steps/#{new_step_id}", {'action_order' => created_action_ids})
            end
          rescue StandardError
            # do not leave a partial workflow behind
            begin
              @automation_api.delete("workflows/#{wf_id}")
            rescue StandardError => e
              Log.log.warn { "Could not delete partial workflow #{wf_id}: #{e.message}" }
            end
            raise
          end

          workflow_details(wf_id)
        end

        # The copy is made by the server: the API does not return secrets (tokens, passwords), so an export/import would lose them.
        def workflow_duplicate(workflow_id, new_name: nil)
          new_name ||= @automation_api.read("workflows/#{workflow_id}/default_copy_name")['default_copy_name']
          @automation_api.create("workflows/#{workflow_id}/copy", {'name' => new_name})
        end

        # Reference to an action output in a string: step_id_<STEP>.action_id_<ACTION>
        ACTION_OUTPUT_REFERENCE = /step_id_((?>[^.\s{}"']{1,256}))\.action_id_((?>[^.\s{}"']{1,256}))/
        private_constant :ACTION_OUTPUT_REFERENCE

        # Replace the step and action identifiers of the manifest by the new ones, in all strings of `data`
        # (action fields as well as `substitutions[].template`).
        # One pass only: an identifier that was just replaced must not be replaced again.
        # @param data [Object] Hash, Array, or scalar to copy
        # @param step_map [Hash] manifest step reference => new step id
        # @param action_map [Hash] manifest action reference => new action id
        # @return [Object] copy of `data`
        def remap_references(data, step_map, action_map)
          case data
          when Hash then data.transform_values { |v| remap_references(v, step_map, action_map) }
          when Array then data.map { |v| remap_references(v, step_map, action_map) }
          when String
            data.gsub(ACTION_OUTPUT_REFERENCE) { "step_id_#{step_map.fetch(Regexp.last_match(1), Regexp.last_match(1))}.action_id_#{action_map.fetch(Regexp.last_match(2), Regexp.last_match(2))}" }
          else data
          end
        end

        # automation guide methods

        def automation_guide_document
          require_relative '../../uri_reader'
          UriReader.read_first(AOC_AUTOMATION_GUIDE_URLS, what: 'AoC Automation Development Guide')
        end

        def automation_guide_toc(level)
          require_relative '../../markdown'
          Cli::Result::ObjectList.new(Markdown.toc(automation_guide_document, max_level: level || 3), fields: %w[level title anchor])
        end

        def automation_guide_section(anchor)
          require_relative '../../markdown'
          text = Markdown.extract_section(automation_guide_document, anchor)
          Aspera.assert(!text.nil?, type: Cli::Error) { "Section not found: #{anchor}, use `toc` to list anchors" }
          Cli::Result::Text.new(text)
        end

        # admin > client > set_pub_key
        def action_admin_client_set_pub_key(private_key_pem:, client_id:, **)
          c = aoc_res_cfg(:client)
          the_public_key = OpenSSL::PKey::RSA.new(private_key_pem).public_key.to_s
          aoc_api.update("#{c[:path]}/#{client_id}", {jwt_grant_enabled: true, public_key: the_public_key})
          Cli::Result::Success.new
        end

        # admin > ats — build and return an Ats plugin instance wired to the AoC ATS API.
        # Mount target of `admin ats`.
        # @return [Ats::Commands] configured Ats plugin instance
        def build_ats_plugin(**)
          ats_api = Rest::Client.new(**aoc_api.params.deep_merge({
            base_url: "#{aoc_api.base_url}/admin/ats/pub/v1",
            auth:     {params: {scope: Api::Scope::ADMIN_USER}}
          }))
          Ats::Commands.new(context: context, api: ats_api)
        end

        # admin > node > do - mount target: Gen4 commands on the node, admin scope
        def admin_node_do_plugin(node_id:, **)
          nodegen4_plugin(node_id, scope: Node::Api::Scope::ADMIN)
        end

        # admin > node > bearer_token
        def action_admin_node_bearer_token(scope:, node_id:, **)
          scope ||= Node::Api::Scope::ADMIN
          node_api = aoc_api.node_api_from(node_id: node_id, scope: scope)
          Cli::Result::Text.new(node_api.oauth.authorization)
        end

        # Setting of an access control rule for the type of the policy, as the web app
        def access_control_setting(network_policy_id)
          type = aoc_api.read("admin/network_policies/#{network_policy_id}")['access_control_type']
          case type
          when 'allow_following' then :allow
          when 'disallow_following' then :disallow
          else raise Cli::BadArgument, "policy_setting required: access_control_type of the policy is #{type}"
          end
        end

        # admin > dropbox > update_self_registration_link
        def action_admin_dropbox_update_self_registration_link(dropbox_id:, **)
          Cli::Result::SingleObject.new(aoc_api.create("admin/dropboxes/#{dropbox_id}/update_self_registration_link", {}), fields: %w[id name self_register_url_id])
        end

        # admin > user > invite
        def action_admin_user_invite(user_id:, **)
          aoc_api.create('admin/invitations', {'user_id' => user_id})
          Cli::Result::Status.new('invited')
        end

        # admin > user|group > shared_folders
        %i[user group].each do |member_type|
          define_action_method([:admin, member_type, :shared_folders]) do |**kwargs|
            result_list('admin/shared_folders_memberships', base_query: {'member_type' => member_type.to_s, 'member_id' => kwargs.fetch(:"#{member_type}_id")},
              fields: %w[node_name file_id share_as workspace_id agg_access_levels], query_component: AOC_SCHEMA)
          end
        end

        # admin > kms_profile > nodes
        def action_admin_kms_profile_nodes(kms_profile_id:, **)
          Cli::Result::ObjectList.new(aoc_api.read("#{aoc_res_path(:kms_profile)}/#{kms_profile_id}/nodes"))
        end

        # admin > package > download_counts (also packages > download_counts)
        def action_admin_package_download_counts(package_id:, **)
          result_list("packages/#{package_id}/download_counts", base_query: {'embed[]' => 'user'}, fields: %w[user_id user.email full partial failed active],
            query_component: AOC_SCHEMA, schema_path: 'packages/{id}/download_counts')
        end

        # admin > node > update_status
        def action_admin_node_update_status(node_id:, **)
          Cli::Result::SingleObject.new(aoc_api.read("#{aoc_res_path(:node)}/#{node_id}/update_status"), fields: %w[status error_time error_message])
        end

        # admin > workspace > dropbox — res_id: already in ctx via arguments:(:identifier)
        def setup_admin_workspace_dropbox(workspace_id:, **)
          {ws_res_id: workspace_id}
        end

        # admin > workspace > shared_folder — res_id: already in ctx via arguments:(:identifier)
        def setup_admin_workspace_shared_folder(workspace_id:, **)
          resource_instance_path = "#{aoc_res_path(:workspace)}/#{workspace_id}"
          query = query_read_delete(default: Api.workspace_access(workspace_id).merge({'admin' => true}))
          shared_folders = aoc_api.read_with_paging("#{resource_instance_path}/permissions", query)[:items]
          {ws_res_id: workspace_id, shared_folders: shared_folders}
        end

        # admin > workspace > shared_folder > node|member — shared_folder_id: already in ctx via arguments:(:identifier)
        def resolve_sf_item(shared_folders:, shared_folder_id:, **)
          sf_item = shared_folders.find { |i| i['id'].eql?(shared_folder_id) }
          raise Cli::BadIdentifier.new('Shared folder', shared_folder_id) if sf_item.nil?
          {sf_item: sf_item}
        end

        alias_method :setup_admin_workspace_shared_folder_node,   :resolve_sf_item
        alias_method :setup_admin_workspace_shared_folder_member, :resolve_sf_item

        # admin > workspace > shared_folder > node - mount target: Gen4 commands on the shared folder, admin scope
        def admin_workspace_shared_folder_node_plugin(sf_item:, **)
          nodegen4_plugin(sf_item['node_id'], file_id: sf_item['file_id'], scope: Node::Api::Scope::ADMIN)
        end

        # admin > workspace > shared_folder > member > list
        def action_admin_workspace_shared_folder_member_list(ws_res_id:, sf_item:, **)
          node_api = aoc_api.node_api_from(
            node_id:        sf_item['node_id'],
            workspace_id:   ws_res_id,
            workspace_name: nil,
            scope:          Node::Api::Scope::USER
          )
          result = node_api.read('permissions', {'file_id' => sf_item['file_id'], 'tag' => "aspera.files.workspace.id=#{ws_res_id}"})
          result.each do |item|
            item['member'] = begin
              if Api.workspace_access?(item)
                {'name' => '[Internal permission]'}
              else
                aoc_api.read("admin/#{item['access_type']}s/#{item['access_id']}")
              end
            rescue StandardError => e
              # e.g. member deleted: the error is shown instead of the name
              {'name' => e.to_s}
            end
          end
          # TODO : read users and group name and add, if query "include_members"
          Cli::Result::ObjectList.new(result, fields: %w[access_type access_id access_level last_updated_at member.name member.email member.system_group_type member.system_group])
        end

        # admin > user > preferences|notifications > show|modify
        # (user_id: argument of the preferences|notifications node)
        USER_PREF_PATHS.each do |pref, pref_path|
          define_action_method([:admin, :user, pref, :show]) do |user_id:, **|
            Cli::Result::SingleObject.new(aoc_api.read("#{aoc_res_path(:user)}/#{user_id}/#{pref_path}"))
          end
          define_action_method([:admin, :user, pref, :modify]) do |user_id:, **kwargs|
            aoc_api.update("#{aoc_res_path(:user)}/#{user_id}/#{pref_path}", kwargs.fetch(pref))
            Cli::Result::Status.new('modified')
          end
        end

        def action_gateway(parameters: {}, **)
          # Loaded on use: web server
          require_relative '../faspex4/gw_servlet'
          Faspex4::GWServlet.serve(parameters.symbolize_keys, type: Cli::BadArgument) do
            workspace_id = aoc_api.workspace_info[:id]
            ->(faspex_pkg_parameters) { faspex4_send_to_aoc(faspex_pkg_parameters, workspace_id) }
          end
          return Cli::Result::Status.new('Gateway terminated')
        end

        # Map Faspex 4 /send API to AoC package create
        # parameters from user to Faspex API call
        # https://developer.ibm.com/apis/catalog/aspera--aspera-faspex-client-sdk/Sending%20Packages%20(API%20v.3)
        # @param faspex_pkg_parameters [Hash]   Faspex 4 package creation
        # @param workspace_id          [String] Workspace of the package
        # @return [Hash] Transfer spec to upload the package files
        def faspex4_send_to_aoc(faspex_pkg_parameters, workspace_id)
          faspex_pkg_delivery = faspex_pkg_parameters['delivery']
          package_data = {
            # 'file_names'   => faspex_pkg_delivery['sources'][0]['paths'],
            'name'         => faspex_pkg_delivery['title'],
            'note'         => faspex_pkg_delivery['note'],
            'recipients'   => faspex_pkg_delivery['recipients'],
            'workspace_id' => workspace_id
          }
          aoc_api.create_package_simple(package_data, true, nil)[:spec]
        end
        private :faspex4_send_to_aoc
      end
      # Hint of an error of authentication with a private key (JWT)
      Cli::Hints.add(
        exception:   Rest::CallError,
        match:       /invalid_grant/,
        remediation: [
          'Check your public key in your AoC user profile.'
        ]
      )
    end
  end
end
