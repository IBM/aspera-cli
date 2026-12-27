# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../../schema/registry'
require_relative '../../../cli/result'
require_relative '../../../cli/formatter'
require_relative '../../../cli/error'
require_relative '../../../assert'
require_relative '../api'
require_relative '../../../cli/plugins/base'
require_relative '../../../hash_ext'
using Aspera::HashExt

module Aspera
  module Plugins
    module Aoc
      class Commands < Cli::Plugins::Base
        # Commands `short_link` of AoC, on a shared folder (`files`) or a shared inbox (`packages shared_inboxes`)
        module ShortLinks
          # Purpose of a short link, by link type (the purpose of its URL token depends on the shared resource)
          SHORT_LINK_PURPOSES = {public: 'token_auth_redirection', private: 'shared_folder_auth_link'}.freeze
          # Query parameters of short link list
          SHORT_LINK_QUERY_SCHEMA = Schema::Registry.query_params(AOC_SCHEMA, 'short_links')
          private_constant :SHORT_LINK_PURPOSES, :SHORT_LINK_QUERY_SCHEMA

          class << self
            def included(base) = base.extend(ClassMethods)
          end

          # Methods of the class that includes this module: declaration of the commands
          module ClassMethods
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
                  arguments: [{name: :short_link_id, description: 'Short link identifier', type: :identifier}, short_link_argument('short_links/{id}.put')],
                  action: ->(short_link: {}, **ctx) { short_link_modify(short_link, **short_link_fetch_list(**ctx), **ctx) }
                )
                command(
                  :list, description: operation_description(:list, 'short link'), query_schema: SHORT_LINK_QUERY_SCHEMA,
                  action: ->(**ctx) { short_link_list(**short_link_fetch_list(**ctx)) }
                )
                command(
                  :show, description: operation_description(:show, 'short link'),
                  arguments: [{name: :short_link_id, description: 'Short link identifier', type: :identifier}],
                  action: ->(**ctx) { short_link_show(**short_link_fetch_list(**ctx), **ctx) }
                )
                command(
                  :delete, description: operation_description(:delete, 'short link'),
                  arguments: [{name: :short_link_id, description: 'Short link identifier', type: :identifier}],
                  action: ->(**ctx) { short_link_delete(**short_link_fetch_list(**ctx), **ctx) }
                )
              end
            end
          end

          private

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
            short_list, total = aoc_api.read_with_paging('short_links', list_params.merge(query_read_delete(default: {}, schema: SHORT_LINK_QUERY_SCHEMA)).compact)
            {short_list: short_list, short_list_total: total, ws_shared_data: ws_shared_data}
          end

          # Shared implementation for short_link > delete
          def short_link_delete(ws_shared_data:, short_list:, link_type:, short_link_id: nil, **ctx)
            one_id = short_link_id
            if link_type.eql?(:public)
              found = short_list.find { |item| item['id'].eql?(one_id) }
              raise Cli::BadIdentifier.new('Short link', one_id) if found.nil?
              short_link_permission(:delete, found['resource_id'], nil, **ctx) if ctx.key?(:shared_apifid)
            end
            # `edit_access` requires `file_id` and `node_id`: shared folder links only
            aoc_api.delete("short_links/#{one_id}", ({edit_access: true, json_query: ws_shared_data.to_json} if ctx.key?(:shared_apifid)))
            Cli::Result::Status.new('deleted')
          end

          # Shared implementation for short_link > list
          def short_link_list(short_list:, short_list_total:, **)
            Cli::Result::ObjectList.new(short_list, fields: Cli::Formatter.all_but('data'), total: short_list_total)
          end

          # Shared implementation for short_link > show
          def short_link_show(short_list:, short_link_id: nil, **)
            one_id = short_link_id
            found = short_list.find { |item| item['id'].eql?(one_id) }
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
              found = short_list.find { |item| item['id'].eql?(one_id) }
              raise Cli::BadIdentifier.new('Short link', one_id) if found.nil?
              short_link_permission(:update, found['resource_id'], access_levels, **ctx) if ctx.key?(:shared_apifid)
            end
            modify_payload.deep_merge!(custom_data)
            aoc_api.update("short_links/#{one_id}", modify_payload)
            Cli::Result::Status.new('modified')
          end
        end
      end
    end
  end
end
