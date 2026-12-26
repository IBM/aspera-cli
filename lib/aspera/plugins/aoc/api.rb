# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative '../../assert'
require_relative '../../rest'
require_relative '../../hash_ext'
require_relative '../../ascp/data_repository'
require_relative '../../transfer/spec'
require_relative '../node/api'
require_relative '../../rest/list'
require_relative '../../oauth/client/boot'
require_relative '../../oauth/client/jwt'
require_relative '../../oauth/client/url_json'
require_relative '../../oauth/client/web'
require_relative '../../rainbow'
require 'base64'
using Rainbow

module Aspera
  module Plugins
    module Aoc
      # Aspera on Cloud API client
      class Api < Rest::Client
        include Rest::List

        module AppType
          FILES = 'files'
          PACKAGES = 'packages'
        end

        class AppInfo
          # @return [Aspera::Plugins::Aoc::Api] Rest Api object
          attr_reader :api
          # @return [Hash, nil] Package information, `"files"` or `"packages"`
          attr_reader :package
          # @return [Hash] Result of GET /nodes/:id
          attr_reader :node_info
          # @return [String] Workspace id
          attr_reader :workspace_id
          # @return [String] Workspace name
          attr_reader :workspace_name
          # @return [String, nil] "Share as" link name
          attr_accessor :opt_link_name

          # @param api [Aoc::Api] Rest Api object
          # @param package [Hash,nil] package information or nil
          # @param node_info [Hash] Result of GET /nodes/:id
          # @param workspace_id   [String]     Workspace identifier
          # @param workspace_name [String]     Workspace name
          def initialize(api, package, node_info, workspace_id, workspace_name)
            @api = api
            @package = package
            @node_info = node_info
            @workspace_id = workspace_id
            @workspace_name = workspace_name
            @opt_link_name = nil
          end

          # @return ["files", "packages"] Type of application
          def app
            package.nil? ? AppType::FILES : AppType::PACKAGES
          end

          # Host of the transfers of the node, when not that of its URL: "Transfer endpoint" of the node in AoC.
          # It receives the token of the transfers, see Api#check_token_receiver.
          # @param secret [String, nil] Secret of the access key in the token (Basic authentication), `nil` for a bearer token
          # @return [String, nil] Host of the transfer endpoint, `nil` if not set (host of the node URL)
          # @raise [BadArgument] See Api#check_token_receiver
          def transfer_host(secret:)
            host = @node_info['transfer_url'].to_s
            return if host.empty?
            @api.check_token_receiver(node_info: @node_info, secret: secret, receiver: host, hint: "set ts.remote_host=#{host} in the preset of the node")
            host
          end
        end
        PRODUCT_NAME = 'Aspera on Cloud'
        # `''` Use default workspace if it is set, else none
        DEFAULT_WORKSPACE = ''
        # Production domain of AoC
        SAAS_DOMAIN_PROD = 'ibmaspera.com'
        # To avoid infinite loop in pub link redirection
        MAX_AOC_URL_REDIRECT = 10
        CLIENT_ID_PREFIX = 'aspera.'
        # Well-known AoC global client apps
        GLOBAL_CLIENT_APPS = Ascp::DataRepository::ELEMENTS.select { |i| i.to_s.start_with?(CLIENT_ID_PREFIX) }.freeze
        # cookie prefix so that console can decode identity
        COOKIE_PREFIX_CONSOLE_AOC = 'aspera.aoc'
        # path in URL of public links (warning if not in list)
        PUBLIC_LINK_PATHS = %w[/packages/public/receive /packages/public/send /files/public /public/files /public/files/ /public/package /public/send /public/send/package].freeze
        JWT_AUDIENCE = 'https://api.asperafiles.com/api/v1/oauth2/token'
        OAUTH_API_SUBPATH = 'api/v1/oauth2'
        # minimum fields for user info if retrieval fails
        USER_INFO_FIELDS_MIN = %w[name email id default_workspace_id organization_id].freeze
        # types of events for shared folder creation
        # Node events: permission.created permission.modified permission.deleted
        PERMISSIONS_CREATED = ['permission.created'].freeze
        # Special user identifier when creating workspace shared folders
        ID_AK_ADMIN = 'ASPERA_ACCESS_KEY_ADMIN'
        HEADER_X_TOTAL_COUNT = 'X-Total-Count'

        private_constant :MAX_AOC_URL_REDIRECT,
          :CLIENT_ID_PREFIX,
          :GLOBAL_CLIENT_APPS,
          :COOKIE_PREFIX_CONSOLE_AOC,
          :PUBLIC_LINK_PATHS,
          :JWT_AUDIENCE,
          :OAUTH_API_SUBPATH,
          :USER_INFO_FIELDS_MIN,
          :PERMISSIONS_CREATED,
          :ID_AK_ADMIN,
          :HEADER_X_TOTAL_COUNT

        # Various API scopes supported
        module Scope
          SELF = 'self'
          # Scope `user:all`
          USER = 'user:all'
          # Scope `admin:all`
          ADMIN = 'admin:all'
          ADMIN_USER = 'admin-user:all'
          ADMIN_USER_USER = "#{ADMIN_USER}+#{USER}".freeze
        end
        API_V1 = 'api/v1'

        # class static methods
        class << self
          # strings /Applications/Aspera\ Drive.app/Contents/MacOS/AsperaDrive|grep -E '.{100}==$'|base64 --decode
          def get_client_info(client_name = nil)
            client_key = client_name.nil? ? GLOBAL_CLIENT_APPS.first : client_name.to_sym
            return client_key, Ascp::DataRepository.instance.item(client_key)
          end

          # Base API url depends on domain, which could be "qa.xxx" or self-managed domain
          # @param api_domain [String] the AoC domain (e.g. "ibmaspera.com" (SAAS_DOMAIN_PROD) or a self-managed domain)
          # @return [String] the base URL for the AoC API
          def api_base_url(api_domain)
            return "https://api.#{api_domain}"
          end

          # split host of URL into organization and domain
          def split_org_domain(uri)
            Aspera.assert_type(uri, URI)
            Aspera.assert(!uri.host.nil?) { "No host found in URL. Please check URL format: https://myorg.#{SAAS_DOMAIN_PROD}" }
            parts = uri.host.split('.', 2)
            Aspera.assert(parts.length == 2) { "expecting a public FQDN for #{PRODUCT_NAME}" }
            parts[0] = nil if parts[0].eql?('api')
            return %i{organization domain}.zip(parts).to_h
          end

          def saas_url?(url)
            URI.parse(url).host&.end_with?(".#{SAAS_DOMAIN_PROD}")
          rescue URI::InvalidURIError
            false
          end

          # @param host_or_url [String, nil] Host (e.g. transfer endpoint of a node), or URL (e.g. of a node)
          # @return [String] Host, empty if none
          def host_of(host_or_url)
            host_or_url = host_or_url.to_s
            host_or_url.include?('://') ? URI.parse(host_or_url).host.to_s : host_or_url
          end

          # Get information from link
          # @param url [String] URL of AoC public link
          # @return [Hash{Symbol => String, Hash}] Information about public link, or nil if not a public link
          def link_info(url)
            final_uri = Rest::Client.new(base_url: url, redirect_max: MAX_AOC_URL_REDIRECT).call(operation: 'GET', ret: :resp).uri
            Log.dump(:final_uri, final_uri, level: :trace1)
            org_domain = split_org_domain(final_uri)
            if (m = final_uri.path.match(%r{/oauth2/([^/]+)/login$}))
              org_domain[:organization] = m[1] if org_domain[:organization].nil?
            else
              Log.log.debug { "path=#{final_uri.path} does not end with /login" }
            end
            Aspera.assert(!final_uri.query.nil?, 'AoC shall redirect to login page with a query', type: Error)
            query = Rest.query_to_h(final_uri.query)
            Log.dump(:query, query, level: :trace1)
            # is that a public link ?
            if query.key?('token')
              Log.log.warn { "Unknown pub link path: #{final_uri.path}" } unless PUBLIC_LINK_PATHS.include?(final_uri.path)
              # ok we get it !
              return {
                instance_domain: org_domain[:domain],
                url:             "https://#{final_uri.host}",
                token:           query['token']
              }
            end
            if query.key?('state')
              # can be a private link
              state_uri = URI.parse(query['state'])
              if state_uri.query && query['redirect_uri']
                decoded_state = Rest.query_to_h(state_uri.query)
                if decoded_state.key?('short_link_url')
                  if (m = state_uri.path.match(%r{/files/workspaces/([0-9]+)/all/([0-9]+):([0-9]+)}))
                    redirect_uri = URI.parse(query['redirect_uri'])
                    org_domain = split_org_domain(redirect_uri)
                    return {
                      instance_domain: org_domain[:domain],
                      organization:    org_domain[:organization],
                      url:             "https://#{redirect_uri.host}",
                      private_link:    {
                        workspace_id: m[1],
                        node_id:      m[2],
                        file_id:      m[3]
                      }
                    }
                  end
                end
              end
            end
            Log.dump(:org_domain, org_domain)
            return {
              instance_domain: org_domain[:domain],
              organization:    org_domain[:organization]
            }
          end

          # Call `block` with same query using paging and response information.
          # Block must return a 2 element `Array` with data and http response
          # @param query    [Hash] Additional query parameters
          # @return [Hash] Items and total number of items
          # @option return [Array<Hash>] :items The list of items
          # @option return [Integer] :total The total number of items
          def call_paging(query: {})
            Aspera.assert_type(query, Hash) { 'query' }
            Aspera.assert(block_given?, 'block required for call_paging')
            # set default large page if user does not specify own parameters. AoC Caps to 1000 anyway
            query['per_page'] = 1000 unless query.key?('per_page')
            max_items = query.delete(Rest::List::MAX_ITEMS)
            max_pages = query.delete(Rest::List::MAX_PAGES)
            item_list = []
            total_count = nil
            current_page = query['page']
            current_page = 1 if current_page.nil?
            page_count = 0
            loop do
              new_query = query.clone
              new_query['page'] = current_page
              result_data, result_http = yield(new_query)
              Aspera.assert(result_http, 'expected HTTP result from paging block')
              total_count = result_http[HEADER_X_TOTAL_COUNT]&.to_i
              page_count += 1
              current_page += 1
              add_items = result_data
              break if add_items.nil?
              break if add_items.empty?
              # append new items to full list
              item_list += add_items
              break if !max_items.nil? && item_list.count >= max_items
              break if !max_pages.nil? && page_count >= max_pages
              break if total_count&.<=(item_list.count)
              Rest::Parameters.instance.spinner_cb.call("#{item_list.count} / #{total_count}") unless total_count.eql?(item_list.count.to_s)
            end
            Rest::Parameters.instance.spinner_cb.call(action: :success)
            item_list = item_list[0..max_items - 1] if !max_items.nil? && item_list.count > max_items
            return {items: item_list, total: total_count}
          end

          # @param id [String] Identifier or workspace
          # @return [Hash] suitable for permission filtering
          def workspace_access(id)
            {
              'access_type' => 'user',
              'access_id'   => "#{ID_AK_ADMIN}_WS_#{id}"
            }
          end

          # @param permission [Hash] Shared folder information
          # @return [Boolean] `true` if internal access
          def workspace_access?(permission)
            permission['access_id'].start_with?("#{ID_AK_ADMIN}_WS_")
          end

          # Expand access levels to full list of levels.
          # @param levels [nil, String, Array] Access levels
          # @return [Array] Expanded access levels
          def expand_access_levels(levels)
            case levels
            when nil, 'edit' then Node::Api::ACCESS_LEVELS
            when 'preview' then %w[list preview]
            when 'download' then %w[list preview read]
            when 'upload' then %w[mkdir write]
            when Array
              Aspera.assert_array_all(levels, String) { 'access_levels' }
              levels.each { |level| Aspera.assert_values(level, Node::Api::ACCESS_LEVELS) { 'access_level' } }
              levels
            else Aspera.error_unexpected_value(levels) { "access_levels must be a list of #{Node::Api::ACCESS_LEVELS.join(', ')} or one of edit, preview, download, upload" }
            end
          end
        end

        attr_reader :private_link
        attr_accessor :ws_ids

        # By default: no workspace
        def initialize(
          scope: nil,
          subpath: API_V1,
          secret_finder: nil,
          # parameters below: OAuth::AUTH_OPTIONS
          url:,
          auth:,
          client_id: nil,
          client_secret: nil,
          redirect_uri: nil,
          private_key: nil,
          passphrase: nil,
          username: nil,
          password: nil
        )
          # Test here because link may set url
          Aspera.assert(url, 'Missing mandatory option: url', type: ParameterError)
          # analyze type of url
          url_info = self.class.link_info(url)
          Log.dump(:url_info, url_info)
          @private_link = url_info[:private_link]
          Aspera.assert(auth, 'Missing mandatory option: auth', type: ParameterError) unless url_info.key?(:token)
          # this is the base API url
          api_url_base = self.class.api_base_url(url_info[:instance_domain])
          Aspera.assert(scope, 'Missing mandatory option: scope', type: ParameterError) unless auth.eql?(:none)
          # default values for client id
          global_client = client_id.nil?
          client_id, client_secret = self.class.get_client_info if global_client
          # access key secrets are provided out of band to get node api access
          # maps access key (String) to its associated secret (String)
          @secret_finder = secret_finder
          @cache_user_info = nil
          @cache_url_token_info = nil
          # @type [Hash]
          @workspace_info = nil
          # Used only for init: provided by user
          @ws_ids = {id: nil, name: nil}
          @home_info = nil
          base_args = {
            base_url: "#{api_url_base}/#{subpath}",
            auth:     {
              type:         :oauth2,
              grant_method: url_info.key?(:token) ? :url_json : auth,
              base_url:     "#{api_url_base}/#{OAUTH_API_SUBPATH}/#{url_info[:organization]}",
              params:       {
                client_id:     client_id,
                client_secret: client_secret,
                scope:         scope
              }
            }
          }
          # shortcut alias
          auth_params = base_args[:auth]
          # fill other auth parameters based on OAuth method
          case auth_params[:grant_method]
          when :web
            # AoC accepts only the redirect URIs registered in the API client: the global client has none for loopback
            Aspera.assert(!global_client, 'auth=web requires an API client of the organization: set options client_id and client_secret (the global client supports only auth=jwt)', type: ParameterError)
            Aspera.assert(redirect_uri, 'Missing mandatory option: redirect_uri', type: ParameterError)
            auth_params[:redirect_uri] = redirect_uri
          when :jwt
            Aspera.assert(private_key, 'Missing mandatory option: private_key', type: ParameterError)
            Aspera.assert(username, 'Missing mandatory option: username', type: ParameterError)
            auth_params[:private_key_obj] = OpenSSL::PKey::RSA.new(private_key, passphrase)
            auth_params[:payload] = {
              iss: client_id, # issuer
              sub: username, # subject
              aud: JWT_AUDIENCE
            }
            # add jwt payload for global client id
            auth_params[:payload][:org] = url_info[:organization] if GLOBAL_CLIENT_APPS.include?(client_id)
            auth_params[:cache_ids] = [url_info[:organization]]
          when :url_json
            auth_params[:url] = {grant_type: 'url_token'} # Query arguments
            auth_params[:json] = {url_token: url_info[:token]} # JSON body
            # password protection of link
            auth_params[:json][:password] = password unless password.nil?
            # basic auth required for /token
            auth_params[:auth] = {type: :basic, username: client_id, password: client_secret}
          when :boot
            # cookie is optional: if absent, existing cache is used
            auth_params[:cookie] = password unless password.nil?
            auth_params[:username] = username unless username.nil?
          when :none
            auth_params.clear
            auth_params[:type] = :none
          else Aspera.error_unexpected_value(auth_params[:grant_method]) { 'auth, use one of: web, jwt, boot' }
          end
          super(**base_args)
        end

        # Read using the query and paging
        # @param subpath [String] Entity path
        # @param query [nil, Hash] Additional query
        # @return [Hash] {items: , total: }
        def read_with_paging(subpath, query = nil)
          return self.class.call_paging(query: query) do |paged_query|
            read(subpath, query: paged_query, ret: :both)
          end
        end

        # @param expected [Array<String>] Link types
        def assert_public_link_types(expected)
          Aspera.assert_values(public_link['purpose'], expected) { 'public link type' }
        end

        def additional_persistence_ids
          return [current_user_info['id']] if public_link.nil?
          return [] # TODO : public_link['id'] ?
        end

        # Cached public link information
        # @return [Hash, nil] token info if public link or nil
        def public_link
          return unless auth_params[:grant_method].eql?(:url_json)
          return @cache_url_token_info unless @cache_url_token_info.nil?
          # TODO: can there be several in list ?
          @cache_url_token_info = read('url_tokens').first
          return @cache_url_token_info
        end

        # Cached user information
        def current_user_info(exception: false)
          return @cache_user_info unless @cache_user_info.nil?
          # get our user's default information
          @cache_user_info =
            begin
              read('self')
            rescue Aspera::Rest::CallError => e
              raise if exception || e.message.include?('invalid_grant')
              Log.log.debug { "Ignoring error: (#{e.class}) #{e}" }
              {}
            end
          USER_INFO_FIELDS_MIN.each { |f| @cache_user_info[f] = nil if @cache_user_info[f].nil? }
          return @cache_user_info
        end

        def default_workspace?
          @ws_ids[:name].eql?(DEFAULT_WORKSPACE)
        end

        # Cached workspace information.
        # Always with `:name`.
        # If no workspace, then no `:id`
        # @return [Hash{Symbol=>String}] Workspace info.
        def workspace_info
          return @workspace_info unless @workspace_info.nil?
          if !public_link.nil?
            Log.log.debug('Using workspace of public link')
            @ws_ids[:id] = public_link['data']['workspace_id']
          elsif !private_link.nil?
            Log.log.debug('Using workspace of private link')
            @ws_ids[:id] = private_link[:workspace_id]
          elsif @ws_ids[:id]
            Log.log.debug("Using workspace id: #{@ws_ids[:id]}")
          elsif default_workspace?
            if current_user_info['default_workspace_id'].nil?
              @ws_ids[:name] = nil
              Log.log.warn('No default workspace')
            else
              Log.log.debug('Using default workspace'.green)
              @ws_ids[:id] = current_user_info['default_workspace_id']
            end
          elsif !@ws_ids[:name].nil?
            @workspace_info = lookup_with_q('workspaces', value: @ws_ids[:name])
          end
          @workspace_info = read("workspaces/#{@ws_ids[:id]}") unless @ws_ids[:id].nil?
          @workspace_info ||= {name: 'Shared (no workspace)'}
          @workspace_info = @workspace_info.slice('name', 'id', 'home_node_id', 'home_file_id').symbolize_keys
          Log.dump(:workspace_info, @workspace_info)
          @workspace_info
        end

        # Cached Home information for current user in Files app
        def home
          return @home_info unless @home_info.nil?
          @home_info =
            if !public_link.nil?
              assert_public_link_types(['view_shared_file'])
              {
                node_id: public_link['data']['node_id'],
                file_id: public_link['data']['file_id']
              }
            elsif !private_link.nil?
              {
                node_id: private_link[:node_id],
                file_id: private_link[:file_id]
              }
            elsif workspace_info[:home_node_id] && workspace_info[:home_file_id]
              {
                node_id: workspace_info[:home_node_id],
                file_id: workspace_info[:home_file_id]
              }
            else
              # not part of any workspace, but has some folder shared
              user_info = current_user_info(exception: true) rescue {'read_only_home_node_id' => nil, 'read_only_home_file_id' => nil}
              {
                node_id: user_info['read_only_home_node_id'],
                file_id: user_info['read_only_home_file_id']
              }
            end
          Aspera.assert(!@home_info[:node_id].to_s.empty?, "Cannot get user's home node id, check your default workspace or specify one", type: ParameterError)
          Log.dump(:context, @home_info)
          @home_info
        end

        # Return a Node API for given node id, in a given context (files, packages), for the given scope.
        # @param node_id        [String] identifier of node in AoC
        # @param workspace_id   [String,nil] workspace identifier
        # @param workspace_name [String,nil] workspace name
        # @param scope          [String,nil] e.g. Plugins::Node::Api::Scope::USER, or Plugins::Node::Api::Scope::ADMIN, or nil (requires secret)
        # @param package_info   [Hash,nil] created package information
        # @return [Node] a node API for access key
        def node_api_from(node_id:, workspace_id: nil, workspace_name: nil, scope: Node::Api::Scope::USER, package_info: nil)
          Aspera.assert_type(node_id, String)
          node_info = read("nodes/#{node_id}")
          workspace_name = read("workspaces/#{workspace_id}")['name'] if workspace_name.nil? && !workspace_id.nil?
          app_info = AppInfo.new(self, package_info, node_info, workspace_id, workspace_name)
          node_params = {base_url: node_info['url']}
          ak_secret = @secret_finder&.lookup(url: node_info['url'], username: node_info['access_key'])
          # If secret is available, or no scope, use basic auth
          if scope.nil? || ak_secret
            Aspera.assert(ak_secret, type: ParameterError) { "Secret not found for access key #{node_info['access_key']}@#{node_info['url']}" }
            node_params[:auth] = {
              type:     :basic,
              username: node_info['access_key'],
              password: ak_secret
            }
          else
            # OAuth bearer token
            # copy nested params, so that auth params of this API are not modified
            node_params[:auth] = auth_params.merge(params: auth_params[:params]&.dup || {})
            node_params[:auth][:params][:scope] = Node::Api::Scope.join(access_key: node_info['access_key'], scope: scope)
            node_params[:auth][:params][:owner_access] = true if scope.eql?(Node::Api::Scope::ADMIN)
            # Special header required for bearer token only
            node_params[:headers] = {Node::Api::HEADER_X_ASPERA_ACCESS_KEY => node_info['access_key']}
          end
          node_params[:app_info] = app_info
          return Node::Api.new(**node_params)
        end

        # With Basic authentication, the token of the transfers of a node holds the secret of its access key.
        # At levels `medium` and `high`, a secret of the configuration goes to the URL of the node, checked when the secret is found (see #node_api_from),
        # and to the same host, and not to another host given by AoC (which an admin client can change), unless that host is in the configuration.
        # @param node_info [Hash]        Node of AoC (`GET /nodes/:id`)
        # @param secret    [String, nil] Secret of the access key in the token, `nil` for a bearer token (not checked)
        # @param receiver  [String]      Host or URL that receives the token, e.g. the transfer endpoint of the node
        # @param hint      [String]      For the error message: how to send the token to that host
        # @raise [BadArgument] If, at level `medium` or `high`, the token has a secret of the configuration and the host is not in the configuration
        def check_token_receiver(node_info:, secret:, receiver:, hint: 'use nodes whose URLs are in the configuration')
          return if secret.nil? || @secret_finder.nil? || self.class.host_of(receiver).casecmp?(self.class.host_of(node_info['url']))
          @secret_finder.check_sent_to(
            secret: secret,
            host:   receiver,
            what:   "token of the transfers of node #{node_info['name']} (Basic authentication with access key #{node_info['access_key']}) to #{receiver}",
            hint:   hint
          )
        end

        # Check metadata: remove when validation is done server side
        def validate_metadata(pkg_data)
          # validate only for shared inboxes
          return unless pkg_data['recipients'].is_a?(Array) &&
            pkg_data['recipients'].first.is_a?(Hash) &&
            pkg_data['recipients'].first.key?('type') &&
            pkg_data['recipients'].first['type'].eql?('dropbox')
          meta_schema = read("dropboxes/#{pkg_data['recipients'].first['id']}")['metadata_schema']
          if meta_schema.nil? || meta_schema.empty?
            Log.log.debug('no metadata in shared inbox')
            return
          end
          Aspera.assert(pkg_data.key?('metadata')) { "package requires metadata: #{meta_schema}" }
          pkg_meta = pkg_data['metadata']
          Aspera.assert_type(pkg_meta, Array) { 'metadata' }
          Log.dump(:metadata, pkg_meta)
          pkg_meta.each do |field|
            Aspera.assert_type(field, Hash) { 'metadata field' }
            Aspera.assert(field.key?('name'), 'metadata field must have name')
            Aspera.assert(field.key?('values'), 'metadata field must have values')
            Aspera.assert_type(field['values'], Array) { 'metadata field values' }
            Aspera.assert(meta_schema.any? { |i| i['name'].eql?(field['name']) }) { "unknown metadata field: #{field['name']}" }
          end
          meta_schema.each do |field|
            provided = pkg_meta.select { |i| i['name'].eql?(field['name']) }
            Aspera.assert(provided.count <= 1, type: ParameterError) { "only one field with name #{field['name']} allowed" }
            Aspera.assert(!provided.empty?, type: ParameterError) { "missing mandatory field: #{field['name']}" } if field['required']
          end
        end

        # Normalize package creation recipient lists as expected by AoC API
        # AoC expects {type: , id: }, but ascli allows providing either the native values or just a name
        # in that case, the name is resolved and replaced with {type: , id: }
        # @param package_data    [Hash]   The whole package creation payload
        # @param rcpt_lst_field  [String] The field in structure, i.e. recipients or bcc_recipients
        # @param new_user_option [Hash]   Additional fields for contact creation
        # @return [nil] `package_data` is modified in place
        def resolve_package_recipients(package_data, rcpt_lst_field, new_user_option)
          return unless package_data.key?(rcpt_lst_field)
          Aspera.assert_type(package_data[rcpt_lst_field], Array) { rcpt_lst_field }
          new_user_option = {'package_contact' => true} if new_user_option.nil?
          Aspera.assert_type(new_user_option, Hash) { 'new_user_option' }
          ws_id = package_data['workspace_id']
          # list with resolved elements
          resolved_list = []
          package_data[rcpt_lst_field].each do |short_recipient_info|
            case short_recipient_info
            when Hash # native API information, check keys
              Aspera.assert(short_recipient_info.keys.sort.eql?(%w[id type])) { "#{rcpt_lst_field} element shall have fields: id and type" }
            when String # CLI helper: need to resolve provided name to type/id
              # email: user, else dropbox
              entity_type = short_recipient_info.include?('@') ? 'contacts' : 'dropboxes'
              begin
                full_recipient_info = lookup_with_q(entity_type, value: short_recipient_info, query: {'workspace_id' => ws_id})
              rescue EntityNotFound
                # dropboxes cannot be created on the fly
                Aspera.assert_values(entity_type, %w[contacts], type: EntityNotFound) { "No such shared inbox in workspace #{ws_id}" }
                # unknown user: create it as external user
                full_recipient_info = create('contacts', {
                  'current_workspace_id' => ws_id,
                  'email'                => short_recipient_info
                }.merge(new_user_option))
              end
              short_recipient_info = if entity_type.eql?('dropboxes')
                {'id' => full_recipient_info['id'], 'type' => 'dropbox'}
              else
                {'id' => full_recipient_info['source_id'], 'type' => full_recipient_info['source_type']}
              end
            else Aspera.error_unexpected_value(short_recipient_info.class.name) { "#{rcpt_lst_field} item must be a String (email, shared inbox) or Hash (id,type)" }
            end
            # add original or resolved recipient info
            resolved_list.push(short_recipient_info)
          end
          # replace with resolved elements
          package_data[rcpt_lst_field] = resolved_list
          return
        end

        # CLI allows simplified format for metadata: transform if necessary for API
        def update_package_metadata_for_api(pkg_data)
          case pkg_data['metadata']
          when Array, NilClass # no action
          when Hash
            api_meta = pkg_data['metadata'].map do |k, v|
              {
                # 'input_type' => 'single-dropdown',
                'name'   => k,
                'values' => v.is_a?(Array) ? v : [v]
              }
            end
            pkg_data['metadata'] = api_meta
          else raise ParameterError, "metadata: must be a Hash or an Array, not #{pkg_data['metadata'].class}"
          end
          return
        end

        # create a package
        # @param package_data [Hash] package creation (with extensions...)
        # @param validate_meta [TrueClass,FalseClass] true to validate parameters locally
        # @param new_user_option [Hash,NilClass] options if an unknown user is specified
        # @return [Array] transfer spec, node api and package information
        def create_package_simple(package_data, validate_meta, new_user_option)
          update_package_metadata_for_api(package_data)
          # list of files to include in package, optional
          # package_data['file_names']||=[..list of filenames to transfer...]

          # lookup users
          resolve_package_recipients(package_data, 'recipients', new_user_option)
          resolve_package_recipients(package_data, 'bcc_recipients', new_user_option)

          validate_metadata(package_data) if validate_meta

          # tell AoC what to expect in package: 1 transfer (can also be done after transfer)
          # TODO: if multi session was used we should probably tell
          # also, currently no "multi-source" , i.e. only from client-side files, unless "node" agent is used
          # `single_source` is required to allow web UI to ask for CSEAR password on download, see API doc
          package_data.merge!({
            'single_source'      => true,
            'sent'               => true,
            'transfers_expected' => 1
          })

          #  create a new package container
          created_package = create('packages', package_data)

          package_node_api = node_api_from(
            node_id: created_package['node_id'],
            workspace_id: created_package['workspace_id'],
            package_info: created_package
          )

          return {
            spec: package_node_api.transfer_spec_gen4(created_package['contents_file_id'], Aspera::Transfer::Spec::DIRECTION_SEND),
            node: package_node_api,
            info: created_package
          }
        end

        # Add transfer spec
        # callback in Node (transfer_spec_gen4)
        def add_ts_tags(transfer_spec:, app_info:)
          # translate transfer direction to upload/download
          transfer_type = Aspera::Transfer::Spec.direction_to_transfer_type(transfer_spec['direction'])
          # Analytics tags
          ################
          transfer_spec.deep_merge!({
            'tags' => {
              Aspera::Transfer::Spec::TAG_RESERVED => {
                'app'      => app_info.app,
                'usage_id' => "aspera.files.workspace.#{app_info.workspace_id}", # activity tracking
                'files'    => {
                  'node_id'               => app_info.node_info['id'],
                  'files_transfer_action' => "#{transfer_type}_#{app_info.app.gsub(/s$/, '')}",
                  'workspace_name'        => app_info.workspace_name, # activity tracking
                  'workspace_id'          => app_info.workspace_id
                }
              }
            }
          })
          # Console cookie
          ################
          # we are sure that fields are not nil
          cookie_elements = [app_info.app, current_user_info['name'] || 'public link', current_user_info['email'] || 'none'].map { |e| Base64.strict_encode64(e) }
          cookie_elements.unshift(COOKIE_PREFIX_CONSOLE_AOC)
          transfer_spec['cookie'] = cookie_elements.join(':')
          # Application tags
          ##################
          case app_info.app
          when AppType::FILES
            file_id = transfer_spec['tags'][Aspera::Transfer::Spec::TAG_RESERVED]['node']['file_id']
            transfer_spec.deep_merge!({
              'tags' => {
                Aspera::Transfer::Spec::TAG_RESERVED => {
                  'files' => {
                    'parentCwd' => "#{app_info.node_info['id']}:#{file_id}"
                  }
                }
              }
            }) unless transfer_spec.key?('remote_access_key')
          when AppType::PACKAGES
            transfer_spec.deep_merge!({
              'tags' => {
                Aspera::Transfer::Spec::TAG_RESERVED => {
                  'files' => {
                    'package_id'        => app_info.package['id'],
                    'package_name'      => app_info.package['name'],
                    'package_operation' => transfer_type
                  }
                }
              }
            })
          end
        end

        # Callback from Plugins::Node
        # add application specific tags to permissions creation
        # @param perm_data [Hash] parameters for creating permissions
        # @param app_info [AppInfo] application information
        def permissions_set_create_params(perm_data:, app_info:)
          defaults = {
            'tags' => {
              Aspera::Transfer::Spec::TAG_RESERVED => {
                'files' => {
                  'workspace' => {
                    'id'                => app_info.workspace_id,
                    'workspace_name'    => app_info.workspace_name,
                    'user_name'         => current_user_info['name'],
                    'shared_by_user_id' => current_user_info['id'],
                    'shared_by_name'    => current_user_info['name'],
                    'shared_by_email'   => current_user_info['email'],
                    'access_key'        => app_info.node_info['access_key'],
                    'node'              => app_info.node_info['name']
                  }
                }
              }
            }
          }
          perm_data.deep_merge!(defaults)
          tag_workspace = perm_data['tags'][Aspera::Transfer::Spec::TAG_RESERVED]['files']['workspace']
          shared_with = perm_data.delete('with')
          case shared_with
          when NilClass
          when ''
            # workspace shared folder
            perm_data.merge!(self.class.workspace_access(app_info.workspace_id))
            tag_workspace['shared_with_name'] = perm_data['access_id']
          else
            entity_info = lookup_with_q('contacts', value: shared_with, query: {'current_workspace_id' => app_info.workspace_id})
            perm_data['access_type'] = entity_info['source_type']
            perm_data['access_id'] = entity_info['source_id']
            tag_workspace['shared_with_name'] = entity_info['email'] # TODO: check that ???
          end
          if perm_data.key?('as')
            tag_workspace['share_as'] = perm_data['as']
            perm_data.delete('as')
          end
          # optional
          app_info.opt_link_name = perm_data.delete('link_name')
        end

        # Callback from Plugins::Node
        # send shared folder event to AoC
        # @param event_data [Hash] response from permission creation
        # @param app_info [AppInfo] hash with app info
        # @param types [Array] event types
        def permissions_send_event(event_data:, app_info:, types: PERMISSIONS_CREATED)
          Aspera.assert_type(types, Array)
          Aspera.assert(!types.empty?, 'types must not be empty')
          event_creation = {
            'types'        => types,
            'node_id'      => app_info.node_info['id'],
            'workspace_id' => app_info.workspace_id,
            'data'         => event_data
          }
          # (optional). The name of the folder to be displayed to the destination user.
          # Use it if its value is different from the "share_as" field.
          event_creation['link_name'] = app_info.opt_link_name unless app_info.opt_link_name.nil?
          create('events', event_creation, query: {admin: true})
        end
      end
    end
  end
end
