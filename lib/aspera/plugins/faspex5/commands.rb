# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# spellchecker: ignore workgroups mypackages passcode

require_relative '../../schema/registry'
require_relative '../../cli/plugins/oauth'
require_relative '../../cli/extended_value'
require_relative '../../cli/formatter'
require_relative '../../transfer/result'
require_relative '../../cli/special_values'
require_relative '../../cli/wizard'
require_relative 'api'
require_relative '../../persistency_action_once'
require_relative '../../id_generator'
require_relative '../../nagios'
require_relative '../../mime'
require_relative '../../environment'
require_relative '../../assert'
require_relative '../../rainbow'
require_relative '../../rest/poll_reader'
require_relative '../xfer/transfer_agent'
require_relative '../faspex4/gateway_options'
require_relative '../../hash_ext'
require 'securerandom'
require 'digest'
require 'json'
using Rainbow
using Aspera::HashExt

module Aspera
  module Plugins
    module Faspex5
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::Oauth
        describe_option :url, 'URL of Faspex 5, e.g. https://faspex.example.com/aspera/faspex, or a public link'
        describe_option :username, 'Faspex 5 user (login name or email)'
        describe_option :password, 'Password of the Faspex 5 user (authentication `boot`: token)'

        # Key of the Faspex 5 API in the schemas of the bundle (manifest)
        API_SCHEMA = 'faspex'
        # Options of the Faspex 4 post-processing servlet, in the schemas of the bundle
        POSTPROC_OPTIONS = 'faspex5_opts:components.schemas.Faspex4PostProcOptions'
        application_name 'Faspex v5'
        # Commands that may carry a query_schema annotation
        QUERY_SCHEMA_COMMANDS = %i[list delete].freeze

        class << self
          # @return [Hash,NilClass]
          def detect(address_or_url)
            # add scheme if missing
            address_or_url = "https://#{address_or_url}" unless address_or_url.match?(%r{^[a-z]{1,6}://})
            urls = [address_or_url]
            urls.push("#{address_or_url}#{Api::PATH_STANDARD_ROOT}") unless address_or_url.end_with?(Api::PATH_STANDARD_ROOT)
            error = nil
            urls.each do |base_url|
              # Faspex is always HTTPS
              next unless base_url.start_with?('https://')
              api = Rest::Client.new(base_url: base_url, redirect_max: 1)
              response = api.read(Api::PATH_API_DETECT, ret: :resp)
              next unless response.code.start_with?('2') && response.body.strip.empty?
              # end is at -1, and subtract 1 for "/"
              url_length = -2 - Api::PATH_API_DETECT.length
              # take redirect if any
              return {
                version: response[Api::HEADER_FASPEX_VERSION] || '5',
                url:     response.uri.to_s[0..url_length]
              }
            rescue StandardError => e
              error = e
              Log.log.debug { "detect error: #{e}" }
            end
            raise error if error
            return
          end
        end

        # @param wizard  [Cli::Wizard] The wizard object
        # @param app_url [String] Tested URL
        # @return [Hash] :preset_value, :test_args
        def wizard(wizard, app_url)
          client_id = options.get_option(:client_id)
          client_secret = options.get_option(:client_secret)
          if client_id.nil? || client_secret.nil?
            formatter.display_status('Ask the ascli client id and secret to your Administrator.'.red)
            formatter.display_status("Log in as an admin user at: #{app_url}")
            Environment.instance.open_uri(app_url)
            wizard.display_navigation(Environment.char('𓃑'), 'Admin', 'Configurations', 'API clients')
            formatter.display_status('Create an API client with:')
            formatter.display_status('- name: ascli')
            formatter.display_status('- JWT: enabled')
            formatter.display_status('Upon creation, the admin shall get those parameters:')
            client_id = options.get_option(:client_id, mandatory: wizard.required)
            client_secret = options.get_option(:client_secret, mandatory: wizard.required)
          end
          wiz_username = options.get_option(:username, mandatory: true)
          wizard.check_email(wiz_username)
          private_key = wizard.ask_private_key(
            user: wiz_username,
            url: app_url,
            page: [Environment.char('👤'), 'Account Settings', 'Preferences', 'Public Key in PEM']
          )
          return {
            preset_ids:   [wiz_username, client_id].compact,
            preset_value: {
              url:           app_url,
              username:      wiz_username,
              auth:          :jwt.to_s,
              private_key:   private_key,
              client_id:     client_id,
              client_secret: client_secret
            },
            test_args:    'user profile show'
          }
        end

        option :box,           description: "Package inbox, either shared inbox name or one of: #{Api::API_LIST_MAILBOX_TYPES.join(', ')} or #{Cli::SpecialValues::ALL}", default: 'inbox_all'
        option :shared_folder, description: 'Send package with files from shared folder'
        option :group_type,    description: 'Type of shared box', allowed: %i[shared_inboxes workgroups], default: :shared_inboxes

        # if recipient is just an email, then convert to expected API hash : name and type
        def normalize_recipients(parameters, type)
          type = type.to_s
          return unless parameters.key?(type)
          Aspera.assert_type(parameters[type], Array, type: Cli::BadArgument) { type }
          recipient_types = Api::RECIPIENT_TYPES
          if parameters.key?('recipient_types')
            recipient_types = Array(parameters.delete('recipient_types'))
            Aspera.assert_array_all(recipient_types, String) { 'recipient_types' }
          end
          parameters[type].map! do |recipient_data|
            # If just a string, make a general lookup and build expected name/type hash
            if recipient_data.is_a?(String)
              matched = api_v5.lookup_with_q('contacts', value: recipient_data, query: Rest.php_style({context: 'packages', type: recipient_types}))
              recipient_data = {
                name:           matched['name'],
                recipient_type: matched['type']
              }
            end
            # result for mapping
            recipient_data
          end
        end

        # Wait for the end of the upload of a package, with progress
        # @param id          [String]             Package identifier
        # @param status_list [Array<String>, nil] Values of `upload_status` to wait for, `nil`: do not wait
        # @param started     [Boolean]            `true`: the upload was started by this command (see `Rest::PollReader`)
        # @return [Hash] Details of the upload
        # @raise [Transfer::Error] The upload ended with another status
        def wait_package_status(id, status_list: %w[completed], started: false)
          path = "packages/#{id}/upload_details"
          return api_v5.read(path).merge('id' => id) if status_list.nil?
          total_sent = false
          result = poll_package(id, path, started: started, failed: Api::UPLOAD_TERMINATED) do |details|
            status = details['upload_status']
            if status.eql?('submitted')
              progress_bar&.event(:sessions_init, session_id: nil, info: status)
            elsif !total_sent
              progress_bar&.event(:session_start, session_id: id)
              progress_bar&.event(:session_size, session_id: id, info: details['bytes_total'].to_i)
              total_sent = true
            else
              progress_bar&.event(:transfer, session_id: id, info: details['bytes_written'].to_i)
            end
            status_list.include?(status)
          end
          result.merge('id' => id)
        ensure
          unless status_list.nil?
            progress_bar&.event(:session_end, session_id: id)
            progress_bar&.event(:end, info: result ? result['upload_status'].eql?('completed') : false)
          end
        end

        # Wait for an event of the life of a package
        # @param id    [String] Package identifier
        # @param event [Symbol] One of `PACKAGE_EVENTS`
        # @return [Hash] Package, or details of the upload for `:uploaded`
        # @raise [Transfer::Error] The event will not happen
        def wait_package_event(id, event)
          return wait_package_status(id) if event.eql?(:uploaded)
          poll_package(id, "packages/#{id}", started: false, failed: Api::PACKAGE_FAILED) do |package|
            Rest::Parameters.instance.spinner_cb.call(package['status'])
            case event
            when :completed         then package['status'].eql?('completed')
            when :downloaded        then api_v5.package_downloaded?(package)
            when :downloaded_by_all then api_v5.package_downloaded?(package, by_all: true)
            else Aspera.error_unexpected_value(event) { 'event' }
            end
          end
        ensure
          Rest::Parameters.instance.spinner_cb.call(action: :success)
        end

        # Read the status of a package until the block is satisfied
        # @param id      [String]        Package identifier
        # @param path    [String]        Path of the API that gives the status
        # @param started [Boolean]       See `Rest::PollReader`
        # @param failed  [Array<String>] Status after which it is useless to wait
        # @yieldparam  data [Hash] Answer of the API
        # @yieldreturn [Boolean] `true`: end of the wait
        # @return [Hash] Last answer of the API
        # @raise [Transfer::Error] The status is one of `failed`
        def poll_package(id, path, started:, failed:)
          reader = Rest::PollReader.new("package #{id}", started: started, max_refused_sec: 0)
          error_since = nil
          loop do
            data = reader.read { api_v5.read(path) }
            unless data.nil?
              return data if yield(data)
              # `status` hides some ends of the upload, e.g. `paused` for `stopped`
              failure = data.values_at('status', 'upload_status').find { |status| failed.include?(status) }
              # The server may try again: a session in error is a failure only if it lasts
              now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
              error_since = Api::TRANSIENT_UPLOAD_ERRORS.include?(data['upload_status']) ? error_since || now : nil
              retrying = error_since && now - error_since < MAX_UPLOAD_ERROR_SEC
              raise Aspera::Transfer::Error, "Package #{id}: #{failure}" if failure && !retrying
            end
            sleep(1.0)
          end
        end

        # @param job_id [String] job identifier
        # @return [Hash] result of API call for job status
        def wait_for_job(job_id)
          reader = Rest::PollReader.new("job #{job_id}", max_refused_sec: 0)
          result = nil
          loop do
            result = reader.read { api_v5.read("jobs/#{job_id}", {type: :formatted}) }
            break unless result.nil? || Api::JOB_RUNNING.include?(result['status'])
            Rest::Parameters.instance.spinner_cb.call(result&.[]('status'))
            sleep(0.5)
          end
          Rest::Parameters.instance.spinner_cb.call(action: :success)
          return result
        end

        # List all packages with optional filter.
        # The special `max` key is extracted *before* the API call and returned separately,
        # so callers that apply a post-API filter (e.g. once_only) can enforce the limit
        # after filtering rather than before.
        # @param filter [Proc, nil] optional filter lambda applied to each package entry
        # @param query  [Hash]      additional query parameters forwarded to the API
        # @return [Array(Array, Integer|nil, Integer|nil)] [filtered list, max (or nil), total count]
        def list_packages_with_filter(filter: nil, query: {})
          filter ||= ->(_x) { true }
          box = options.get_option(:box)
          # Translate box name to API prefix (with ending slash)
          entity =
            case box
            when Cli::SpecialValues::ALL then 'packages' # only admin can list all packages globally
            when *Api::API_LIST_MAILBOX_TYPES then "#{box}/packages"
            else
              group_type = options.get_option(:group_type)
              "#{group_type}/#{api_v5.lookup_entity_by_field(entity: group_type, value: box)['id']}/packages"
            end
          # Merge default query with user-provided query: user values take precedence, but defaults are preserved
          user_query = query_read_delete(schema: Schema::Registry.query_params(API_SCHEMA, 'packages'))
          merged_query = user_query.nil? ? query.dup : query.merge(user_query)
          # Extract `max` before the API call so callers can apply it after post-API filtering
          max_items = Rest::List.extract_max(merged_query)
          list, total = api_v5.list_entities_limit_offset_total_count(entity: entity, query: merged_query)
          return list.select(&filter), max_items, total
        end

        # @param package_id [String] Package identifier
        # @return [Hash] Query parameters: recipient on behalf of whom a received package is read
        def recipient_query(package_id)
          api_v5.recipient_query(package_id, group_name: options.get_option(:box))
        end

        # @return [String] user part of the persistency id of received packages:
        #   the username, or for a public link (no username), a digest of the link context (unique per link)
        def persistency_user_id
          return options.get_option(:username, mandatory: true) if api_v5.pub_link_context.nil?
          Digest::SHA256.hexdigest(JSON.generate(api_v5.pub_link_context))[0, 16]
        end

        def package_receive(package_ids)
          # prepare persistency if needed
          skip_ids_persistency = nil
          if options.get_option(:once_only, mandatory: true)
            # read ids from persistency
            skip_ids_persistency = PersistencyActionOnce.new(
              manager: persistency,
              data:    [],
              id:      IdGenerator.from_list(
                'faspex_recv',
                options.get_option(:url, mandatory: true),
                persistency_user_id,
                options.get_option(:box, mandatory: true)
              )
            )
          end
          packages = []
          case package_ids
          when Cli::SpecialValues::INIT
            Aspera.assert(skip_ids_persistency, 'Only with option once_only', type: Cli::BadArgument)
            skip_ids_persistency.data.clear.concat(list_packages_with_filter.first.map { |p| p['id'] }) # no filter: all packages, max ignored
            skip_ids_persistency.save
            return Cli::Result::Status.new("Initialized skip for #{skip_ids_persistency.data.count} package(s)")
          when Cli::SpecialValues::ALL
            # TODO: if packages have same name, they will overwrite ?
            packages, max_items = list_packages_with_filter(query: {'status' => 'completed'}) # no filter: all completed packages
            Log.dump(:package_ids, level: :trace1) { packages.map { |p| p['id'] } }
            Log.dump(:skip_ids, skip_ids_persistency&.data, level: :trace1)
            packages.reject! { |p| skip_ids_persistency.data.include?(p['id']) } if skip_ids_persistency
            # Apply `max` after once_only filtering so we get the N first not-yet-downloaded packages
            packages = packages[0, max_items] if max_items
            Log.dump(:package_ids, level: :trace1) { packages.map { |p| p['id'] } }
          else
            # a single id was provided, or a list of ids
            package_ids = Array(package_ids)
            Aspera.assert_array_all(package_ids, String, type: Cli::BadArgument) { 'Package id(s)' }
            # packages = package_ids.map{|pkg_id|api_v5.read("packages/#{pkg_id}")}
            packages = package_ids.map { |pkg_id| {'id'=>pkg_id} }
            # The package of a public link is received only once, like with `ALL`
            packages.reject! { |p| skip_ids_persistency.data.include?(p['id']) } if skip_ids_persistency && api_v5.pub_link_context
          end
          result_transfer = []
          param_file_list = {}
          begin
            param_file_list['paths'] = transfer.ts_source_paths.map { |p| {'path' => p['source']} }
          rescue Cli::MissingArgument
            # paths is optional
          end
          box = options.get_option(:box)
          download_params = {
            type:          Api.box_type(box),
            transfer_type: Api::TRANSFER_CONNECT
          }
          # download_params[:recipient_workgroup_id] = api_v5.lookup_entity_by_field(entity: options.get_option(:group_type), value: box)['id'] if !Api::API_LIST_MAILBOX_TYPES.include?(box) && box != Cli::SpecialValues::ALL
          packages.each do |package|
            pkg_id = package['id']
            formatter.display_status("Receiving package #{pkg_id}")
            # TODO: allow from sent as well ?
            transfer_spec = api_v5.call(
              operation:    'POST',
              subpath:      "packages/#{pkg_id}/transfer_spec/download",
              query:        download_params.merge(recipient_query(pkg_id)),
              content_type: Mime::JSON,
              body:         param_file_list,
              headers:      {'Accept' => Mime::JSON}
            )
            # delete flag for Connect Client
            transfer_spec.delete('authentication')
            statuses = transfer.start(transfer_spec, direction: Aspera::Transfer::Spec::DIRECTION_RECEIVE)
            result_transfer.push({'package' => pkg_id, Xfer::TransferAgent::STATUS_FIELD => statuses})
            # skip only if all sessions completed
            if statuses.is_a?(Aspera::Transfer::Result::Success) && skip_ids_persistency
              skip_ids_persistency.data.push(pkg_id)
              skip_ids_persistency.save
            end
          end
          return Xfer::TransferAgent.result_transfer_multiple(result_transfer)
        end

        def package_send(parameters)
          # The package is created before the transfer
          transfer.assert_no_dry_run
          # autofill recipient for public url
          if api_v5.pub_link_context&.key?('recipient_type') && !parameters.key?('recipients')
            parameters['recipients'] = [{
              name:           api_v5.pub_link_context['name'],
              recipient_type: api_v5.pub_link_context['recipient_type']
            }]
          end
          PACKAGE_RECIPIENT_TYPES.each { |type| normalize_recipients(parameters, type) }
          # User specified content prot in tspec, but faspex requires in package creation
          # `transfer_spec/upload` will set `content_protection`
          if transfer.user_transfer_spec['content_protection'] && !parameters.key?('ear_enabled')
            transfer.user_transfer_spec.delete('content_protection')
            parameters['ear_enabled'] = true
          end
          return package_send_shared(parameters, options.get_option(:shared_folder)) unless options.get_option(:shared_folder).nil?
          package = api_v5.create('packages', parameters)
          # send from local files
          transfer_spec = api_v5.create(
            "packages/#{package['id']}/transfer_spec/upload",
            {paths: transfer.source_list},
            query: {transfer_type: Api::TRANSFER_CONNECT}
          )
          # well, we asked a TS for connect, but we actually want a generic one
          transfer_spec.delete('authentication')
          return Xfer::TransferAgent.result_object_transfer(package, transfer.start(transfer_spec, direction: Aspera::Transfer::Spec::DIRECTION_SEND))
        end

        # Send a package with files of a shared folder: the transfer is executed by the server.
        # Everything is checked before the package is created.
        # @param parameters    [Hash]   Package creation parameters
        # @param shared_folder [String] Identifier or percent selector of the shared folder
        def package_send_shared(parameters, shared_folder)
          if (m = Cli::Parser.percent_selector(shared_folder))
            shared_folder = api_v5.lookup_entity_by_field(entity: 'shared_folders', field: m[:field], value: m[:value])['id']
          end
          transfer_request = {shared_folder_id: shared_folder, paths: transfer.source_list}
          passphrase = transfer.user_transfer_spec['content_protection_password']
          parameters['ear_enabled'] = true if passphrase && !parameters.key?('ear_enabled')
          # Faspex accepts both cases: the files would be stored in clear, also in a package declared as encrypted
          Aspera.assert(parameters['ear_enabled'].eql?(true) == !passphrase.nil?, type: Cli::BadArgument) do
            passphrase ? 'ear_enabled must be true when a content protection password is given' : 'encryption at rest of files of a shared folder requires transfer spec parameter content_protection_password'
          end
          transfer_request[:content_protection_passphrase] = passphrase if passphrase
          package = api_v5.create('packages', parameters)
          # start remote transfer and get first status
          result = api_v5.create("packages/#{package['id']}/remote_transfer", transfer_request)
          result['id'] = package['id']
          unless result['status'].eql?('completed')
            formatter.display_status("Package #{package['id']}")
            result = wait_package_status(package['id'], started: true)
          end
          return Cli::Result::SingleObject.new(result)
        end

        # Browse a folder
        # @param browse_endpoint [String] the endpoint to browse
        # @param folder_path     [String] starting path (default: '/')
        def browse_folder(browse_endpoint, base_query = {}, folder_path: '/')
          folders_to_process = [folder_path]
          query = base_query.merge(query_read_delete(default: {}))
          filters = query.delete('filters') { {} }
          Aspera.assert_type(filters, Hash, type: Cli::BadArgument) { 'filters' }
          filters['basenames'] ||= []
          Aspera.assert_type(filters, Hash, type: Cli::BadArgument) { 'filters' }
          max_items = Rest::List.extract_max(query)
          recursive = query.delete('recursive')
          if query.delete('paging') { true }
            browse_endpoint = "#{browse_endpoint}/page"
            query['per_page'] ||= 500
            paging = Rest::Paging::Token.new { |_data, http| http[Api::HEADER_X_NEXT_ITER_TOKEN] }
          else
            query['offset'] ||= 0
            query['limit'] ||= 500
            paging = Rest::Paging::Offset.new
          end
          all_items = []
          total_count = nil
          until folders_to_process.empty? || all_items.length.eql?(max_items)
            path = folders_to_process.shift
            folder_query = query.merge(Rest::List::MAX_ITEMS => max_items && (max_items - all_items.length))
            items, folder_total = Rest::List.read_pages(paging, query: folder_query, items_key: 'items', finish: false) do |page_query|
              api_v5.call(
                operation:    'POST',
                subpath:      browse_endpoint,
                query:        page_query,
                content_type: Mime::JSON,
                body:         {'path' => path, 'filters' => filters},
                headers:      {'Accept' => Mime::JSON},
                ret:          :both
              )
            end
            total_count ||= folder_total
            all_items.concat(items)
            folders_to_process.concat(items.select { |i| i['type'].eql?('directory') }.map { |i| i['path'] }) if recursive
          end
          Rest::Parameters.instance.spinner_cb.call(action: :success)
          return Cli::Result::ObjectList.new(all_items, total: total_count)
        end

        # Per-resource configuration for admin CRUD sub-trees.
        # Keys mirror entity_list/show/create/modify/delete kwargs; extra_commands declares additional leaf commands: {name => command attributes}.
        # @return [Hash{Symbol => Hash}]
        RESOURCE_CONFIG = {
          accounts:            {
            display_fields:  Cli::Formatter.all_but('user_profile_data_attributes'),
            extra_commands:  {reset_password: {description: 'Send password reset email to account', arguments: [{name: :account_id, type: :identifier, lookup: ->(field, value, **) { res_lookup_id(:accounts, field, value) }}]}}, # HashiCorpIgnore
            query_component: API_SCHEMA,
            body_component:  API_SCHEMA
          },
          alternate_addresses: {entity: 'configuration/alternate_addresses', query_component: API_SCHEMA, body_component: API_SCHEMA},
          contacts:            {query_component: API_SCHEMA},
          distribution_lists:  {entity: 'account/distribution_lists', delete_style: 'ids', query_component: API_SCHEMA, body_component: API_SCHEMA},
          email_notifications: {
            commands:       Operations::ALL - %i[list],
            # Not in the API: fixed list
            extra_commands: {list: {description: 'List email notifications', action: ->(**) { Cli::Result::ValueList.new(Api::EMAIL_NOTIF_LIST, name: 'email_id') }}},
            id_as_arg:      'type'
          },
          # Retention policy of application events, one per event type: `%event_type:<type>` looks up in the full list
          events_purge_policies: {
            command_path:    %i[events purge policies],
            commands:        %i[list show modify],
            display_fields:  %w[id event_type active duration],
            res_id_query:    {},
            query_component: API_SCHEMA,
            body_component:  API_SCHEMA
          },
          file_processing:     {
            commands:       %i[modify],
            extra_commands: {next: {description: 'List next files to process'}},
            body_component: API_SCHEMA,
            is_singleton:   true
          },
          jobs:                {display_fields: %w[id job_name job_type status], query_component: API_SCHEMA},
          metadata_profiles:   {entity: 'configuration/metadata_profiles', items_key: 'profiles', query_component: API_SCHEMA, body_component: API_SCHEMA},
          nodes:               {
            extra_commands:  {
              browse: {
                description: 'Browse files of node',
                arguments:   [{name: :node_id, type: :identifier, lookup: :lookup_node_id},
                              {name: :folder_path, mandatory: false, default: '/'}]
              }
            },
            query_component: API_SCHEMA,
            body_component:  API_SCHEMA
          },
          oauth_clients:       {
            display_fields:  Cli::Formatter.all_but('public_key'),
            api:             -> { Api.new(root: Api::PATH_AUTH, **Cli::Plugins::Oauth.kwargs_from_options(options)) },
            list_query:      {'expand': true, 'no_api_path': true, 'client_types[]': 'public'},
            query_component: API_SCHEMA,
            body_component:  API_SCHEMA
          },
          registrations:       {query_component: API_SCHEMA},
          saml_configs:        {query_component: API_SCHEMA, body_component: API_SCHEMA},
          shared_inboxes:      {res_id_query: {'all': true}, query_component: API_SCHEMA, body_component: API_SCHEMA},
          webhooks:            {query_component: API_SCHEMA, body_component: API_SCHEMA},
          workgroups:          {res_id_query: {'all': true}, query_component: API_SCHEMA, body_component: API_SCHEMA}
        }.freeze
        private_constant :RESOURCE_CONFIG

        class << self
          private

          # @param res [Symbol] Admin resource
          # @return [Array<Symbol>] Command of the resource, under `admin`: its name, else `command_path` of its configuration
          def admin_command_path(res)
            RESOURCE_CONFIG.dig(res, :command_path) || [res]
          end
        end

        # admin > nodes — lookup node id by field/value
        def lookup_node_id(field, value, **)
          api_v5.lookup_entity_by_field(entity: 'nodes', field: field, value: value)['id']
        end

        # Lookup id for a RESOURCE_CONFIG resource by field/value.
        def res_lookup_id(res_sym, field, value)
          cfg = RESOURCE_CONFIG.fetch(res_sym, {})
          api_v5.lookup_entity_by_field(entity: cfg[:entity] || res_sym.to_s, value: value, field: field, items_key: cfg[:items_key], query: cfg[:res_id_query] || :default)['id']
        end

        # Dynamically define lookup methods for admin resources (used by crud_commands)
        Api::ADMIN_RESOURCES.each do |res|
          define_method(:"lookup_admin_#{res}_id") do |field, value, **|
            res_lookup_id(res, field, value)
          end
        end

        # --- DSL ---

        # :health and :postprocessing work without authentication: they do not use api_v5.
        command :health,         description: 'Check Faspex 5 health'
        command :version,        read_only: true, description: 'Show Faspex 5 version', action: ->(**) { Cli::Result::SingleObject.new(api_v5.read('version')) }
        command :bearer_token,   description: 'Show OAuth bearer token', action: ->(**) { Cli::Result::Text.new(api_v5.oauth.authorization) }
        # Package id argument; with a public link to a package, setup_package_id provides it instead
        PACKAGE_ID_ARG = [{name: :package_id, type: :identifier}].freeze
        # Events of command `packages wait`: end of the upload, package available to its recipients, downloaded by anyone, or by each recipient
        PACKAGE_EVENTS = %i[uploaded completed downloaded downloaded_by_all].freeze
        # Time during which the upload of a package may be in error, in seconds: longer than the usual retry of a transfer by a server
        MAX_UPLOAD_ERROR_SEC = 180
        private_constant :PACKAGE_ID_ARG, :PACKAGE_EVENTS, :MAX_UPLOAD_ERROR_SEC
        command :packages, description: 'Manage packages'
        commands_under :packages do
          command :list,   description: 'List packages',
            arguments: [{name: :filter, mandatory: false, default: nil, type: Proc}]
          command :send,   description: 'Send a package', transfer_paths: :send,
            arguments: [{name: :package, type: Hash, schema: Schema::Registry.req_body(API_SCHEMA, 'packages.post')}],
            action: ->(package:, **) { package_send(package) }
          command :show,   description: 'Show a package', setup: :setup_package_id, arguments: PACKAGE_ID_ARG,
            action: ->(package_id:, **) { Cli::Result::SingleObject.new(api_v5.read("packages/#{package_id}", query_read_delete)) }
          command :browse, description: 'Browse package files', setup: :setup_package_id,
            arguments: PACKAGE_ID_ARG + [{name: :folder_path, mandatory: false, default: '/'}],
            action: ->(folder_path:, package_id:, **) { browse_folder("packages/#{package_id}/files/#{Api.box_type(options.get_option(:box))}", recipient_query(package_id), folder_path: folder_path) }
          command :status, description: 'Wait for package status', setup: :setup_package_id,
            arguments: PACKAGE_ID_ARG + [{name: :status_list, type: Array, mandatory: false, default: nil}],
            action: ->(status_list:, package_id:, **) { Cli::Result::SingleObject.new(wait_package_status(package_id, status_list: status_list)) }
          command :wait, description: 'Wait for an event of a package: upload, availability to recipients, or download', read_only: true, setup: :setup_package_id,
            arguments: PACKAGE_ID_ARG + [{name: :event, allowed: PACKAGE_EVENTS, mandatory: false, default: :completed}],
            action: ->(event:, package_id:, **) { Cli::Result::SingleObject.new(wait_package_event(package_id, event)) }
          command :delete, description: 'Delete packages', setup: :setup_package_id,
            arguments: [{name: :package_id, type: :identifier, bulk: true}]
          command :receive, description: 'Receive a package', setup: :setup_package_id, transfer_paths: :receive, arguments: PACKAGE_ID_ARG,
            action: ->(package_id:, **) { package_receive(package_id) }
          command(:file_processing, description: 'Show file processing status', setup: :setup_package_id, arguments: PACKAGE_ID_ARG, action: lambda do |package_id:, **|
            result, count = api_v5.list_entities_limit_offset_total_count(entity: "packages/#{package_id}/file_statuses", items_key: 'files')
            Cli::Result::ObjectList.new(result, total: count)
          end)
        end
        command :admin,          description: 'Administer Faspex 5'
        command :user,           description: 'Manage current user'
        command :shared_folders, description: 'Browse shared folders'
        command :gateway,        description: 'Start Faspex 4 gateway emulation', security: :low,
          arguments: [{name: :parameters, type: Hash, mandatory: false, default: {}, schema: Faspex4::GatewayOptions::SCHEMA}]
        command :postprocessing, description: 'Start Faspex 4 post-processing server', security: :low,
          arguments: [{name: :parameters, type: Hash, mandatory: false, default: {}, schema: POSTPROC_OPTIONS}]
        command :invitations,    description: 'Manage invitations'

        commands_under :invitations do
          command :create, description: 'Create an invitation',
            arguments: [{name: :invitation, type: Hash, bulk: true}]
          command(
            :resend, description: 'Resend an invitation',
            arguments: [{name: :invitation_id, type: :identifier}],
            action: lambda do |invitation_id:, **|
              api_v5.create("invitations/#{invitation_id}/resend", nil)
              Cli::Result::Status.new('Invitation resent')
            end
          )
          crud_commands entity: 'invitations',
            api:            :api_v5,
            operations:     Operations::ALL - %i[create],
            items_key:      'invitations',
            display_fields: %w[id public recipient_type recipient_name email_address]
        end

        commands_under :user do
          command :account, description: 'Show account information', action: ->(**) { Cli::Result::SingleObject.new(api_v5.read('account', query_read_delete)) }
          command :profile, description: 'Manage user profile'
        end

        commands_under %i[user profile] do
          command :show, description: 'Show user profile', action: ->(**) { Cli::Result::SingleObject.new(api_v5.read('account/preferences')) }
          command(
            :modify,
            description: 'Modify user profile',
            arguments: [{name: :profile, type: Hash}],
            action: lambda do |profile:, **|
              api_v5.update('account/preferences', profile)
              Cli::Result::Status.new('modified')
            end
          )
        end

        commands_under :shared_folders do
          command :list,   description: 'List shared folders', action: ->(**) { Cli::Result::ObjectList.new(api_v5.read('shared_folders')['shared_folders']) }
          command :browse, description: 'Browse a shared folder',
            arguments: [{name: :shared_folder_id, type: :identifier, lookup: :lookup_shared_folder_id},
                        {name: :folder_path, mandatory: false, default: '/'}]
        end

        # admin sub-tree: fixed commands + all ADMIN_RESOURCES with their sub-commands
        commands_under :admin do
          command :configuration, description: 'Manage Faspex 5 configuration'
          command :smtp,          description: 'Manage SMTP configuration'
          command :events,        description: 'List or purge events'
          commands_under :events do
            command :purge, description: 'Purge application events: once, or with retention policies'
          end
          command(
            :clean_deleted, description: 'Clean deleted packages',
            arguments: [{name: :parameters, type: Hash, mandatory: false, default: {}}],
            action: lambda do |parameters: {}, **|
              parameters = api_v5.read('configuration').slice('days_before_deleting_package_records') if parameters.empty?
              Cli::Result::SingleObject.new(api_v5.create('internal/packages/clean_deleted', parameters))
            end
          )
          Api::ADMIN_RESOURCES.each do |res|
            cfg = RESOURCE_CONFIG.fetch(res, {})

            *parent, name = admin_command_path(res)

            commands_under parent do
              command name, description: "Manage #{entity_noun(res, singular: false)}"
            end
            commands_under [*parent, name] do
              crud_commands(
                api:             cfg[:api] || :api_v5,
                entity:          cfg[:entity] || res.to_s,
                operations:      cfg[:commands] || Operations::ALL,
                lookup:          :"lookup_admin_#{res}_id",
                is_singleton:    cfg[:is_singleton] || false,
                query_component: cfg[:query_component],
                body_component:  cfg[:body_component],
                items_key:       cfg[:items_key],
                list_query:      cfg[:list_query],
                display_fields:  cfg[:display_fields],
                delete_style:    cfg[:delete_style],
                id_as_arg:       cfg[:id_as_arg] || false
              )

              # Extra commands (e.g. browse, reset_password, next)
              cfg[:extra_commands]&.each do |extra_name, attrs|
                command extra_name, **attrs
              end
            end
          end
        end

        commands_under %i[admin nodes] do
          command :shared_folders, description: 'Manage shared folders',
            arguments: [{name: :node_id, type: :identifier, lookup: :lookup_node_id}],
            setup: :setup_admin_nodes_shared_folders
        end

        # admin > nodes > shared_folders sub-tree
        # entity: :sf_entity is resolved at runtime from ctx (injected by setup_admin_nodes_shared_folders).
        commands_under %i[admin nodes shared_folders] do
          crud_commands entity: :sf_entity,
            api: :api_v5,
            name: 'shared folder',
            lookup: :lookup_sf_id,
            items_key: 'shared_folders'
          command :user, description: 'Manage custom access users',
            arguments: [{name: :shared_folder_id, type: :identifier, lookup: :lookup_sf_id}],
            setup: :setup_admin_nodes_shared_folders_user
        end

        # admin > nodes > shared_folders > user sub-tree (custom access users)
        # entity: :user_path is resolved at runtime from ctx (injected by setup_admin_nodes_shared_folders_user).
        commands_under %i[admin nodes shared_folders user] do
          crud_commands entity: :user_path, api: :api_v5, name: 'custom access user', lookup: :lookup_sf_user_id, items_key: 'users'
        end

        # `members` and `saml_groups`
        CRUD_NO_SHOW = %i[create list modify delete].freeze
        CRUD_NO_LIST = %i[create modify delete show].freeze

        RES_SINGULAR = {shared_inboxes: :shared_inbox, workgroups: :workgroup}.freeze
        # Access levels of members, per resource
        MEMBER_ACCESS = {
          shared_inboxes: %i[submit_only standard shared_inbox_admin].freeze,
          workgroups:     %i[standard workgroup_admin].freeze
        }.freeze
        private_constant :RES_SINGULAR, :MEMBER_ACCESS

        # admin > shared_inboxes|workgroups > members|saml_groups|invite_external_collaborator:
        # res_id consumed via arguments:(:identifier) + lookup:, builds res_instance_path for all children
        %i[shared_inboxes workgroups].each do |res|
          lookup_res_id = ->(field, value, **) { api_v5.lookup_entity_by_field(entity: res.to_s, field: field, value: value, query: {'all': true})['id'] }
          commands_under [:admin, res] do
            command :members, description: 'Manage members',
              arguments: [{name: :"#{RES_SINGULAR[res]}_id", type: :identifier, lookup: lookup_res_id}],
              setup: :"setup_admin_#{res}_instance"
            command :saml_groups, description: 'Manage SAML groups',
              arguments: [{name: :"#{RES_SINGULAR[res]}_id", type: :identifier, lookup: lookup_res_id}],
              setup: :"setup_admin_#{res}_instance"
            command :invite_external_collaborator, description: 'Invite external collaborator',
              arguments: [{name: :"#{RES_SINGULAR[res]}_id", type: :identifier, lookup: lookup_res_id},
                          {name: :collaborator, type: Hash}]
          end

          commands_under [:admin, res, :members] do
            CRUD_NO_SHOW.each do |c|
              args =
                if c.eql?(:create)
                  {arguments: [{name: :users, bulk: true}, {name: :access, allowed: MEMBER_ACCESS[res], mandatory: false, default: :standard}]}
                elsif c.eql?(:modify)
                  {arguments: [{name: :member_id, type: :identifier, lookup: :"lookup_#{res}_members_id"}, {name: :member, type: Hash}]}
                elsif Operations::INSTANCE.include?(c)
                  {arguments: [{name: :member_id, type: :identifier, lookup: :"lookup_#{res}_members_id"}]}
                else
                  {}
                end
              command c, description: operation_description(c, 'member'), **args
            end
          end

          commands_under [:admin, res, :saml_groups] do
            crud_commands entity: :saml_groups_path,
              api: :api_v5,
              name: 'SAML group',
              operations: CRUD_NO_SHOW,
              lookup: :"lookup_#{res}_saml_groups_id",
              items_key: 'groups'
          end
        end

        commands_under %i[admin configuration] do
          command :show, description: 'Show configuration', action: ->(**) { Cli::Result::SingleObject.new(api_v5.read('configuration')) }
          command :modify, description: 'Modify configuration',
            arguments: [{name: :configuration, type: Hash}],
            action: ->(configuration:, **) { Cli::Result::SingleObject.new(api_v5.update('configuration', configuration)) }
        end

        commands_under %i[admin smtp] do
          command :show, description: 'Show SMTP configuration', action: ->(**) { Cli::Result::SingleObject.new(api_v5.read('configuration/smtp')) }
          command :create, description: 'Create SMTP configuration',
            arguments: [{name: :smtp, type: Hash}],
            action: ->(smtp:, **) { Cli::Result::SingleObject.new(api_v5.create('configuration/smtp', smtp)) }
          command :modify, description: 'Modify SMTP configuration',
            arguments: [{name: :smtp, type: Hash}],
            action: ->(smtp:, **) { Cli::Result::SingleObject.new(api_v5.update('configuration/smtp', smtp)) }
          command(
            :delete, description: 'Delete SMTP configuration',
            action: lambda do |**|
              api_v5.delete('configuration/smtp')
              Cli::Result::Status.new('SMTP configuration deleted')
            end
          )
          command :test, description: 'Test SMTP configuration',
            arguments: [{name: :recipient}]
        end

        commands_under %i[admin events] do
          command(
            :application, description: 'List application events',
            action: lambda do |**|
              list, total = api_v5.list_entities_limit_offset_total_count(entity: 'application_events', query: query_read_delete(schema: Schema::Registry.query_params(API_SCHEMA, 'application_events')))
              Cli::Result::ObjectList.new(list, total: total, fields: %w[event_type created_at application user.name])
            end
          )
          command(
            :webhook, description: 'List webhook events',
            action: lambda do |**|
              list, total = api_v5.list_entities_limit_offset_total_count(entity: 'all_webhooks_events', query: query_read_delete(schema: Schema::Registry.query_params(API_SCHEMA, 'all_webhooks_events')), items_key: 'events')
              Cli::Result::ObjectList.new(list, total: total)
            end
          )
        end

        commands_under %i[admin events purge] do
          command(
            :once, description: 'Delete application events of given types older than a number of days',
            arguments: [{name: :parameters, type: Hash, schema: Schema::Registry.req_body(API_SCHEMA, 'application_events/purge_once.post')}],
            action: ->(parameters:, **) { Cli::Result::SingleObject.new(api_v5.create('application_events/purge_once', parameters)) }
          )
        end

        def action_admin_smtp_test(recipient:, **)
          recipient = {test_email_recipient: recipient} if recipient.is_a?(String)
          creation = api_v5.create('configuration/smtp/test', recipient)
          result = wait_for_job(creation['job_id'])
          begin
            result['serialized_args'] = JSON.parse(result['serialized_args'])
          rescue JSON::ParserError
            # keep as string if not valid JSON
          end
          Cli::Result::SingleObject.new(result)
        end

        # admin > accounts > reset_password
        def action_admin_accounts_reset_password(account_id:, **)
          api_v5.create("accounts/#{account_id}/reset_password", {})
          Cli::Result::Status.new('password reset, user shall check email')
        end

        # admin > file_processing > next
        def action_admin_file_processing_next(**)
          result, count = api_v5.list_entities_limit_offset_total_count(entity: 'file_processing', operation: 'POST', items_key: 'files')
          Cli::Result::ObjectList.new(result, total: count)
        end

        # admin > nodes > browse
        def action_admin_nodes_browse(folder_path:, node_id:, **)
          browse_folder("nodes/#{node_id}/browse", {}, folder_path: folder_path)
        end

        # admin > nodes > shared_folders — node_id: already in ctx via arguments: on the :shared_folders command
        def setup_admin_nodes_shared_folders(node_id:, **)
          {sf_entity: "nodes/#{node_id}/shared_folders"}
        end

        # Lookup shared folder id by field/value within a node's shared_folders entity.
        # sf_entity is in ctx from setup_admin_nodes_shared_folders (Phase A of parent).
        def lookup_sf_id(field, value, sf_entity:, **)
          api_v5.lookup_entity_by_field(entity: sf_entity, items_key: 'shared_folders', field: field, value: value)['id']
        end

        # Lookup custom access user id by field/value within a shared folder's users entity.
        # user_path is in ctx from setup_admin_nodes_shared_folders_user (Phase A of parent).
        def lookup_sf_user_id(field, value, user_path:, **)
          api_v5.lookup_entity_by_field(entity: user_path, items_key: 'users', field: field, value: value)['id']
        end

        # admin > nodes > shared_folders > user — shared_folder_id: already in ctx via arguments: on the :user command
        def setup_admin_nodes_shared_folders_user(sf_entity:, shared_folder_id:, **)
          {user_path: "#{sf_entity}/#{shared_folder_id}/custom_access_users"}
        end

        # admin > shared_inboxes|workgroups — res_id: already in ctx via arguments: on the :members|:saml_groups command
        %i[shared_inboxes workgroups].each do |res|
          define_method(:"setup_admin_#{res}_instance") do |**kwargs|
            res_id = kwargs[:"#{RES_SINGULAR[res]}_id"]
            {
              res_instance_path: "#{res}/#{res_id}",
              saml_groups_path:  "#{res}/#{res_id}/saml_groups"
            }
          end
        end

        # Resolve user ids for shared_inbox/workgroup members/create, handling percent selectors.
        # @param users [Array] raw user ids or percent-selector strings
        # @return [Array<String>] resolved user ids
        def resolve_member_user_ids(users)
          users = Array(users)
          Aspera.assert_array_all(users, String, type: Cli::BadArgument) { 'users' }
          users.map do |user|
            if (m = Cli::Parser.percent_selector(user))
              api_v5.lookup_entity_by_field(entity: 'accounts', field: m[:field], value: m[:value], query: Rest.php_style({type: ACCOUNT_TYPES}))['id']
            else
              user
            end
          end
        end

        # Lookup methods for members/saml_groups identity resolution (used by arguments: lookup:)
        # res_instance_path is in ctx from setup_admin_{res}_instance (Phase A of parent).
        %i[shared_inboxes workgroups].each do |res|
          define_method(:"lookup_#{res}_members_id") do |field, value, res_instance_path:, **|
            res_path = "#{res_instance_path}/members"
            api_v5.lookup_entity_by_field(entity: res_path, field: field, value: value, query: Rest.php_style({type: %w[user]}))['user_id']
          end
          # Like members (`user_id`), a SAML group of the resource is identified by `group_id`; its name is `group_name`
          define_method(:"lookup_#{res}_saml_groups_id") do |field, value, saml_groups_path:, **|
            field = 'group_name' if field.eql?('name')
            query = field.eql?('group_name') ? {'q' => value} : {}
            api_v5.lookup_entity_by_field(entity: saml_groups_path, field: field, value: value, items_key: 'groups', query: query)['group_id']
          end
        end

        # admin > shared_inboxes|workgroups > members > create/list/modify/delete
        # (saml_groups CRUD is handled by crud_commands)
        %i[shared_inboxes workgroups].each do |res|
          define_action_method([:admin, res, :members, :list]) do |res_instance_path:, **|
            entity_list(api: api_v5, entity: "#{res_instance_path}/members", items_key: 'members')
          end

          define_action_method([:admin, res, :members, :modify]) do |res_instance_path:, member_id:, member:, **|
            entity_modify(api: api_v5, entity: "#{res_instance_path}/members", id: member_id, data: member)
          end

          define_action_method([:admin, res, :members, :delete]) do |res_instance_path:, **kwargs|
            entity_delete(api: api_v5, entity: "#{res_instance_path}/members", id: kwargs[:member_id])
          end

          define_action_method([:admin, res, :members, :create]) do |users:, access:, res_instance_path:, **|
            res_path = "#{res_instance_path}/members"
            resolved = resolve_member_user_ids(users)
            entity_create(api: api_v5, entity: res_path, data: {user: resolved.map { |u| {id: u, access: access} }})
          end
        end

        # admin > shared_inboxes|workgroups > invite_external_collaborator
        %i[shared_inboxes workgroups].each do |res|
          define_action_method([:admin, res, :invite_external_collaborator]) do |collaborator:, **kwargs|
            res_instance_path = "#{res}/#{kwargs[:"#{RES_SINGULAR[res]}_id"]}"
            result = api_v5.create("#{res_instance_path}/external_collaborator", collaborator)
            formatter.display_status(result['message'])
            Cli::Result::SingleObject.new(api_v5.lookup_entity_by_field(entity: "#{res_instance_path}/members", items_key: 'members', value: collaborator['email_address'], query: {}))
          end
        end

        # --- API ---

        # Faspex 5 API, built from CLI options on first use.
        # @return [Api]
        def api_v5
          return @api_v5 if @api_v5
          @api_v5 = Api.new(**Cli::Plugins::Oauth.kwargs_from_options(options))
          # in case user wants to use HTTPGW tell transfer agent how to get address
          transfer.httpgw_url_cb = lambda { @api_v5.read('account')['gateway_url'] }
          @api_v5
        end

        # Setup for package sub-commands that need an id: with a public link to a package, the id comes from the link.
        # Leaf setup runs before argument resolution: the declared package_id argument is then not read.
        # @return [Hash] ctx key: package_id, or empty (package_id is read from the command line)
        def setup_package_id(**)
          return {} unless api_v5.pub_link_context&.key?('package_id')
          {package_id: api_v5.pub_link_context['package_id']}
        end

        def action_packages_list(filter: nil, **)
          list, max_items, total = list_packages_with_filter(filter: filter)
          list = list[0, max_items] if max_items
          fields = %w[id title status sender.name recipients.0.name release_date total_bytes total_files]
          fields.delete('recipients.0.name') if %w[inbox inbox_history].include?(options.get_option(:box))
          fields.delete('sender.name') if %w[outbox outbox_history].include?(options.get_option(:box))
          Cli::Result::ObjectList.new(list, total: total, fields: fields)
        end

        def action_packages_delete(package_id:, **)
          ids = package_id.is_a?(Array) ? package_id : [package_id]
          Aspera.assert_array_all(ids, String, type: Cli::BadArgument) { 'Package id(s)' }
          # API returns 204, empty on success
          api_v5.call(
            operation:    'DELETE',
            subpath:      'packages',
            content_type: Mime::JSON,
            body:         {ids: ids},
            headers:      {'Accept' => Mime::JSON}
          )
          Cli::Result::Status.new('Package(s) deleted')
        end

        # --- handlers ---

        def action_health(**)
          nagios = Nagios.new
          begin
            data, http = Rest::Client.new(base_url: options.get_option(:url, mandatory: true))
              .read('health', ret: :both)
            data.each do |k, v|
              nagios.add_ok(k, v.to_s)
            end
            nagios.add_ok('version', http['X-IBM-Aspera']) if http['X-IBM-Aspera']
          rescue StandardError => e
            nagios.add_critical('core', e.to_s)
          end
          Cli::Result::ObjectList.new(nagios.status_list)
        end

        # Lookup a shared folder id by field/value.
        # Called via lookup: :lookup_shared_folder_id on the shared_folders > browse command.
        def lookup_shared_folder_id(field, value, **)
          all = api_v5.read('shared_folders')['shared_folders']
          matches = all.select { |i| i[field].eql?(value) }
          raise Cli::BadIdentifier.new('Shared folder', value, field: field, count: matches.length) unless matches.length.eql?(1)
          matches.first['id']
        end

        def action_shared_folders_browse(folder_path:, shared_folder_id:, **)
          all_shared_folders = api_v5.read('shared_folders')['shared_folders']
          node = all_shared_folders.find { |i| i['id'].eql?(shared_folder_id) }
          raise Cli::BadIdentifier.new('Shared folder', shared_folder_id) if node.nil?
          browse_folder("nodes/#{node['node_id']}/shared_folders/#{shared_folder_id}/browse", {}, folder_path: folder_path)
        end

        # invitations sub-handlers

        def action_invitations_create(invitation:, **)
          bulk_result(invitation, command: :create) do |params|
            endpoint = params.key?('recipient_name') ? 'public_invitations' : 'invitations'
            api_v5.create(endpoint, params)
          end
        end

        def action_gateway(parameters: {}, **)
          # Loaded on use: web server
          require_relative '../faspex4/gw_servlet'
          Faspex4::GWServlet.serve(parameters.symbolize_keys, type: Cli::BadArgument) do
            # evaluated before the server listens: invalid options fail at startup, and no lazy memo is shared by request threads
            api_v5
            ->(faspex_pkg_parameters) { faspex4_send_to_faspex5(faspex_pkg_parameters) }
          end
          Cli::Result::Status.new('Gateway terminated')
        end

        # Map Faspex 4 /send API to Faspex 5 package create
        # @param faspex_pkg_parameters [Hash] Faspex 4 package creation
        # @return [Hash] Transfer spec to upload the package files
        def faspex4_send_to_faspex5(faspex_pkg_parameters)
          faspex_pkg_delivery = faspex_pkg_parameters['delivery']
          package_data = {
            'title'      => faspex_pkg_delivery['title'],
            'note'       => faspex_pkg_delivery['note'],
            'recipients' => faspex_pkg_delivery['recipients'].map { |name| {'name'=>name} }
          }
          package = api_v5.create('packages', package_data)
          # TODO: option to send from remote source or httpgw
          transfer_spec = api_v5.call(
            operation:    'POST',
            subpath:      "packages/#{package['id']}/transfer_spec/upload",
            query:        {transfer_type: Api::TRANSFER_CONNECT},
            content_type: Mime::JSON,
            body:         {paths: [{'destination'=>'/'}]},
            headers:      {'Accept' => Mime::JSON}
          )
          transfer_spec.delete('authentication')
          transfer_spec
        end
        private :faspex4_send_to_faspex5

        def action_postprocessing(parameters: {}, **)
          require_relative 'faspex4_post_proc_servlet'
          Faspex4PostProcServlet.serve(parameters.symbolize_keys, type: Cli::BadArgument)
          Cli::Result::Status.new('Post-processing terminated')
        end
        ACCOUNT_TYPES = %w{local_user saml_user self_registered_user external_user}.freeze
        WORKGROUP_TYPES = %w{workgroup shared_inbox}.freeze
        CONTACT_TYPES = (WORKGROUP_TYPES + %w{distribution_list user external_user}).freeze
        PACKAGE_RECIPIENT_TYPES = %i{recipients private_recipients notified_on_upload notified_on_download notified_on_receipt}.freeze
        private_constant :ACCOUNT_TYPES, :CONTACT_TYPES, :PACKAGE_RECIPIENT_TYPES,
          :CRUD_NO_SHOW, :CRUD_NO_LIST
      end
    end
  end
end
