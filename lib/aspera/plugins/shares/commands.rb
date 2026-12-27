# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../cli/plugins/basic_auth'
require_relative '../../cli/result'
require_relative '../../schema/registry'
require_relative '../node/commands'
require_relative '../node/api'
require_relative 'shares_web'
require_relative '../../assert'
require_relative '../../rest/list'

module Aspera
  module Plugins
    module Shares
      # Plugin for Aspera Shares v1
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::BasicAuth
        describe_option :url, 'URL of Shares, e.g. https://shares.example.com'
        describe_option :username, 'Shares user'
        describe_option :password, 'Password of the Shares user'

        # Key of the Shares API in the schemas of the bundle (manifest), with the path prefix of the admin API
        API_SCHEMA = 'shares+/api/v1'
        # path for node API after base url
        NODE_API_PATH = 'node_api'
        # path for node admin after base url
        ADMIN_API_PATH = 'api/v1'
        # path for authentication (SAML login page, OAuth token) after base url
        AUTH_API_PATH = 'auth'
        # default URL that receives the tokens, with auth `web` and `ui.web_auth=port`
        REDIRECT_LOCALHOST = 'http://localhost:12345'
        AUTH_TYPES = %i[basic web].freeze
        option :auth,         description: 'Type of authentication: user and password, or Web browser (SAML)', allowed: AUTH_TYPES, default: :basic
        option :redirect_uri, description: "Web authentication with ui.web_auth=port: loopback URL that receives the tokens (default: #{REDIRECT_LOCALHOST})"
        class << self
          # Check various endpoints on Shares
          # @return [Hash] with version, ping, api
          def health_check(url)
            result = {}
            # Get version from main page
            result[:version] =
              begin
                version = nil
                login_page = Rest::Client
                  .new(base_url: url, redirect_max: 2)
                  .read('', headers: {'Accept'=>'text/html'})
                Aspera.assert(login_page.include?('aspera-Shares')) { 'not Shares' }
                if (m = login_page.match(/\(v([0-9a-f.]+)\)/))
                  version = m[1]
                  if (m = login_page.match(/Patch level ([0-9]+)/))
                    version = "#{version} #{m[0]}"
                  end
                end
                result[:saml] = login_page.include?('/auth/saml')
                version.nil? ? 'no version' : version
              rescue => e
                e
              end
            result[:ping] =
              begin
                Rest::Client
                  .new(base_url: "#{url}/#{NODE_API_PATH}")
                  .read('ping', headers: {'Content-Type' => Mime::JSON})
                'ping ok'
              rescue => e
                e
              end
            result[:api] =
              begin
                data, resp = Rest::Client
                  .new(base_url: "#{url}/#{NODE_API_PATH}", redirect_max: 1)
                  .read('info', exception: false, ret: :both)
                # shall fail: shares requires auth, but we check error message
                if resp.code.to_s.eql?('401') && data&.dig('error', 'user_message')&.include?('authentication failed')
                  'available'
                else
                  raise "not found (#{resp.code})"
                end
              rescue => e
                e
              end
            # Native JSON health check endpoint (no auth required)
            result[:system] =
              begin
                Rest::Client
                  .new(base_url: url)
                  .read('health_check')
              rescue => e
                e
              end
            result
          end

          # @return [Hash,NilClass]
          def detect(address_or_url)
            address_or_url = "https://#{address_or_url}" unless address_or_url.match?(%r{^[a-z]{1,6}://})
            health = health_check(address_or_url)
            return unless health[:api].is_a?(String)
            return {
              version: health[:version].is_a?(String) ? health[:version] : 'unknown',
              url:     address_or_url,
              saml:    health[:saml] || false
            }
          end
        end

        # @param wizard  [Wizard] The wizard object
        # @param app_url [String] Tested URL
        # @return [Hash] :preset_value, :test_args
        def wizard(wizard, app_url)
          auth_type = if !options.option_def(:auth).source.eql?(:default)
            options.get_option(:auth)
          elsif options.get_option(:password)
            :basic
          else
            saml_detected = begin
              self.class.health_check(app_url)[:saml] || false
            rescue StandardError
              false
            end
            formatter.display_status('SAML authentication is available.') if saml_detected
            if wizard.required
              formatter.display_status('Select authentication method:')
              options.prompt_user_input_in_list('auth', AUTH_TYPES)
            else
              saml_detected ? :web : :basic
            end
          end

          case auth_type
          when :web
            username = options.get_option(:username)
            preset_ids = username && !username.empty? ? [username] : ['web']
            preset_value = {
              url:  app_url,
              auth: :web.to_s
            }
            preset_value[:username] = username if username && !username.empty?
            redirect_uri = options.get_option(:redirect_uri)
            preset_value[:redirect_uri] = redirect_uri if redirect_uri
            {
              preset_ids:   preset_ids,
              preset_value: preset_value,
              test_args:    'files browse /'
            }
          when :basic
            username = options.get_option(:username, mandatory: true)
            {
              preset_ids:   [username],
              preset_value: {
                url:      app_url,
                username: username,
                password: options.get_option(:password, mandatory: true)
              },
              test_args:    'files browse /'
            }
          end
        end

        def initialize(**_)
          super
          @api_shares_admin = nil
        end

        # With `auth` `web`, the user authenticates with a browser (SAML), and the REST API uses the OAuth token.
        # Otherwise: user and password.
        # @param subpath [String, nil] Path of API after base URL
        # @return [Hash] Parameters of `Rest::Client`
        def basic_auth_params(subpath = nil)
          return super unless options.get_option(:auth).eql?(:web)
          url = options.get_option(:url, mandatory: true)
          username = options.get_option(:username)
          return {
            base_url: subpath.nil? ? url : "#{url}/#{subpath}",
            auth:     {
              type:         :oauth2,
              base_url:     "#{url}/#{AUTH_API_PATH}",
              grant_method: :shares_web,
              redirect_uri: options.get_option(:redirect_uri) || REDIRECT_LOCALHOST,
              # a token is cached for each user, if known
              cache_ids:    [username].compact
            }
          }
        end

        SAML_IMPORT_MANDATORY = %w[id name_id].freeze
        SAML_IMPORT_ALLOWED = (%w[email given_name surname] + SAML_IMPORT_MANDATORY).freeze

        # common to users and groups
        USR_GRP_SETTINGS = %i[transfer_settings app_authorizations share_permissions].freeze
        # transfer_settings supports delete (resets to global inheritance); app_authorizations and share_permissions do not
        TRANSFER_SETTINGS_OPS = %i[show modify delete].freeze
        # share_permissions is read-only (Rails only exposes index+show)
        SHARE_PERMISSIONS_OPS = %i[list show].freeze
        # group users (all): Rails only exposes index+show+update+destroy (no create)
        GROUP_USERS_OPS = (Operations::ALL - %i[create]).freeze
        # local group users: same operations (no create), via data/local_groups/{id}/local_users
        LOCAL_GROUP_USERS_OPS = GROUP_USERS_OPS
        # Arguments of group users commands, by operation
        GROUP_USERS_ID_ARG = {name: :user_id, description: identifier_description('user'), type: :identifier}.freeze
        GROUP_USERS_ARGS = {
          show:   [GROUP_USERS_ID_ARG],
          modify: [GROUP_USERS_ID_ARG, {name: :user, description: body_description(:modify, 'user'), type: Hash}],
          delete: [GROUP_USERS_ID_ARG]
        }.freeze
        # Percent selector of users and groups, in descriptions of arguments
        SELECTORS = {user: '%username:<NAME>', group: '%name:<NAME>'}.freeze
        SHARE_ID_DESCRIPTION = identifier_description('share', '%name:<NAME>')
        private_constant :GROUP_USERS_ID_ARG, :SELECTORS, :SHARE_ID_DESCRIPTION

        # --- DSL ---

        command :health,   description: 'Check Shares health'
        command :info,     description: 'Show server information', action: ->(**) { Cli::Result::SingleObject.new(basic_auth_api(NODE_API_PATH).read('info', headers: {'Content-Type' => Mime::JSON})) }
        command :files,    description: 'Browse and transfer files on Shares', aliases: [:repository],
          mount: {plugin: Node::Commands, instance: :shares_node_plugin, only: Node::Commands::COMMANDS_SHARES}
        command :admin,    description: 'Administer Shares', setup: :setup_admin
        command :share,    description: 'Shares accessible to current user'

        commands_under :share do
          command :list, description: 'List shares accessible to the current user',
            action: ->(**) { entity_list(api: basic_auth_api(ADMIN_API_PATH), entity: 'shares', items_key: 'shares') }
          command :event, description: 'Transfer notification events on a share'
          commands_under :event do
            command :create,
              description: 'Notify Shares of a completed transfer (triggers email alerts)',
              arguments: [
                {name: :share_id, description: SHARE_ID_DESCRIPTION, type: :identifier, lookup: :lookup_share_id_user},
                {name: :event, description: 'Transfer to notify, with key faux_transfer', type: Hash}
              ]
          end
        end

        commands_under :admin do
          commands_under :node do
            crud_commands entity: 'data/nodes', api: :@api_shares_admin, lookup: %w[name]
          end
          commands_under :ldap_config, description: 'LDAP configuration' do
            crud_commands entity: 'data/ldap_configs', api: :@api_shares_admin
          end
          command :share,             description: 'Manage shares'
          command :transfer_settings, description: 'Manage transfer settings'
          command :user,              description: 'Manage users'
          command :group,             description: 'Manage groups'
          commands_under :smtp_server, description: 'SMTP server' do
            crud_commands entity: 'data/smtp_server',
              api: :@api_shares_admin,
              is_singleton: true,
              body_component: API_SCHEMA,
              operations: %i[show create modify]
          end
          commands_under :directory do
            command :list, description: 'List configured authentication directories',
              action: ->(**) { entity_list(api: @api_shares_admin, entity: 'directories') }
            command :show,
              description: 'Get details of an authentication directory',
              arguments: [{name: :directory_id, description: 'Directory URN, as shown by `directory list`', type: :identifier}]
            command :users,
              description: 'Search users in a directory',
              arguments: [{name: :directory_id, description: 'Directory URN, as shown by `directory list`', type: :identifier}]
            command :groups,
              description: 'Search groups in a directory',
              arguments: [{name: :directory_id, description: 'Directory URN, as shown by `directory list`', type: :identifier}]
          end
          command :authenticate,
            description: 'Validate credentials and optionally check a permission',
            arguments: [{name: :credentials, description: 'Credentials: username, password, optionally required_permission', type: Hash}]
          # user / group: sub-commands per location, generated for both entity types
          %i[user group].each do |entity_type|
            commands_under entity_type do
              command :all,    description: "#{entity_type.capitalize}s from all sources"
              command :local,  description: "Local #{entity_type}s"
              command :ldap,   description: "LDAP #{entity_type}s"
              command :saml,   description: "SAML #{entity_type}s"
              command :search, description: "Search #{entity_type}s across all directories"

              user_fields = %w[id user_id username first_name last_name email] if entity_type.eql?(:user)
              # all: list/show/delete only (no create, no modify — users/groups/:all has no update route)
              lookup_method_all = :"lookup_shares_#{entity_type}_all_id"
              commands_under :all do
                crud_commands entity: "data/#{entity_type}s",
                  api:            :@api_shares_admin,
                  name:           entity_type.to_s,
                  operations:     Operations::ALL - %i[create modify],
                  lookup:         lookup_method_all,
                  selector:       SELECTORS[entity_type],
                  display_fields: user_fields && (user_fields + %w[directory_user])
                # share_permissions are read-only: tell where they are granted
                grant_hint = "read-only, grant with: admin share #{entity_type}_permissions"
                USR_GRP_SETTINGS.each do |setting|
                  # choose the operations set for this setting
                  setting_ops =
                    case setting
                    when :share_permissions then SHARE_PERMISSIONS_OPS
                    when :transfer_settings then TRANSFER_SETTINGS_OPS
                    else %i[show modify]
                    end
                  command setting,
                    description: setting.eql?(:share_permissions) ? "Permissions of a #{entity_type} on shares (#{grant_hint})" : "Manage #{entity_noun(setting, singular: false)} for a #{entity_type}",
                    arguments: [{name: :"#{entity_type}_id", description: identifier_description(entity_type.to_s, SELECTORS[entity_type]), type: :identifier, lookup: lookup_method_all}]
                  commands_under setting do
                    setting_ops.each do |op|
                      # share_permissions > show needs a share identifier (list does not), modify needs data
                      op_args =
                        case op
                        when :show   then setting.eql?(:share_permissions) ? [{name: :share_id, description: SHARE_ID_DESCRIPTION, type: :identifier, lookup: :lookup_share_id}] : nil
                        when :modify then [{name: setting, description: body_description(:modify, entity_noun(setting, singular: false)), type: Hash}]
                        end
                      op_description =
                        case [setting, op]
                        when %i[share_permissions list] then "List permissions of a #{entity_type} on shares (#{grant_hint})"
                        when %i[share_permissions show] then "Show permission of a #{entity_type} on a share (#{grant_hint})"
                        else "#{op.capitalize} #{entity_noun(setting, singular: false)} for a #{entity_type}"
                        end
                      command op, description: op_description, arguments: op_args
                    end
                  end
                end
                if entity_type.eql?(:group)
                  command :users,
                    description: 'Manage users of a group',
                    arguments: [{name: :group_id, description: identifier_description('group', SELECTORS[:group]), type: :identifier, lookup: :lookup_shares_group_all_id}]
                  commands_under :users do
                    GROUP_USERS_OPS.each do |op|
                      command op, description: "#{op.capitalize} users of a group", arguments: GROUP_USERS_ARGS[op]
                    end
                  end
                end
              end

              # local: full CRUD only — no nested settings (Rails does not nest transfer_settings/app_authorizations/share_permissions under local_users/local_groups)
              commands_under :local do
                lookup_method_local = :"lookup_shares_#{entity_type}_local_id"
                crud_commands entity: "data/local_#{entity_type}s",
                  api:            :@api_shares_admin,
                  name:           "local #{entity_type}",
                  lookup:         lookup_method_local,
                  selector:       SELECTORS[entity_type],
                  display_fields: user_fields,
                  body_component: API_SCHEMA
                if entity_type.eql?(:group)
                  command :users,
                    description: 'Manage users of a local group',
                    arguments: [{name: :group_id, description: identifier_description('local group', SELECTORS[:group]), type: :identifier, lookup: :lookup_shares_group_local_id}]
                  commands_under :users do
                    LOCAL_GROUP_USERS_OPS.each do |op|
                      local_op_args =
                        case op
                        when :show, :delete then [GROUP_USERS_ID_ARG]
                        when :modify then GROUP_USERS_ARGS[:modify]
                        end
                      command op, description: "#{op.capitalize} users of a local group", arguments: local_op_args
                    end
                  end
                end
              end

              # ldap: add only
              commands_under :ldap do
                command :add, description: "Add a LDAP #{entity_type}",
                  arguments: [{name: entity_type, description: "Name of the LDAP #{entity_type} to add", bulk: true}]
              end

              # saml: import only
              commands_under :saml do
                command :import, description: "Import a SAML #{entity_type}",
                  arguments: [{name: entity_type, description: 'SAML entry: id, name_id, optionally email, given_name, surname', type: Hash, bulk: true}]
              end

              # search: list + show by URN + (groups only) members
              # The cross-directory search endpoints return a collection object {"resource_type":"collection","members":[...]}
              # entity_plural captured at class-load time in the closure
              entity_plural_search = entity_type.eql?(:user) ? 'users' : 'groups'
              commands_under :search do
                command :list, description: "Search #{entity_type}s across all directories (use --query={q: '...'} to filter)",
                  action: ->(**) { entity_list(api: @api_shares_admin, entity: entity_plural_search, items_key: 'members') }
                command :show,
                  description: "Get directory #{entity_type} details by URN",
                  arguments: [{name: :"#{entity_type}_urn", description: "#{entity_type.capitalize} URN, as shown by `search list`", type: :identifier}]
                if entity_type.eql?(:group)
                  command :members,
                    description: 'Search members in a directory group',
                    arguments: [{name: :group_urn, description: 'Group URN, as shown by `search list`', type: :identifier}]
                end
              end
            end
          end
        end

        ENTITY_LOCATIONS = %i[all local].freeze
        SHARE_DISPLAY_FIELDS = %w[id name node_id directory percent_free].freeze
        private_constant :ENTITY_LOCATIONS, :SHARE_DISPLAY_FIELDS

        # Lookup methods used by arguments:(:identifier, lookup:) on setting nodes.
        # One method per entity_type/location combination; each returns the entity id.
        %i[user group].each do |entity_type|
          ENTITY_LOCATIONS.each do |location|
            lookup_method = :"lookup_shares_#{entity_type}_#{location}_id"
            define_method(lookup_method) do |field, value, **|
              path = admin_entity_path(entity_type, location)
              Rest::List.lookup_entity_generic(field: field, value: value, entity: entity_type) { @api_shares_admin.read(path) }['id']
            end
            private lookup_method
          end
        end

        commands_under %i[admin share] do
          crud_commands entity:         'data/shares',
            api:            :@api_shares_admin,
            display_fields: SHARE_DISPLAY_FIELDS,
            body_component: API_SCHEMA,
            lookup:         :lookup_share_id,
            selector:       '%name:<NAME>'
          command :user_permissions,
            description: 'Manage user permissions on a share',
            arguments: [{name: :share_id, description: SHARE_ID_DESCRIPTION, type: :identifier, lookup: :lookup_share_id}],
            setup: :setup_share_permissions
          command :group_permissions,
            description: 'Manage group permissions on a share',
            arguments: [{name: :share_id, description: SHARE_ID_DESCRIPTION, type: :identifier, lookup: :lookup_share_id}],
            setup: :setup_share_permissions
        end

        # share user_permissions and group_permissions: full CRUD, identified by the user or group id
        {user_permissions: :user, group_permissions: :group}.each do |perm_type, entity_type|
          commands_under [:admin, :share, perm_type] do
            crud_commands entity: :"share_#{perm_type}",
              api:            :@api_shares_admin,
              name:           entity_noun(perm_type),
              id_name:        :"#{entity_type}_id",
              id_description: identifier_description(entity_type.to_s, SELECTORS[entity_type]),
              lookup:         :"lookup_shares_#{entity_type}_all_id",
              body_component: API_SCHEMA,
              schema_entity:  "data/shares/{share_id}/#{perm_type}"
          end
        end

        commands_under %i[admin transfer_settings] do
          crud_commands entity: 'data/transfer_settings',
            api: :@api_shares_admin,
            is_singleton: true,
            operations: %i[show modify]
        end

        # --- setup ---

        # files - mount target: Node plugin on the Shares node API.
        # Node::Api (not plain Rest::Client) so that Node commands using its helpers work (e.g. spec, transport).
        # @return [Node]
        def shares_node_plugin(**)
          Node::Commands.new(context: context, api: Node::Api.new(**basic_auth_params(NODE_API_PATH)))
        end

        # Build the admin REST API and store in ivar.
        # @return [Hash] empty ctx (state stored in @api_shares_admin)
        def setup_admin(**)
          @api_shares_admin = basic_auth_api(ADMIN_API_PATH)
          {}
        end

        # share_id: resolved by Phase A via arguments:(:identifier, lookup: :lookup_share_id) on the perm_type node
        # @return [Hash] ctx with API path of user and group permissions of the share
        def setup_share_permissions(share_id:, **)
          %i[user_permissions group_permissions].to_h { |perm_type| [:"share_#{perm_type}", "data/shares/#{share_id}/#{perm_type}"] }
        end

        # Lookup a share id by field/value using the admin API.
        def lookup_share_id(field, value, **)
          Rest::List.lookup_entity_generic(field: field, value: value, entity: 'share') { @api_shares_admin.read('data/shares') }['id']
        end

        # Lookup a share id by field/value using the user-level API (for share event create).
        def lookup_share_id_user(field, value, **)
          data = basic_auth_api(ADMIN_API_PATH).read('shares')
          data = data['shares'] if data.is_a?(Hash)
          Rest::List.lookup_entity_generic(field: field, value: value, entity: 'share') { data }['id']
        end

        # --- health ---

        def action_health(**)
          nagios = Nagios.new
          shares_url = options.get_option(:url, mandatory: true)
          health = self.class.health_check(shares_url)
          nagios.add_ok('version', health[:version]) if health[:version].is_a?(String)
          if health[:ping].is_a?(String)
            nagios.add_ok('ping', health[:ping])
          else
            nagios.add_critical('ping', health[:ping].to_s)
          end
          if health[:api].is_a?(String)
            nagios.add_ok('API', health[:api])
          else
            nagios.add_critical('API', health[:api].to_s)
          end
          if health[:system].is_a?(Hash)
            sys = health[:system]
            # one status item for the license (standard or entitlement)
            if sys['valid_license'] || sys['entitled']
              nagios.add_ok('license', sys['entitled'] ? 'entitled' : 'valid')
            else
              nagios.add_critical('license', 'invalid')
            end
            # one status item per configured node
            (sys['nodes'] || []).each do |node|
              if node['status'].to_s.casecmp('active').zero?
                nagios.add_ok("node #{node['id']}", node['status'])
              else
                nagios.add_critical("node #{node['id']}", node['status'])
              end
            end
          else
            nagios.add_critical('system', health[:system].to_s)
          end
          Cli::Result::ObjectList.new(nagios.status_list)
        end

        private

        # @return [String] admin API path for the given entity_type and location
        def admin_entity_path(entity_type, location)
          prefix = location.eql?(:all) ? '' : "#{location}_"
          "data/#{prefix}#{entity_type}s"
        end

        # --- admin > user|group handlers ---

        # Shared handler for USR_GRP_SETTINGS (transfer_settings, app_authorizations, share_permissions)
        # @param entity_type [Symbol] :user or :group
        # @param location    [Symbol] :all or :local
        # @param setting     [Symbol] one of USR_GRP_SETTINGS
        # @param op          [Symbol] CRUD operation
        # entity_id: resolved via arguments:(:identifier) on the setting node
        # share_id: (share_permissions show) and data: (modify) resolved via arguments: on the leaf
        def admin_entity_setting(entity_type, location, setting, op, entity_id:, share_id: nil, data: nil)
          entity_path = "#{admin_entity_path(entity_type, location)}/#{entity_id}/#{setting}"
          # A single value, without identifier: `entity_delete` appends one to the path, and shows it
          if op.eql?(:delete)
            @api_shares_admin.delete(entity_path)
            return Cli::Result::Status.new('deleted')
          end
          send(:"entity_#{op}", api: @api_shares_admin, entity: entity_path, id: share_id, is_singleton: !setting.eql?(:share_permissions), data: data)
        end

        # Shared handler for :users (group only)
        # group_id: resolved by Phase A via arguments:(:identifier) on the :users node
        # user_id: and data: resolved via arguments: on the leaf (GROUP_USERS_ARGS)
        def admin_entity_users(entity_type, location, op, group_id:, user_id: nil, data: nil)
          path = admin_entity_path(entity_type, location)
          prefix = location.eql?(:all) ? '' : "#{location}_"
          send(:"entity_#{op}", api: @api_shares_admin, entity: "#{path}/#{group_id}/#{prefix}users", id: user_id, data: data)
        end

        # Generate action_admin_<user|group>_<location>_<verb> for all combinations
        %i[user group].each do |entity_type|
          # all: list/show/delete only — nested settings (transfer_settings, app_authorizations, share_permissions) only under :all
          # local: full CRUD only — no nested settings under local_users/local_groups
          ENTITY_LOCATIONS.each do |location|
            unless location.eql?(:local)
              USR_GRP_SETTINGS.each do |setting|
                # choose the operations set for this setting
                setting_ops =
                  case setting
                  when :share_permissions then SHARE_PERMISSIONS_OPS
                  when :transfer_settings then TRANSFER_SETTINGS_OPS
                  else %i[show modify]
                  end
                setting_ops.each do |op|
                  define_action_method([:admin, entity_type, location, setting, op]) do |**kwargs|
                    admin_entity_setting(entity_type, location, setting, op, entity_id: kwargs[:"#{entity_type}_id"], share_id: kwargs[:share_id], data: kwargs[setting])
                  end
                end
              end
            end
            next unless entity_type.eql?(:group)
            if location.eql?(:all)
              # all group users: no create route (Rails only exposes index+show+update+destroy)
              GROUP_USERS_OPS.each do |op|
                define_action_method([:admin, entity_type, :all, :users, op]) do |group_id:, user_id: nil, user: nil, **|
                  admin_entity_users(entity_type, :all, op, group_id: group_id, user_id: user_id, data: user)
                end
              end
            else
              # local group local_users: list/show/modify/delete (via data/local_groups/{id}/local_users)
              LOCAL_GROUP_USERS_OPS.each do |op|
                define_action_method([:admin, entity_type, :local, :users, op]) do |group_id:, user_id: nil, user: nil, **|
                  send(
                    :"entity_#{op}",
                    api:    @api_shares_admin,
                    entity: "data/local_groups/#{group_id}/local_users",
                    id:     user_id,
                    data:   user
                  )
                end
              end
            end
          end

          # ldap: add
          define_action_method([:admin, entity_type, :ldap, :add]) do |**kwargs|
            path = admin_entity_path(entity_type, :ldap)
            bulk_result(kwargs.fetch(entity_type), command: :add, id_result: entity_type.to_s) do |entity_name|
              @api_shares_admin.create(path, {entity_type => entity_name})
            end
          end

          # saml: import
          define_action_method([:admin, entity_type, :saml, :import]) do |**kwargs|
            path = admin_entity_path(entity_type, :saml)
            bulk_result(kwargs.fetch(entity_type), command: :import) do |entity_parameters|
              entity_parameters = entity_parameters.transform_keys { |k| k.gsub(/\s+/, '_').downcase }
              Aspera.assert_type(entity_parameters, Hash, type: Cli::BadArgument) { 'SAML import entry' }
              SAML_IMPORT_MANDATORY.each { |p| raise Cli::BadArgument, "SAML import entry: missing mandatory field: #{p}" if entity_parameters[p].nil? }
              entity_parameters.each_key do |p|
                Aspera.assert_values(p, SAML_IMPORT_ALLOWED, type: Cli::BadArgument) { 'SAML field' }
              end
              @api_shares_admin.create("#{path}/import", entity_parameters)
            end
          end

          # search: list + show + (groups) members — cross-directory endpoints under /api/v1/users|groups
          # URNs contain ':' and '=' and must be percent-encoded in the URL path segment.
          entity_plural = entity_type.eql?(:user) ? 'users' : 'groups'
          define_action_method(%i[admin].push(entity_type, :search, :show)) do |**kwargs|
            urn = URI.encode_www_form_component(kwargs[:"#{entity_type}_urn"])
            Cli::Result::SingleObject.new(@api_shares_admin.read("#{entity_plural}/#{urn}"))
          end
          next unless entity_type.eql?(:group)
          define_action_method(%i[admin group search members]) do |group_urn:, **|
            encoded = URI.encode_www_form_component(group_urn)
            entity_list(api: @api_shares_admin, entity: "groups/#{encoded}/members", items_key: 'members')
          end
        end

        # admin > directory > show / users / groups
        # directory_id is a URN — must be percent-encoded in the URL path segment.
        define_action_method(%i[admin directory show]) do |directory_id:, **|
          enc = URI.encode_www_form_component(directory_id)
          Cli::Result::SingleObject.new(@api_shares_admin.read("directories/#{enc}"))
        end

        define_action_method(%i[admin directory users]) do |directory_id:, **|
          enc = URI.encode_www_form_component(directory_id)
          entity_list(api: @api_shares_admin, entity: "directories/#{enc}/users", items_key: 'members')
        end

        define_action_method(%i[admin directory groups]) do |directory_id:, **|
          enc = URI.encode_www_form_component(directory_id)
          entity_list(api: @api_shares_admin, entity: "directories/#{enc}/groups", items_key: 'members')
        end

        # admin > authenticate
        define_action_method(%i[admin authenticate]) do |credentials:, **|
          Cli::Result::SingleObject.new(@api_shares_admin.create('authenticate', credentials))
        end

        # share > event > create
        define_action_method(%i[share event create]) do |share_id:, event:, **|
          basic_auth_api(ADMIN_API_PATH).create("shares/#{share_id}/events", event)
          Cli::Result::Status.new('event created')
        end
      end
    end
  end
end
