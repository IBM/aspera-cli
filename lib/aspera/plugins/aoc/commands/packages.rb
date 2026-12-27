# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../../schema/registry'
require_relative '../../../cli/result'
require_relative '../../../cli/error'
require_relative '../../../cli/security'
require_relative '../../../cli/special_values'
require_relative '../../../environment'
require_relative '../../../id_generator'
require_relative '../../../persistency_action_once'
require_relative '../../../rest/list'
require_relative '../../../transfer/result'
require_relative '../../../transfer/spec'
require_relative '../../../assert'
require_relative '../../node/api'
require_relative '../../xfer/transfer_agent'
require_relative '../api'
require_relative '../../../cli/plugins/base'
require_relative '../../../hash_ext'
using Aspera::HashExt

module Aspera
  module Plugins
    module Aoc
      class Commands < Cli::Plugins::Base
        # Commands `aoc packages`
        module Packages
          # query to list fully received packages
          PACKAGE_RECEIVED_BASE_QUERY = {
            'archived'    => false,
            'has_content' => true,
            'received'    => true,
            'completed'   => true
          }.freeze
          PACKAGE_LIST_DEFAULT_FIELDS = %w[id name created_at files_completed bytes_transferred].freeze

          # Package identifier argument, `%name:` selector (lookup method shared with `admin package`)
          PACKAGE_ID_ARG = {name: :package_id, description: 'Package identifier, or %name:<NAME>', type: :identifier, lookup: :lookup_aoc_package_id}.freeze
          private_constant :PACKAGE_RECEIVED_BASE_QUERY, :PACKAGE_LIST_DEFAULT_FIELDS, :PACKAGE_ID_ARG

          class << self
            def included(base) = base.extend(ClassMethods)
          end

          # Methods of the class that includes this module: declaration of the commands
          module ClassMethods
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

            # Declare the commands under `packages`
            def package_commands
              commands_under :packages do
                command :shared_inboxes, description: 'Manage shared inboxes'
                command :send, description: 'Send a package', transfer_paths: :send,
                  arguments: [{name: :package, description: 'Fields of the new package, with its recipients', type: Hash, schema: Schema::Registry.req_body(AOC_SCHEMA, 'packages.post')}]
                command :receive, description: 'Receive packages', aliases: [:recv], transfer_paths: :receive,
                  arguments: [PACKAGE_ID_ARG.merge(description: 'Package identifier, ALL, or INIT to skip existing packages')]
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
                  arguments: [PACKAGE_ID_ARG, {name: :package, description: 'Fields of the package to change', type: Hash}],
                  action: lambda do |package:, package_id:, **|
                    aoc_api.update("packages/#{package_id}", package)
                    Cli::Result::Status.new('modified')
                  end
                )
              end

              commands_under %i[packages shared_inboxes] do
                command :list,       description: 'List shared inboxes'
                command :show,       description: 'Show a shared inbox',
                  arguments: [{name: :dropbox_id, description: 'Shared inbox identifier, or %name:<NAME>', type: :identifier, lookup: :lookup_aoc_dropbox_id}],
                  action: ->(dropbox_id:, **) { Cli::Result::SingleObject.new(aoc_api.read("dropboxes/#{dropbox_id}")) }
                command :short_link, description: 'Manage shared inbox short links',
                  arguments: [{name: :link_type, description: 'Kind of link: only public for a shared inbox', allowed: %i[public]}, {name: :dropbox_id, description: 'Shared inbox identifier, or %name:<NAME>', type: :identifier, lookup: :lookup_aoc_dropbox_id}],
                  setup: :setup_packages_short_link
                short_link_commands :short_link
              end
            end
          end

          private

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
          # @return [Array(Array<Hash>, Integer, Integer)] Packages, total number of packages, max (or `nil`)
          def list_all_packages_with_query
            query = query_read_delete(default: {}, schema: Schema::Registry.query_params(AOC_SCHEMA, 'packages'))
            Aspera.assert_type(query, Hash, type: Cli::BadArgument) { 'query' }
            PACKAGE_RECEIVED_BASE_QUERY.each { |k, v| query[k] = v unless query.key?(k) }
            resolve_dropbox_name_default_ws_id(query)
            # Extract `max` before paging so callers can apply it after post-API filtering
            max_items = Rest::List.extract_max(query)
            return *aoc_api.read_with_paging('packages', query.compact), max_items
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
              skip_ids_persistency.data.clear.concat(all_packages.map { |e| e['id'] })
              skip_ids_persistency.save
              return Cli::Result::Status.new("Initialized skip for #{skip_ids_persistency.data.count} package(s)")
            when Cli::SpecialValues::ALL
              all_packages, _total, max_items = list_all_packages_with_query
              reject_packages_from_persistency(all_packages, skip_ids_persistency)
              all_packages = all_packages[0, max_items] if max_items
              ids_to_download = all_packages.map { |e| e['id'] }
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
            packages, total, max_items = list_all_packages_with_query
            skip_ids_persistency = package_persistency
            reject_packages_from_persistency(packages, skip_ids_persistency)
            packages = packages[0, max_items] if max_items
            display_fields = PACKAGE_LIST_DEFAULT_FIELDS
            display_fields += ['workspace_id'] if aoc_api.workspace_info[:id].nil?
            Cli::Result::ObjectList.new(packages, fields: display_fields, total: total)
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
        end
      end
    end
  end
end
