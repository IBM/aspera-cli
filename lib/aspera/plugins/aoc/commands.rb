# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../schema/registry'
require_relative '../../cli/plugins/oauth'
require_relative '../../cli/hints'
require_relative '../../cli/mailer'
require_relative '../node/commands'
require_relative '../ats/commands'
require_relative '../../environment'
require_relative '../../cli/wizard'
require_relative '../node/agent'
require_relative '../../transfer/spec'
require_relative 'api'
require_relative 'admin_resources'
require_relative 'commands/short_links'
require_relative 'commands/packages'
require_relative 'commands/workflows'
require_relative '../node/api'
require_relative '../../persistency_action_once'
require_relative '../../id_generator'
require_relative '../../assert'
require_relative 'graphql'
require_relative '../../rainbow'
require_relative '../xfer/transfer_agent'
require_relative '../faspex4/gateway_options'
require_relative '../../hash_ext'
require 'date'
using Rainbow
using Aspera::HashExt

module Aspera
  module Plugins
    module Aoc
      class Commands < Cli::Plugins::Base
        include ShortLinks
        include Packages
        include Workflows

        # Key of the schema of options (see `plugin.yaml`)
        PACKAGE_FOLDER_OPTIONS = 'aoc_opts:components.schemas.PackageFolderOptions'
        # default redirect for AoC web auth
        REDIRECT_LOCALHOST = 'http://localhost:12345'
        # admin objects that can be manipulated (see admin_resources.rb)
        ADMIN_OBJECTS = AdminResources::OBJECTS
        private_constant :REDIRECT_LOCALHOST, :ADMIN_OBJECTS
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

          # @return [String, nil] Percent selector of an admin resource, for the description of its identifier, `nil` if it cannot be selected by a field
          def admin_selector(res)
            # Without `q`, the whole list is searched by the given field
            return '%<FIELD>:<VALUE>' if ADMIN_OBJECT_CONFIG.dig(res, :q).eql?(false)
            fields = aoc_res_cfg(res)[:list_fields]
            '%name:<NAME>' if ADMIN_OBJECT_CONFIG.dig(res, :named) != false && (fields.nil? || fields.include?('name'))
          end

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
            end
          end
          myself = aoc_api.read('self')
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
          items, total = aoc_api.read_with_paging(resource_class_path, with_base_query(base_query, query).compact)
          return Cli::Result::ObjectList.new(items, fields: fields, total: total)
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

        # Names of admin resources in descriptions, when not the one of the command
        ADMIN_NOUNS = {dropbox: 'shared inbox', dropbox_membership: 'shared inbox membership'}.freeze
        private_constant :ADMIN_NOUNS
        # Arguments of the node-to-node `transfer` command (files, admin node do, shared folder node)
        TRANSFER_ARGS = [{name: :direction, description: 'Node that starts the transfer: push source, pull destination', allowed: %i[push pull]}, {name: :source_folder, description: 'Folder the files are transferred from'}].freeze
        # Mount of the Node plugin Gen4 commands (`node access_keys do <id> ...`), instance: set per mount point
        NODE_GEN4_MOUNT = AdminResources::NODE_GEN4_MOUNT
        # Resource of analytics events (`admin analytics transfers|files`)
        EVENT_RESOURCE_TYPE_ARG = {name: :event_resource_type, description: 'Kind of resource whose events are listed', allowed: %i[organizations users nodes]}.freeze
        EVENT_RESOURCE_ID_ARG = {name: :event_resource_id, description: 'Resource identifier, empty for the one of the current user'}.freeze
        private_constant :TRANSFER_ARGS, :NODE_GEN4_MOUNT, :EVENT_RESOURCE_TYPE_ARG, :EVENT_RESOURCE_ID_ARG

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


        # Build analytics REST API (shared by action_admin_analytics_*)
        def build_analytics_api
          Rest::Client.new(**aoc_api.params.deep_merge({
            base_url: "#{aoc_api.base_url.gsub('/api/v1', '')}/analytics/v2",
            auth:     {params: {scope: Api::Scope::ADMIN_USER}}
          }))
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
            noun           = ADMIN_NOUNS.fetch(res) { entity_noun(res, singular: false) }
            selector       = admin_selector(res)
            id_arg_spec    = is_singleton ? [] : [{name: :"#{res}_id", description: identifier_description(noun, selector), type: :identifier, lookup: :"lookup_aoc_#{res}_id"}]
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
                    [{name: res, description: body_description(:create, noun), type: Hash, bulk: true, schema: c[:schema]}]
                  elsif op.eql?(:modify)
                    c = aoc_res_cfg(res)
                    [{name: res, description: body_description(:modify, noun), type: Hash, schema: c[:modify_schema]}]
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
            arguments: [{name: :shared_folder_id, description: 'Shared folder identifier, as shown by `shared_folder list`', type: :identifier}],
            setup: :setup_admin_workspace_shared_folder_node,
            mount: NODE_GEN4_MOUNT.merge(instance: :admin_workspace_shared_folder_node_plugin)
          command :member, description: 'Show folder members',
            arguments: [{name: :shared_folder_id, description: 'Shared folder identifier, as shown by `shared_folder list`', type: :identifier}],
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
          command :list, description: 'List dropboxes in workspace',
            action: ->(ws_res_id:, **) { result_list('dropboxes', base_query: {'workspace_id' => ws_res_id}, fields: %w[id name description], query_component: AOC_SCHEMA) }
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
              arguments: [{name: pref, description: body_description(:modify, "user #{pref}"), type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, "users/{id}/#{pref_path}.put")}]
          end
        end
        # admin > dropbox > join_request (dropbox_id: argument of the join_request node)
        commands_under %i[admin dropbox join_request] do
          join_request_id = {name: :join_request_id, description: 'Join request identifier', type: :identifier}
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
        target_node_arg = {name: :target_node_id, description: 'Node identifier, or %name:<NAME>', type: :identifier, lookup: :lookup_aoc_node_id}
        {
          initiation_rule:     ['initiation_policies', [target_node_arg]],
          access_control_rule: ['access_control_policies', [target_node_arg, {name: :policy_setting, description: 'Default: from the access control type of the policy', allowed: %i[allow disallow], mandatory: false}]]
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
            command :delete, description: 'Delete a rule of the policy', arguments: [{name: :rule_id, description: 'Rule identifier'}],
              action: ->(network_policy_id:, rule_id:, **) { aoc_api.delete("admin/network_policies/#{network_policy_id}/#{rule_path}/#{rule_id}").then { Cli::Result::Status.new('deleted') } }
          end
        end
        commands_under %i[admin integrations] do
          command :list, description: 'List the integrations available, with their options',
            action: ->(**) { Cli::Result::ObjectList.new(aoc_api.read('admin/integrations')) }
          command :watermark_identity, description: 'Find the user of a watermark identity', arguments: [{name: :identity_id, description: 'Watermark identity (integer) read in a video'}],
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
          auth_provider_id = {name: :auth_provider_id, description: 'Authentication provider identifier', type: :identifier}
          command :list, description: operation_description(:list, 'auth provider'), query_schema: Schema::Registry.query_params(AOC_SCHEMA, 'auth_providers'),
            action: ->(**) { result_list('admin/auth_providers', query_component: AOC_SCHEMA) }
          command :show, description: operation_description(:show, 'auth provider'), arguments: [auth_provider_id],
            action: ->(auth_provider_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("admin/auth_providers/#{auth_provider_id}")) }
          command :modify, description: operation_description(:modify, 'auth provider'),
            arguments: [auth_provider_id, {name: :auth_provider, description: 'Fields of the authentication provider to change', type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, 'auth_providers/{id}.put')}],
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
              {name: :aggregate, description: 'Usage total over the period, or per month',   mandatory: false, default: :ALL, allowed: %i[ALL MONTHLY]},
              {name: :start_date, description: 'First day, YYYY-MM-DD (default: one year ago)',  mandatory: false, default: nil},
              {name: :end_date, description: 'Last day, YYYY-MM-DD (default: today)',    mandatory: false, default: nil}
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
              {name: :event_uuid, description: 'Transfer event identifier', type: :identifier}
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
                arguments: [{name: :settings, description: 'Fields of the application settings to change', type: Hash}],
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
                arguments: [{name: :instance_id, description: 'Application instance identifier', type: :identifier}]
              command :modify, description: "Modify #{app_type} instance",
                arguments: [{name: :instance_id, description: 'Application instance identifier', type: :identifier}, {name: :instance, description: 'Fields of the application instance to change', type: Hash}]
            end
          end
        end
        commands_under %i[admin application membership] do
          command :list, description: 'List app memberships', action: ->(**) { result_list('apps/app_memberships') }
          command :show, description: 'Show an app membership', arguments: [{name: :membership_id, description: 'Application membership identifier', type: :identifier}],
            action: ->(membership_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("apps/app_memberships/#{membership_id}", query_read_delete)) }
          command(
            :delete, description: 'Delete an app membership', arguments: [{name: :membership_id, description: 'Application membership identifier', type: :identifier}],
            action: lambda do |membership_id:, **|
              aoc_api.delete("apps/app_memberships/#{membership_id}")
              Cli::Result::Status.new('deleted')
            end
          )
          command :create, description: 'Create an app membership', arguments: [{name: :membership, description: 'Fields of the new membership, with app_type (e.g. packages)', type: Hash}]
        end
        command :automation,        description: 'Manage automation'
        command :gateway,           description: 'Start AoC Faspex4 gateway', security: :low,
          arguments: [{name: :parameters, description: 'Settings of the gateway web server', type: Hash, mandatory: false, default: {}, schema: Faspex4::GatewayOptions::SCHEMA}]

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
              arguments: [{name: :profile, description: 'Fields of the user profile to change', type: Hash}],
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
            command :create, description: operation_description(:create, 'contact'), arguments: [{name: :contact, description: 'Fields of the new contact', type: Hash, bulk: true, schema: aoc_res_cfg(:contact)[:schema]}]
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
              arguments: [{name: pref, description: body_description(:modify, label), type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, "users/{id}/#{pref_path}.put")}],
              action: lambda { |**kwargs|
                aoc_api.update("users/#{aoc_api.current_user_info(exception: true)['id']}/#{pref_path}", kwargs.fetch(pref))
                Cli::Result::Status.new('modified')
              }
          end
        end

        package_commands

        # files sub-commands: Gen4 commands are mounted, plus AoC-specific commands
        commands_under :files do
          command :short_link, description: 'Manage file short link',
            arguments: [{name: :folder, description: 'Path of the folder to share with the link'}, {name: :link_type, description: 'public: no login, private: login required', allowed: %i[public private]}],
            setup: :setup_files_short_link
          short_link_commands :short_link
          command :transfer, description: 'Transfer files (node-to-node)', arguments: TRANSFER_ARGS,
            action: ->(direction:, source_folder:, **) { nodegen4_transfer(aoc_api.home[:node_id], file_id: aoc_api.home[:file_id], scope: Node::Api::Scope::USER, direction: direction, source_folder: source_folder) }
        end

        automation_commands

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

        # --- handler methods ---

        def action_reminder(**)
          user_email = options.get_option(:username, mandatory: true)
          no_auth_api = Api.new(url: options.get_option(:url), auth: :none)
          no_auth_api.create('organization_reminders', {email: user_email})
          return Cli::Result::Status.new("List of organizations user is member of, has been sent by e-mail to #{user_email}")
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
        # One method per non-singleton resource: percent selector on a name or email searches with `q=<value>`.
        # In the whole list if `q: false`, or for another field: `q` does not search all fields.
        ADMIN_OBJECTS.reject { |r| ADMIN_OBJECT_CONFIG.dig(r, :singleton) }.each do |res|
          define_method(:"lookup_aoc_#{res}_id") do |field, value, **|
            path = aoc_res_path(res)
            if Api::CONTACT_FIELDS.include?(field) && !ADMIN_OBJECT_CONFIG.dig(res, :q).eql?(false)
              # A user is often given by email with `%name:`
              field = Api::CONTACT_FIELDS if res.eql?(:user) && field.eql?('name')
              next aoc_api.lookup_with_q(path, value: value, field: field)['id']
            end
            Rest::List.lookup_entity_generic(field: field, value: value, entity: path) { aoc_api.read_with_paging(path, {}).first }['id']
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
          shared_folders = aoc_api.read_with_paging("#{resource_instance_path}/permissions", query).first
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
