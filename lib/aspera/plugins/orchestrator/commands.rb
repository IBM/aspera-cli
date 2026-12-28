# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../cli/plugins/basic_auth'
require_relative '../../cli/special_values'
require_relative '../../nagios'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../environment'
require_relative '../../cli/security'
require_relative '../../oauth/client/json_credentials'
require_relative '../../transfer/spec'
require_relative '../../schema/registry'
require_relative '../../rest/aspera_errors'
require_relative '../../hash_ext'
require 'xmlsimple'
using Aspera::HashExt

module Aspera
  module Plugins
    module Orchestrator
      # Aspera Orchestrator
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::BasicAuth
        describe_option :url, 'URL of Orchestrator, e.g. https://orchestrator.example.com/aspera/orchestrator'
        describe_option :username, 'Orchestrator user'
        describe_option :password, 'Password of the Orchestrator user'

        # Key of the Orchestrator API in the schemas of the bundle (manifest)
        API_SCHEMA = 'orchestrator'
        STANDARD_PATH = '/aspera/orchestrator'
        TEST_ENDPOINT = 'api/remote_node_ping'
        # Name of the error handler of the Orchestrator API (registered below), for `Rest::Client.new(errors:)`
        ERROR_HANDLER = 'Orchestrator'
        # Raw Markdown of the workflow authoring documents
        DOC_BASE_URL = 'https://raw.githubusercontent.com/laurent-martin/aspera-orchestrator-plugins-doc/main/docs'
        # Short link to the development guide: tried first, so that the location of the document can change
        DOC_GUIDE_LINK = 'https://ibm.biz/aspera-orchestrator-book'
        # Documents of command `workflows development`: name => URLs, tried in order
        DOC_URLS = {
          guide:     [DOC_GUIDE_LINK, "#{DOC_BASE_URL}/orchestrator-development-guide.md"].freeze,
          templates: ["#{DOC_BASE_URL}/action-template-reference.md"].freeze,
          manual:    ["#{DOC_BASE_URL}/Orchestrator_Plugin_Manual.md"].freeze
        }.freeze
        # Description of the documents of command `workflows development`
        DOC_DESCRIPTIONS = {
          guide:     'Aspera Orchestrator Development Guide: concepts, designer, workflow files, recipes, plugins and portlets (large: use `toc` and `section`)',
          templates: 'Action Template Reference: template attributes, inputs and outputs of each action plugin',
          manual:    'Orchestrator Plugin Manual: functional description and setup of each plugin (large: use `toc` and `section`)'
        }.freeze
        # An unknown short link ends on a HTML page, but the documents are Markdown (they may start with a comment)
        HTML_PAGE = /\A\s*<(!doctype|html)/i
        # Default maximum level of headings in the table of contents: guide sections, one entry per plugin
        DOC_TOC_LEVELS = {
          guide:     3,
          templates: 2,
          manual:    3
        }.freeze
        # Sections of a plugin specification, listed by command `plugins spec show`
        SPEC_SECTIONS = %i[attributes inputs outputs].freeze
        # Fields of the list of plugins of command `plugins spec toc`
        SPEC_LIST_FIELDS = %w[name category version display_name manual_anchor].freeze
        # Text value that is a YAML document (Ruby objects serialized by Orchestrator)
        YAML_DUMP = /\A---\s/
        # Types of monitors of `list_monitors` (`monitor_type`) and of `monitor_snapshot` (path)
        MONITOR_TYPES = %i[workflow workorder folder node script].freeze
        MONITOR_SNAPSHOT_TYPES = %i[workflows workorders folders nodes scripts].freeze
        # Processes and commands of `control_process`
        PROCESS_TYPES = %i[engine monitor worker].freeze
        PROCESS_COMMANDS = %i[start stop kill].freeze
        # XML options for the status of processes (`processes_status` and `control_process`)
        PROCESSES_XML_OPTS = {'ForceArray' => %w[node process]}.freeze
        # Moves of `reorder_queued_item` and `bulk_reorder_queue`
        QUEUE_MOVES = %i[up down first last].freeze
        # `ManagedResource` of Orchestrator repeats key `id` in each resource
        RESOURCE_JSON_OPTS = {allow_duplicate_key: true}.freeze
        # Id segment of the path, for endpoints routed only as `api/<endpoint>/<id>` that do not use it
        ANY_ID = '0'
        # Login of the current user, for `list_tasks`
        SELF_USER = 'self'
        private_constant :STANDARD_PATH, :TEST_ENDPOINT, :DOC_BASE_URL, :DOC_GUIDE_LINK, :DOC_URLS, :DOC_DESCRIPTIONS, :HTML_PAGE, :DOC_TOC_LEVELS, :SPEC_SECTIONS, :SPEC_LIST_FIELDS, :YAML_DUMP,
          :MONITOR_TYPES, :MONITOR_SNAPSHOT_TYPES, :PROCESS_TYPES, :PROCESS_COMMANDS, :PROCESSES_XML_OPTS, :QUEUE_MOVES, :RESOURCE_JSON_OPTS, :ANY_ID, :SELF_USER

        class << self
          # @return [Hash,NilClass]
          def detect(address_or_url)
            address_or_url = "https://#{address_or_url}" unless address_or_url.match?(%r{^[a-z]{1,6}://})
            urls = [address_or_url]
            urls.push("#{address_or_url}#{STANDARD_PATH}") unless address_or_url.end_with?(STANDARD_PATH)
            error = nil
            urls.each do |base_url|
              next unless base_url.match?(%r{^https?://})
              api = Rest::Client.new(base_url: base_url, errors: [ERROR_HANDLER])
              data, http = api.read(TEST_ENDPOINT, query: {format: :json}, ret: :both)
              next unless data['remote_orchestrator_info']
              url = http.uri.to_s
              return {
                version: data['remote_orchestrator_info']['orchestrator-version'],
                url:     url[0..url.index(TEST_ENDPOINT) - 2]
              }
            rescue StandardError => e
              error = e
              Log.log.debug { "detect error: #{e}" }
            end
            raise error if error
            return
          end
        end

        # @param wizard  [Wizard] The wizard object
        # @param app_url [String] Tested URL
        # @return [Hash] :preset_value, :test_args
        def wizard(wizard, app_url)
          username = options.get_option(:username, mandatory: true)
          return {
            preset_ids:   [username],
            preset_value: {
              url:      app_url,
              username: username,
              password: options.get_option(:password, mandatory: true)
            },
            test_args:    'workflows list'
          }
        end

        option :apikey,      description: 'API key of the user (exclusive with password), requires username'
        option :auth_style,  description: 'Authentication style', allowed: %i[basic query token], default: :token
        option :ret_style,   description: 'Method to specify the expected response format ("Accept")', allowed: %i[header query path], default: :query
        option :result,      description: "Specify result value as: 'work_step:parameter'", deprecation: {last: '4.27.2', message: 'use keys `step` and `variable` of argument `execution` of `workflows start`'}
        option :synchronous, description: 'Wait for completion', allowed: Cli::Option::Type::BOOLEAN, deprecation: {last: '4.27.2', message: 'use key `synchronous` of argument `execution` of `workflows start`'}
        option :plugin_specs, description: 'URL or path of the plugin specifications (YAML) used by `plugins spec`', default: "#{DOC_BASE_URL}/plugins.yml"

        # Call orchestrator API (handles ret_style negotiation and XML parsing)
        # @param endpoint     [String]      the endpoint to call
        # @param body         [Hash, Array] the body to pass; also implies POST
        # @param content_type [String]      the body type (Mime::JSON or Mime::MULTIPART)
        # @param accept       [String]      the response type to request (Mime::JSON or Mime::XML), or nil
        # @param query        [Hash]        the arguments to pass as query parameters
        # @param xml_opts     [Hash]        options of `XmlSimple.xml_in` to parse an XML response
        # @param json_opts    [Hash]        options of `JSON.parse` to parse a JSON response
        # @param http         [Boolean]     if true, returns the HttpResponse, else
        def call_ao(endpoint, body: nil, content_type: Mime::JSON, accept: Mime::JSON, query: nil, xml_opts: {}, json_opts: {}, http: false)
          call_args = {operation: body.nil? ? 'GET' : 'POST', subpath: "api/#{endpoint}", ret: :both, query: {}, json_opts: json_opts}
          call_args.merge!(body: body, content_type: content_type) unless body.nil? # rubocop:disable Performance/RedundantMerge
          ret_style = options.get_option(:ret_style, mandatory: true)
          call_args[:query].merge!(query) unless query.nil?
          unless accept.nil?
            # 'json' or 'xml'
            short_type = accept.split('/').last
            case ret_style
            when :header
              call_args[:headers] = {'Accept' => accept}
            when :query
              call_args[:query][:format] = short_type
            when :path
              call_args[:subpath] = "#{call_args[:subpath]}.#{short_type}"
            else Aspera.error_unexpected_value(ret_style) { 'ret_style' }
            end
          end
          add_query = query_read_delete(schema: api_query_schema(endpoint, call_args[:operation]))
          call_args[:query].merge!(add_query.symbolize_keys) unless add_query.nil?
          data, resp = api_orch.call(**call_args)
          return resp if http
          result = accept.eql?(Mime::XML) ? XmlSimple.xml_in(resp.body, xml_opts) : data
          Log.dump(:data, result)
          return result
        end

        # Schema of the query parameters of an endpoint, in the OpenAPI description of Orchestrator (for `--query=help`)
        # @param endpoint  [String] Endpoint, with an id or not, e.g. `journal_files/journal`
        # @param operation [String] HTTP method
        # @return [String, nil] Schema path, or `nil` if the endpoint is not described
        def api_query_schema(endpoint, operation)
          name, id = endpoint.split('/', 2)
          paths = Schema::Registry.instance.reader(API_SCHEMA)['paths']
          # Orchestrator routes both `api/<name>` and `api/<name>/<id>`: prefer the form used
          candidates = ["api/#{name}", "api/#{name}/{id}"]
          candidates.reverse! unless id.nil?
          path = candidates.find { |candidate| paths.dig("/#{candidate}", operation.downcase) }
          path && Schema::Registry.query_params(API_SCHEMA, path, method: operation.downcase)
        end

        private :call_ao, :api_query_schema

        # --- DSL ---

        command :health,     description: 'Check Orchestrator API health'
        command :info,       description: 'Check that Orchestrator responds (ping)', action: ->(**) { Cli::Result::SingleObject.new(call_ao('remote_node_ping', accept: Mime::XML, xml_opts: {'ForceArray' => false})) }
        command :processes,  read_only: true, description: 'Show Orchestrator background process status', action: ->(**) { processes_result(call_ao('processes_status', accept: Mime::XML, xml_opts: PROCESSES_XML_OPTS)) }
        command :control,    description: 'Start, stop or kill the engine, the monitor or workers of Orchestrator, and show the process status',
          arguments: [
            {name: :process, description: 'Process to act on', type: Symbol, allowed: PROCESS_TYPES},
            {name: :operation, description: 'Action on the process', type: Symbol, allowed: PROCESS_COMMANDS},
            {name: :worker_ids, description: 'Comma-separated worker identifiers, for process worker', mandatory: false}
          ],
          action: ->(process:, operation:, worker_ids: nil, **) { processes_result(call_ao("control_process/#{process}", query: {command: operation, worker_id: worker_ids}.compact, accept: Mime::XML, xml_opts: PROCESSES_XML_OPTS)) }
        command :users,      description: 'Manage users'
        command :alerts,     description: 'Alerts of the categories the user is subscribed to'
        command :tasks,      description: 'Tasks: user inputs waiting for a user'
        command :monitors,   description: 'Monitors of workflows, work orders, folders, remote nodes and scripts'
        command :queues,     description: 'Managed queues'
        command :portlets,   description: 'Portlets of the web interface'
        command :pools,      description: 'Resource pools'
        command :journal,    description: 'Journal books'
        command :workorders, description: 'Manage work orders'
        command :worksteps,  description: 'Manage work steps'

        commands_under :alerts do
          command :list, description: 'List alerts (option query: `category`, `count_only`)',
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/alerts/{id}'),
            action: ->(**) { Cli::Result.auto(call_ao("alerts/#{ANY_ID}")) }
        end

        commands_under :tasks do
          command :list, description: 'List tasks waiting for a user (only an administrator can list the tasks of another user)',
            arguments: [{name: :user, description: 'User login or identifier (default: self)', mandatory: false, default: SELF_USER}],
            action: ->(user:, **) { Cli::Result::ObjectList.new(call_ao("list_tasks/#{URI.encode_uri_component(user)}")['tasks'] || []) }
          command :show, description: 'Show a task: its user inputs and its parameters. Id is a task id, or WO<work order id> with the step name when the work order has several',
            arguments: [
              {name: :task_id, description: 'Task identifier, or WO<WORK_ORDER_ID>'},
              {name: :step_name, description: 'Step name, when the work order has several user inputs', mandatory: false}
            ],
            action: ->(task_id:, step_name: nil, **) { Cli::Result::SingleObject.new(call_ao("task_details/#{task_id}", query: {step_name: step_name, Step_name: step_name}.compact)) }
          command :submit, description: 'Complete a task with values of its user inputs (all required inputs must be given)',
            arguments: [
              {name: :task_id, description: 'Task identifier', type: :identifier},
              {name: :inputs, description: 'Values of the user inputs, by name', type: Hash, schema: 'orchestrator:components.schemas.TaskUserInputs'}
            ],
            action: ->(task_id:, inputs:, **) { Cli::Result::SingleObject.new(call_ao("submit_task/#{task_id}", query: inputs.transform_keys { |name| :"outputs[#{name}]" })) }
        end

        commands_under :monitors do
          command :snapshot, read_only: true, description: 'Show status of monitors, of all types or of one type',
            arguments: [{name: :type, description: 'Type of monitor (default: all types)', type: Symbol, mandatory: false, allowed: MONITOR_SNAPSHOT_TYPES}],
            action: ->(type: nil, **) { Cli::Result::SingleObject.new(call_ao(type.nil? ? 'monitor_snapshot' : "monitor_snapshot/#{type}")['monitor']) }
          command :list, description: 'List monitors of a type: remote node monitors give the names of remote nodes',
            arguments: [{name: :type, description: 'Type of monitor', type: Symbol, allowed: MONITOR_TYPES}]
          command :activate, description: 'Activate a monitor',
            arguments: [{name: :type, description: 'Type of monitor', type: Symbol, allowed: MONITOR_TYPES}, {name: :monitor_id, description: 'Monitor identifier or portable identifier', type: :identifier}],
            action: ->(type:, monitor_id:, **) { Cli::Result::SingleObject.new(call_ao("activate_monitor/#{monitor_id}", query: {monitor_type: type})) }
          command :deactivate, description: 'Deactivate a monitor',
            arguments: [{name: :type, description: 'Type of monitor', type: Symbol, allowed: MONITOR_TYPES}, {name: :monitor_id, description: 'Monitor identifier or portable identifier', type: :identifier}],
            action: ->(type:, monitor_id:, **) { Cli::Result::SingleObject.new(call_ao("deactivate_monitor/#{monitor_id}", query: {monitor_type: type})) }
        end

        commands_under :portlets do
          command :list, description: 'List portlets with their version',
            action: ->(**) { Cli::Result::ObjectList.new(call_ao('portlet_version')['Portlet'] || []) }
          command :show, description: 'Show the version of a portlet',
            arguments: [{name: :portlet, description: 'Portlet name, as shown by `portlets list`'}],
            action: ->(portlet:, **) { Cli::Result::ObjectList.new(call_ao("portlet_version/#{URI.encode_uri_component(portlet)}")['Portlet'] || []) }
        end

        commands_under :users do
          command :create, description: 'Create a user',
            arguments: [{name: :user, description: 'Fields of the new user', type: Hash, schema: Schema::Registry.req_body(API_SCHEMA, 'api/create_user/{id}.post')}],
            action: ->(user:, **) { Cli::Result::Status.new(call_ao("create_user/#{ANY_ID}", body: user).dig('create_user', 'success').to_s) }
        end

        commands_under :queues do
          command :stats, read_only: true, description: 'Statistics of the execution queue of the engine',
            action: ->(**) { Cli::Result::SingleObject.new(call_ao("execution_queue_stats/#{ANY_ID}")) }
          command :list, description: 'List managed queues',
            action: ->(**) { Cli::Result::ObjectList.new(call_ao('queues_list').dig('Queues', 'queue') || []) }
          command :items, read_only: true, description: 'List items of a queue',
            arguments: [{name: :queue, description: 'Queue name'}],
            action: ->(queue:, **) { Cli::Result::ObjectList.new(call_ao("queued_items/#{URI.encode_uri_component(queue)}")['queued_items'] || []) }
          command :lookup, read_only: true, description: 'Find queued items, with option query: by item id, by item or by description (optionally in a queue)',
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/lookup_queued_item'),
            action: ->(**) { Cli::Result::ObjectList.new(call_ao('lookup_queued_item')['queued_items'] || []) }
          command :add, description: 'Add an item to a queue (priority, weight, description and tags with option query)',
            arguments: [{name: :queue, description: 'Queue name'}, {name: :item, description: 'Item to add to the queue'}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/queue_item/{id}'),
            action: ->(queue:, item:, **) { Cli::Result::SingleObject.new(call_ao("queue_item/#{URI.encode_uri_component(queue)}", query: {queued_item: item})) }
          command :move, description: "Move a queued item: #{QUEUE_MOVES.join(', ')}",
            arguments: [{name: :operation, description: 'Direction of the move', type: Symbol, allowed: QUEUE_MOVES}, {name: :item_id, description: 'Identifier of the queued item', type: :identifier}],
            action: ->(operation:, item_id:, **) { Cli::Result::ObjectList.new(call_ao('reorder_queued_item', query: {operation: operation, queued_item_id: item_id})['queued_items'] || []) }
          command :bulk_move, description: "Move several queued items (comma-separated ids): #{QUEUE_MOVES.join(', ')}",
            arguments: [{name: :operation, description: 'Direction of the move', type: Symbol, allowed: QUEUE_MOVES}, {name: :item_ids, description: 'Comma-separated identifiers of queued items'}],
            action: ->(operation:, item_ids:, **) { Cli::Result::ObjectList.new(call_ao('bulk_reorder_queue', query: {operation: operation, queued_item_ids: item_ids})['queued_items'].map { |entry| entry['queued_item'] }) }
          # Asks for XML: on success, the JSON response of this endpoint is a plain text that is not valid JSON
          command :delete, description: 'Delete a queued item',
            arguments: [{name: :queue, description: 'Queue name'}, {name: :item_id, description: 'Identifier of the queued item', type: :identifier}],
            action: ->(queue:, item_id:, **) { Cli::Result::Status.new(call_ao('delete_queued_item', query: {queue_name: queue, queued_item_id: item_id}, accept: Mime::XML, xml_opts: {'ForceArray' => false}).fetch('Success')) }
        end

        commands_under :pools do
          command :status, description: 'Show resources of a resource pool and their status',
            arguments: [{name: :pool_name, description: 'Name of the resource pool'}],
            action: ->(pool_name:, **) { Cli::Result::ObjectList.new(call_ao("pool_status/#{ANY_ID}", query: {name: pool_name}, json_opts: RESOURCE_JSON_OPTS)['ManagedResource'] || []) }
          command :add_resource, description: 'Add a resource to a resource pool (capacity and tags with option query)',
            arguments: [{name: :pool_name, description: 'Name of the resource pool'}, {name: :resource_name, description: 'Name of the resource'}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/add_resource/{id}'),
            action: ->(pool_name:, resource_name:, **) { Cli::Result::SingleObject.new(call_ao("add_resource/#{ANY_ID}", query: {pool_name: pool_name, resource_name: resource_name}, json_opts: RESOURCE_JSON_OPTS)['ManagedResource']) }
          command :resource_capacity, description: 'Change the capacity of a resource',
            arguments: [{name: :pool_name, description: 'Name of the resource pool'}, {name: :resource_name, description: 'Name of the resource'}, {name: :capacity, description: 'New capacity of the resource, a positive integer', type: Integer}],
            action: ->(pool_name:, resource_name:, capacity:, **) { Cli::Result::SingleObject.new(call_ao("edit_resource_capacity/#{capacity}", query: {pool_name: pool_name, resource_name: resource_name}, json_opts: RESOURCE_JSON_OPTS)['ManagedResource']) }
          command :capacity, description: 'Change the capacity of a resource pool',
            arguments: [{name: :pool_name, description: 'Name of the resource pool'}, {name: :capacity, description: 'New capacity of the pool, a positive integer', type: Integer}],
            action: ->(pool_name:, capacity:, **) { Cli::Result::ObjectList.new(call_ao("edit_pool_capacity/#{capacity}", query: {pool_name: pool_name}, json_opts: RESOURCE_JSON_OPTS)['ManagedResource']) }
          command :online, description: 'Take a resource online',
            arguments: [{name: :pool_name, description: 'Name of the resource pool'}, {name: :resource_name, description: 'Name of the resource'}],
            action: ->(pool_name:, resource_name:, **) { Cli::Result::SingleObject.new(call_ao("resource_online/#{ANY_ID}", query: {pool_name: pool_name, resource_name: resource_name})['ManagedResource']) }
          command :offline, description: 'Take a resource offline',
            arguments: [{name: :pool_name, description: 'Name of the resource pool'}, {name: :resource_name, description: 'Name of the resource'}],
            action: ->(pool_name:, resource_name:, **) { Cli::Result::SingleObject.new(call_ao("resource_offline/#{ANY_ID}", query: {pool_name: pool_name, resource_name: resource_name})['ManagedResource']) }
        end

        commands_under :journal do
          command :files, read_only: true, description: 'List files recorded in a journal book (filters with option query)',
            arguments: [{name: :book, description: 'Journal book name or identifier'}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/journal_files/{id}')
        end

        commands_under :plugins do
          command :list, description: 'List plugins with their version', action: ->(**) { Cli::Result::ObjectList.new(call_ao('plugin_version')['Plugin']) }
          command :reload, description: 'Reload a plugin (class name), or all enabled plugins',
            arguments: [{name: :plugin, description: 'Plugin class name (default: all enabled plugins)', mandatory: false}],
            action: ->(plugin: nil, **) { Cli::Result::SingleObject.new(call_ao('reload_plugin', query: {action_type: plugin}.compact)) }
          command :enable, description: 'Enable a plugin (class name), or all plugins. Orchestrator 4.1.6: never for a plugin imported with `import`, it deletes its folder',
            arguments: [{name: :plugin, description: 'Plugin class name (default: all plugins)', mandatory: false}],
            action: ->(plugin: nil, **) { Cli::Result::SingleObject.new(call_ao("enable_plugin/#{ANY_ID}", query: {action_type: plugin}.compact)) }
          command :import, description: 'Import and enable a plugin from an archive present on the Orchestrator host, readable by aspweb. Orchestrator 4.1.6: its migration files stay in the load folder, and prevent the next start',
            arguments: [{name: :file_path, description: 'Path of the plugin archive on the Orchestrator host'}],
            action: ->(file_path:, **) { Cli::Result::SingleObject.new(call_ao("import_plugin/#{ANY_ID}", query: {file: file_path})) }
          command :reload_set, description: 'Reload a set of plugins',
            arguments: [{name: :plugin_set, description: 'Plugins to reload', type: Hash, schema: 'orchestrator_opts:components.schemas.OrchestratorReloadPluginSet'}],
            action: ->(plugin_set:, **) { Cli::Result::SingleObject.new(call_ao('reload_plugin_set', body: plugin_set.transform_keys(&:to_sym))) }
          # Specifications of action plugins, read from GitHub (no access to Orchestrator)
          commands_under :spec, description: 'Specifications of action plugins, from GitHub (no access to Orchestrator)' do
            command :toc, description: 'List the plugins: name, category, version, display name, anchor of the section in the Plugin Manual (filter with option select)',
              action: ->(**) { plugin_spec_toc }
            command :show, description: "Show the specification of a plugin, with `manual_anchor` for `workflows development manual section`: whole, or one section (#{SPEC_SECTIONS.join(', ')})",
              arguments: [
                {name: :plugin, description: 'Plugin class name, as shown by `plugins spec toc`'},
                {name: :section, description: 'Section to show (default: whole specification)', type: Symbol, mandatory: false, allowed: SPEC_SECTIONS}
              ],
              action: ->(plugin:, section: nil, **) { plugin_spec_show(plugin, section) }
          end
        end

        commands_under :workflows do
          command :list, description: 'List all workflows'
          command :status,     description: 'Show running status of a workflow',
            arguments: [{name: :workflow_id, description: 'Workflow identifier, or ALL', type: :identifier}],
            action: ->(workflow_id:, **) { Cli::Result::ObjectList.new(call_ao(workflow_id.eql?(Cli::SpecialValues::ALL) ? 'workflows_status' : "workflows_status/#{workflow_id}")['workflows']['workflow']) }
          command :inputs,     read_only: true, description: 'Show input specification of a workflow',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(call_ao("workflow_inputs_spec/#{workflow_id}")['workflow_inputs_spec']) }
          command :details,    read_only: true, description: 'Show detailed running status of a workflow (period with option query: `start_date`, `end_date`)',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/workflow_details/{id}'),
            action: ->(workflow_id:, **) { Cli::Result::ObjectList.new(call_ao("workflow_details/#{workflow_id}")['workflows']['workflow']['statuses']) }
          command :start,      description: 'Start a workflow: create a work order (sync or async)',
            arguments: [
              {name: :workflow_id, description: 'Workflow identifier', type: :identifier},
              {name: :parameters, description: 'Input parameters, as shown by `workflows inputs`', type: Hash, mandatory: false, default: {}, schema: 'orchestrator_opts:components.schemas.OrchestratorInitiateParameters'},
              {name: :execution, description: 'Synchronous call, and output variable to return', type: Hash, mandatory: false, default: {}, schema: 'orchestrator_opts:components.schemas.OrchestratorWorkflowStart'}
            ]
          command :import,     description: 'Import a workflow from a file created by `workflows export`, local problems are reported as warnings (see `check_import`)',
            arguments: [
              {name: :file_path, description: 'Workflow file (.yml or .wkf)', complete: :file, access: :read},
              {name: :import, description: 'Target folder, publication and sub-workflow links', type: Hash, mandatory: false, default: {}, schema: 'orchestrator_opts:components.schemas.OrchestratorWorkflowImport'}
            ]
          command :check_import, description: 'Check a workflow file (no access to Orchestrator): rules that Orchestrator does not check on import, but that make the workflow fail to publish or to run',
            arguments: [{name: :file_path, description: 'Workflow file (.yml or .wkf)', complete: :file, access: :read}]
          command :find_constraints, description: 'List the conflicts and missing plugins of a workflow file present on the Orchestrator host, before `import_with_constraints`',
            arguments: [
              {name: :filename, description: 'Path of the workflow file on the Orchestrator host'},
              {name: :add_as_revision, description: 'Identifier of the workflow that gets a new revision', type: :identifier, mandatory: false}
            ]
          command :publish,    description: 'Publish a workflow',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            action: ->(workflow_id:, **) { Cli::Result::Status.new(call_ao('publish_workflow', body: {id: workflow_id}).eql?(true) ? 'published' : 'not published') }
          command :import_with_constraints, description: 'Import a workflow file present on the Orchestrator host, with resolution of conflicts',
            arguments: [{name: :payload, description: 'File to import, and resolution of its conflicts', type: Hash, schema: 'orchestrator_opts:components.schemas.OrchestratorImportWithConstraints'}]
          command :export,     description: 'Export a workflow: display it, or save it with its dependencies',
            arguments: [
              {name: :workflow_id, description: 'Workflow identifier', type: :identifier},
              {name: :export, description: 'Options of the export', type: Hash, mandatory: false, default: {}, schema: 'orchestrator_opts:components.schemas.OrchestratorWorkflowExport'}
            ]
          command :workorders, read_only: true, description: 'List work orders of a workflow (filters with option query)',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/work_orders_list/{id}'),
            action: ->(workflow_id:, **) { Cli::Result::ObjectList.new(call_ao("work_orders_list/#{workflow_id}")['work_orders']) }
          # Documentation for workflow development, read from GitHub (no access to Orchestrator)
          commands_under :development, description: 'Documentation for workflow development, from GitHub (no access to Orchestrator): choose a document' do
            DOC_URLS.each_key do |document|
              command document, description: DOC_DESCRIPTIONS[document]
              commands_under document do
                command :toc, description: "List the sections of the document: level, title, anchor (headings up to level #{DOC_TOC_LEVELS[document]}, or argument level)",
                  arguments: [{name: :level, description: 'Maximum level of headings listed', type: Integer, mandatory: false}],
                  action: ->(level: nil, **) { development_toc(document, level) }
                command :full, description: 'Display the whole document',
                  action: ->(**) { Cli::Result::Text.new(development_document(document)) }
                command :section, description: 'Display one section of the document (anchor given by `toc`)',
                  arguments: [{name: :name, description: 'Anchor of the section, as shown by `toc`'}],
                  action: ->(name:, **) { development_section(document, name) }
              end
            end
          end
          command :outputs,    read_only: true, description: 'Show output specification of a workflow',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            action: ->(workflow_id:, **) { Cli::Result::ObjectList.new(call_ao("workflow_outputs_spec/#{workflow_id}")['workflow_outputs_spec']['output']) }
          command :parents,    read_only: true, description: 'List published workflows that use a sub-workflow',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            action: ->(workflow_id:, **) { Cli::Result::ValueList.new(call_ao("list_by_subworkflow/#{workflow_id}")['parent_workflows'] || [], name: 'workflow') }
          command :steps,      read_only: true, description: 'List steps of a type (plugin class, e.g. CustomRuby) in published workflows, with their work orders',
            arguments: [{name: :step_type, description: 'Step type (plugin class name), e.g. CustomRuby'}],
            action: ->(step_type:, **) { Cli::Result::ObjectList.new(call_ao("retrieve_steps/#{ANY_ID}", query: {type: step_type})) }
          command :test_step,  description: 'Launch the test cases of workflow steps: returns the id of the test run (`synchronous`, `step`, `case` with option query)',
            arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/test_step/{id}'),
            action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(call_ao("test_step/#{workflow_id}")) }
          command :test_status, read_only: true, description: 'Show the status of a test run launched by `test_step`',
            arguments: [{name: :test_run_id, description: 'Test run identifier, returned by `workflows test_step`'}],
            action: ->(test_run_id:, **) { Cli::Result::SingleObject.new(call_ao("test_step_status/#{test_run_id}")) }
        end

        commands_under :workorders do
          command :status, description: 'Show status of a work order',
            arguments: [{name: :workorder_id, description: 'Work order identifier', type: :identifier}],
            action: ->(workorder_id:, **) { Cli::Result::SingleObject.new(call_ao("work_order_status/#{workorder_id}")['work_order']) }
          command :worksteps, read_only: true, description: 'List work steps of a work order (not the steps of its sub-workflows)',
            arguments: [{name: :workorder_id, description: 'Work order identifier', type: :identifier}]
          command :cancel, description: 'Cancel a work order (option query: `force`)',
            arguments: [{name: :workorder_id, description: 'Work order identifier', type: :identifier}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/work_order_cancel/{id}'),
            action: ->(workorder_id:, **) { Cli::Result::SingleObject.new(call_ao("work_order_cancel/#{workorder_id}")['work_order']) }
          command :reset,  description: 'Reset a work order',
            arguments: [{name: :workorder_id, description: 'Work order identifier', type: :identifier}],
            action: ->(workorder_id:, **) { Cli::Result::SingleObject.new(call_ao("work_order_reset/#{workorder_id}")['work_order']) }
          command :output, read_only: true, description: 'Show output of a work order (filters with option query: `step_name`, `variable_name`)',
            arguments: [{name: :workorder_id, description: 'Work order identifier', type: :identifier}],
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/work_order_output/{id}'),
            action: ->(workorder_id:, **) { Cli::Result::ObjectList.new(call_ao("work_order_output/#{workorder_id}", accept: Mime::XML, xml_opts: {'ForceArray' => %w[variable], 'SuppressEmpty' => nil})['variable']) }
          command :delete, description: 'Delete a work order and its dependents',
            arguments: [{name: :workorder_id, description: 'Work order identifier', type: :identifier}],
            action: ->(workorder_id:, **) { Cli::Result::Status.new(call_ao("work_order_destroy/#{workorder_id}").strip) }
          command :stats, read_only: true, description: 'Statistics of work orders: of the last 30 days, or of one day (filters `workflow_id`, `label`, `date` with option query)',
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/work_order_stats/{id}'),
            action: ->(**) { statistics_result(call_ao("work_order_stats/#{ANY_ID}")) }
        end

        commands_under :worksteps do
          command :status, description: 'Show status of a work step',
            arguments: [{name: :workstep_id, description: 'Work step identifier', type: :identifier}]
          command :cancel, description: 'Cancel a work step',
            arguments: [{name: :workstep_id, description: 'Work step identifier', type: :identifier}],
            action: ->(workstep_id:, **) { Cli::Result::SingleObject.new(call_ao("work_step_cancel/#{workstep_id}")) }
          command :reset, description: 'Restart the work order from a work step (several work steps: comma-separated ids)',
            arguments: [{name: :workstep_id, description: 'Work step identifier, or comma-separated identifiers', type: :identifier}],
            action: ->(workstep_id:, **) { Cli::Result.auto(call_ao("workstep_reset/#{workstep_id}")) }
          command :stats, read_only: true, description: 'Statistics of work steps: of the last 30 days, or of one day (filters `workflow_id`, `step_id`, `step_type`, `date` with option query)',
            query_schema: Schema::Registry.query_params(API_SCHEMA, 'api/work_step_stats/{id}'),
            action: ->(**) { statistics_result(call_ao("work_step_stats/#{ANY_ID}")) }
        end

        # Statistics are a list, or a message in `text/plain` when there is none
        # @param stats [Array<Hash>, String]
        def statistics_result(stats)
          stats.is_a?(String) ? Cli::Result::Status.new(stats) : Cli::Result::ObjectList.new(stats)
        end

        # --- API ---

        # Orchestrator REST API, built from CLI options on first use.
        # @return [Rest::Client]
        def api_orch
          return @api_orch if @api_orch
          base_url = options.get_option(:url, mandatory: true)
          style = options.get_option(:auth_style, mandatory: true)
          apikey = options.get_option(:apikey)
          username = options.get_option(:username)
          password = options.get_option(:password)
          Aspera.assert(apikey.nil? || password.nil?, type: Cli::BadArgument) { 'apikey and password are mutually exclusive' }
          Aspera.assert(!username.nil? && !(apikey.nil? && password.nil?), type: Cli::BadArgument) { 'provide username with either password or apikey' }

          auth_params =
            case style
            when :basic
              Aspera.assert(apikey.nil?, type: Cli::BadArgument) { 'basic auth style cannot be used with apikey, use token or query' }
              {
                type:     :basic,
                username: username,
                password: password
              }
            when :query
              {type: :url, url_query: {'login' => username}.merge(apikey ? {'api_key' => apikey} : {'password' => password})} # HashiCorpIgnore
            when :token
              {
                type:         :oauth2,
                grant_method: :json_credentials,
                base_url:     base_url,
                path_token:   'api/login',
                token_field:  'token',
                json:         {username: username}.merge(apikey ? {api_key: apikey} : {password: password}) # HashiCorpIgnore
              }
            else Aspera.error_unexpected_value(style)
            end
          @api_orch = Rest::Client.new(
            base_url: base_url,
            auth:     auth_params,
            errors:   [ERROR_HANDLER]
          )
        end

        def action_health(**)
          nagios = Nagios.new
          begin
            info = call_ao('remote_node_ping', accept: Mime::XML, xml_opts: {'ForceArray' => false})
            nagios.add_ok('api', 'accessible')
            nagios.check_product_version('api', 'orchestrator', info['orchestrator-version'])
          rescue StandardError => e
            nagios.add_critical('node api', e.to_s)
          end
          Cli::Result::ObjectList.new(nagios.status_list)
        end

        # Processes of all nodes
        # @param status [Hash] Response of `processes_status` or `control_process` (XML)
        def processes_result(status)
          Cli::Result::ObjectList.new(status['node'].flat_map { |node| node['process'] })
        end

        # Monitors of work orders are wrapped in `monitor-workorder`
        def action_monitors_list(type:, **)
          monitors = call_ao("list_monitors/#{ANY_ID}", query: {monitor_type: type})
          Cli::Result::ObjectList.new(monitors.map { |monitor| monitor.is_a?(Hash) && monitor.size.eql?(1) && monitor.key?('monitor-workorder') ? monitor['monitor-workorder'] : monitor })
        end

        # Files of the packages, and files without package, with the name of their package
        def action_journal_files(book:, **)
          report = call_ao("journal_files/#{URI.encode_uri_component(book)}")
          files = Array(report['Packages']).flat_map { |package| Array(package['files']).map { |file| {'package' => package['name']}.merge(file) } }
          Cli::Result::ObjectList.new(files + Array(report['Files']))
        end

        # Fields of the work step that Orchestrator returns as YAML dumps of its Ruby objects (`prerequisites`, `work_outputs`...)
        # are removed: they are not readable, and the inputs and outputs are also given as `inputs` and `outputs`.
        def action_worksteps_status(workstep_id:, **)
          status = call_ao("work_step_status/#{workstep_id}")
          status['work_step']&.reject! { |_name, value| value.is_a?(String) && value.match?(YAML_DUMP) }
          Cli::Result::SingleObject.new(status)
        end

        # Work steps of a work order, without the fields that are YAML dumps (see `action_worksteps_status`).
        # Empty until the work order has created its steps.
        def action_workorders_worksteps(workorder_id:, **)
          steps = Array(call_ao("work_order_status/#{workorder_id}")['work_steps'])
          steps.each { |step| step.reject! { |_name, value| value.is_a?(String) && value.match?(YAML_DUMP) } }
          Cli::Result::ObjectList.new(steps)
        end

        # 2.1/2.2 Initiate a workorder (async / synchronous)
        def action_workflows_list(**)
          Cli::Result::ObjectList.new(
            call_ao('workflows_list')['workflows']['workflow'],
            fields: %w[id portable_id name folder_id published_status published_revision_id latest_revision_id last_modification]
          )
        end

        # The documents of `workflows development` are read from GitHub: does not require access to Orchestrator
        # @param document [Symbol] One of DOC_URLS keys
        # @return [String] Markdown
        def development_document(document)
          require_relative '../../uri_reader'
          UriReader.read_first(DOC_URLS[document], what: "document #{document}") do |text|
            Aspera.assert(!HTML_PAGE.match?(text), type: Cli::Error) { 'HTML page instead of Markdown' }
            text
          end
        end

        # @param level [Integer, nil] Maximum level of headings of the table of contents (default per document)
        def development_toc(document, level)
          require_relative '../../markdown'
          Cli::Result::ObjectList.new(Markdown.toc(development_document(document), max_level: level || DOC_TOC_LEVELS[document]), fields: %w[level title anchor])
        end

        # @param anchor [String] Anchor of the section, see `toc`
        def development_section(document, anchor)
          require_relative '../../markdown'
          text = Markdown.extract_section(development_document(document), anchor)
          Aspera.assert(!text.nil?, type: Cli::Error) { "Section not found: #{anchor}, use `toc` to list anchors" }
          Cli::Result::Text.new(text)
        end

        # Specifications of action plugins, read from GitHub, or from option `plugin_specs`: does not require access to Orchestrator
        # @return [Hash] Class name of plugin => attributes, inputs, outputs
        def plugin_specs
          return @plugin_specs if @plugin_specs
          require_relative '../../uri_reader'
          require_relative '../../yaml'
          url = options.get_option(:plugin_specs, mandatory: true)
          # A local file chosen by the client: same rules as `@file:`
          local_file = UriReader.local_path(url)
          specs = Yaml.safe_load(local_file.nil? ? UriReader.read(url) : Cli::Security.instance.read_file(local_file))
          Aspera.assert_type(specs, Hash, type: Cli::Error) { 'plugin specifications' }
          @plugin_specs = specs
        end

        def plugin_spec_toc
          Cli::Result::ObjectList.new(plugin_specs.map { |name, spec| {'name' => name}.merge(spec.except(*SPEC_SECTIONS.map(&:to_s), 'notes')) }, fields: SPEC_LIST_FIELDS)
        end

        # @param plugin  [String] Class name of the plugin (case insensitive)
        # @param section [Symbol, nil] One of SPEC_SECTIONS, or nil for the whole specification
        def plugin_spec_show(plugin, section)
          specs = plugin_specs
          name = specs.keys.find { |key| key.casecmp?(plugin) }
          if name.nil?
            similar = specs.keys.select { |key| key.downcase.include?(plugin.downcase) }
            raise Cli::BadArgument, "Unknown plugin: #{plugin}#{", similar: #{similar.join(', ')}" unless similar.empty?}, use `plugins spec toc` to list plugins"
          end
          return Cli::Result::SingleObject.new({'name' => name}.merge(specs[name])) if section.nil?
          Cli::Result::ObjectList.new(specs[name][section.to_s].map { |key, value| {'name' => key}.merge(value) })
        end

        # Without dependencies, the workflow file (YAML) is displayed.
        # With dependencies, the package (binary) is saved in the destination folder.
        def action_workflows_export(workflow_id:, export:, **)
          dependencies = export.transform_keys(&:to_s)['dependencies'].eql?(true)
          # Orchestrator exports dependencies for any value of the parameter
          begin
            resp = call_ao("export_workflow/#{workflow_id}", accept: nil, query: dependencies ? {export_with_dependencies: true} : nil, http: true)
          rescue Rest::CallError
            # Orchestrator 4.1.6 fails to build the package of some workflows (it is written in the folder it packs)
            Log.log.warn('Export with dependencies failed: export the workflow and each sub-workflow without dependencies instead') if dependencies
            raise
          end
          return Cli::Result::Text.new(resp.body) unless dependencies
          disposition = resp['Content-Disposition']
          file_name = disposition && Rest.parse_header(disposition)[:parameters][:filename]
          # The name comes from the server, the folder from the client
          file_name = Environment.plain_filename(File.basename(file_name || "Workflow_#{workflow_id}.wkf"))
          file_path = Cli::Security.instance.writable_path(File.join(transfer.destination_folder(Aspera::Transfer::Spec::DIRECTION_RECEIVE), file_name))
          File.binwrite(file_path, resp.body)
          Cli::Result::Status.new("Saved to: #{file_path}")
        end

        # Check of a workflow file, for problems that Orchestrator does not detect on import: it imports an invalid workflow, which then fails to publish or to run.
        # This is the only place that knows how the check is done: it is done locally, because Orchestrator has no such API.
        # When it has one (same request as `import_workflow`), replace the body by a call, e.g.
        # `call_ao('check_workflow', body: [['import_file', content, {filename: file_name}], ['import_file_name', file_name]], content_type: Mime::MULTIPART)`
        # The response is a Hash, see {WorkflowChecker}.
        # Templates and inputs of steps are checked with the specifications of plugins (see `plugins spec show`), when they can be read.
        # @param file_name [String] Name of the workflow file (`.yml` or `.wkf`)
        # @param content   [String] Bytes of the file
        # @return [Hash] `valid` (Boolean), `file_name`, `issues` (list of Hash: `severity`, `code`, `file`, `path`, `message`)
        def check_workflow(file_name, content)
          require_relative 'workflow_checker'
          specs = nil
          specs_error = nil
          begin
            specs = plugin_specs
          rescue StandardError => e
            specs_error = e.message
          end
          response = WorkflowChecker.check(file_name: file_name, content: content, specs: specs)
          unless specs_error.nil?
            response['issues'].push({
              'severity' => 'warning',
              'code'     => 'plugins.specs_unavailable',
              'path'     => 'templates',
              'message'  => "plugin specifications not read (#{specs_error}): templates and inputs of steps are not checked"
            })
          end
          response
        end

        # The argument `file_path` is a local path read by the command (`access: :read`): checked against the security level when it is read.
        # @param file_path [String] Workflow file
        # @return [Result] The issues found, or a status if none
        def action_workflows_check_import(file_path:, **)
          response = check_workflow(File.basename(file_path), File.binread(file_path))
          return Cli::Result::Status.new('no problem found') if response['issues'].empty?
          Cli::Result::ObjectList.new(response['issues'], fields: %w[severity code file path message])
        end

        # Conflicts and missing plugins found by Orchestrator, as one row per name to resolve.
        # Orchestrator does not check that the file exists: for a wrong path, it returns the same empty result as for a file without conflict.
        # @return [Hash{String=>Object}] Items returned by Orchestrator, by name (`subwf constraints`, `missing plugins`...)
        def server_constraints(filename, add_as_revision = nil)
          list = call_ao('find_constraints', query: {file: filename, wf_id: add_as_revision}.compact)
          Aspera.assert_type(list, Array, type: Cli::Error) { 'response of find_constraints' }
          list.grep(Hash).reduce({}, :merge)
        end

        # Keys of the conflicts in Orchestrator response => keys of the argument of `import_with_constraints`
        CONSTRAINT_KEYS = {
          'subwf constraints'           => 'subwf_constraints',
          'action template constraints' => 'action_template_constraints',
          'remote node constraints'     => 'remote_node_constraints'
        }.freeze
        private_constant :CONSTRAINT_KEYS

        def action_workflows_find_constraints(filename:, add_as_revision: nil, **)
          found = server_constraints(filename, add_as_revision)
          rows = CONSTRAINT_KEYS.flat_map do |api_key, key|
            (found[api_key] || {}).map { |name, choices| {'type' => key, 'name' => name, 'choices' => choices} }
          end
          Array(found['missing plugins']).each do |name|
            rows.push({'type' => 'missing_plugins', 'name' => name, 'choices' => 'auto_enable_missing_plugins: true'})
          end
          return Cli::Result::Status.new('no conflict found (Orchestrator gives the same answer if the file does not exist)') if rows.empty?
          Cli::Result::ObjectList.new(rows, fields: %w[type name choices])
        end

        # Orchestrator fails or decides silently in these cases, which the web interface prevents:
        # - plugins to enable but `auto_enable_missing_plugins` not true: the import fails with an internal error
        # - resolution given for some conflicts only: the others are imported as copies, without error
        # @param payload [Hash] Argument of `import_with_constraints`, with string keys
        def check_import_constraints(payload)
          found = server_constraints(payload['filename'], payload['add_as_revision'])
          problems = []
          missing = Array(found['missing plugins'])
          problems.push("plugins are not enabled: #{missing.join(', ')}, set auto_enable_missing_plugins to true") unless missing.empty? || payload['auto_enable_missing_plugins'].eql?(true)
          CONSTRAINT_KEYS.each do |api_key, key|
            chosen = payload[key]
            next if chosen.nil? || chosen.empty?
            unresolved = (found[api_key] || {}).keys - chosen.keys.map(&:to_s)
            problems.push("#{key} not resolved for: #{unresolved.join(', ')} (see `workflows find_constraints`)") unless unresolved.empty?
          end
          raise Cli::BadArgument, "Import refused: #{problems.join('; ')}" unless problems.empty?
        end

        # The file is read by the command and uploaded as a multipart form: the argument `file_path` is a local path (`access: :read`),
        # checked against the security level when it is read (`ascli` reads the file, so it is restricted like any local read, not like a transfer).
        # @param import [Hash] Options: `folder_id`, `publish`, `link_to_subworkflows`
        def action_workflows_import(file_path:, import: {}, **)
          import = import.transform_keys(&:to_s)
          file_name = File.basename(file_path)
          content = File.binread(file_path)
          check_workflow(file_name, content)['issues'].each do |issue|
            Log.log.warn { "#{issue['severity']}: #{[issue['file'], issue['path']].compact.join(' ')}: #{issue['message']} (#{issue['code']})" }
          end
          form = [
            ['import_file', content, {filename: file_name}],
            ['import_file_name', file_name]
          ]
          form.push(['folder_id', import['folder_id'].to_s]) if import.key?('folder_id')
          # `false` overrides the server option `publish_api_imported_workflow`
          form.push(['publish_workflow', import['publish'].to_s]) if import.key?('publish')
          # Orchestrator takes any value as true
          form.push(%w[link_to_subworkflows true]) if import['link_to_subworkflows'].eql?(true)
          result = call_ao('import_workflow', body: form, content_type: Mime::MULTIPART)
          # Other responses: nothing was imported
          if result.key?('plugins')
            raise Cli::Error, "Plugins could not be enabled: #{Array(result['plugins']).join(', ')}" \
              "#{" (missing dependencies: #{Array(result['missing_deps']).join(', ')})" unless Array(result['missing_deps']).empty?}"
          end
          if result.key?('dependencies')
            dependencies = result['dependencies'].values.flatten.filter_map { |d| "#{d['entity']} #{d['id_value']}" if d.is_a?(Hash) }
            raise Cli::Error, "Workflow dependencies are not included in the file (export with dependencies to a .wkf file): #{dependencies.uniq.join(', ')}"
          end
          Cli::Result::SingleObject.new(result['workflow'])
        end

        # Items of the array expected by `import_with_constraints`, in this order: argument key => API key
        IMPORT_CONSTRAINT_ITEMS = {
          'filename'                    => 'filename',
          'add_as_revision'             => 'add as revision',
          'subwf_constraints'           => 'subwf constraints',
          'action_template_constraints' => 'action template constraints',
          'remote_node_constraints'     => 'remote node constraints',
          'auto_enable_missing_plugins' => 'Auto-enable missing plugins?'
        }.freeze
        private_constant :IMPORT_CONSTRAINT_ITEMS

        # The API expects an array of single-key objects, in a fixed order
        def action_workflows_import_with_constraints(payload:, **)
          payload = payload.transform_keys(&:to_s)
          check_import_constraints(payload)
          body = IMPORT_CONSTRAINT_ITEMS.map { |key, api_key| {api_key => payload.fetch(key) { key.end_with?('_constraints') ? {} : nil }} }
          Cli::Result::SingleObject.new(call_ao('import_with_constraints', body: body)['workflow'])
        end

        # Keys of argument `execution` of `workflows start`
        WORKFLOW_START_KEYS = %w[synchronous step variable].freeze
        private_constant :WORKFLOW_START_KEYS

        def action_workflows_start(workflow_id:, parameters:, execution:, **)
          execution = execution.transform_keys(&:to_s)
          unknown = execution.keys - WORKFLOW_START_KEYS
          Aspera.assert(unknown.empty?, type: Cli::BadArgument) { "Unknown keys in execution: #{unknown.join(', ')}, expected: #{WORKFLOW_START_KEYS.join(', ')}" }
          # Deprecated options, used when key not provided
          execution['synchronous'] = options.get_option(:synchronous) unless execution.key?('synchronous')
          result_location = options.get_option(:result)
          unless result_location.nil? || execution.key?('step') || execution.key?('variable')
            fields = result_location.split(':')
            Aspera.assert(fields.length == 2, type: Cli::BadArgument) { "Expects: work_step:result_name : #{result_location}" }
            execution['step'], execution['variable'] = fields
          end
          # POST /api/initiate with JSON body {workflow_id:, external_parameters:}
          json_body = {workflow_id: workflow_id.to_i, external_parameters: parameters}
          # control params passed as query string (not part of the spec requestBody)
          query_params = {}
          Aspera.assert_type(execution['synchronous'], NilClass, *Cli::BoolValue::TYPES, type: Cli::BadArgument) { 'synchronous' }
          query_params[:synchronous] = true if execution['synchronous'].eql?(true)
          # expected result for synchro call ?
          if execution.key?('step') || execution.key?('variable')
            Aspera.assert(execution['step'].is_a?(String) && execution['variable'].is_a?(String), type: Cli::BadArgument) { 'Both step and variable are required' }
            query_params[:explicit_output_step] = execution['step']
            query_params[:explicit_output_variable] = execution['variable']
            # implicitly, call is synchronous
            query_params[:synchronous] = true
          end
          # Work order information, or value of the explicit output (any JSON value)
          Cli::Result.auto(call_ao('initiate', body: json_body, query: query_params.empty? ? nil : query_params))
        end
      end
      # Errors of the Orchestrator API (`processing_error`), with code 200, or 404 when `strict_api_validation`, 401 or 403:
      # - XML: `<error time=".." action=".." id="..">message</error>`
      # - JSON: `{"error":{"action":..,"time":..,"id":..,"description":"message"}}`
      # Work order not started (code 400) or failed (code `on_error_return_code` or `on_failed_return_code` of `initiate`):
      # `{"work_order":{"status_details":..},"missing_parameters":[..]}`
      # The message of an exception of Orchestrator ends with its backtrace (`Exception#full_message`), removed by `ErrorAnalyzer`.
      XML_ERROR_ROOT = /\A<\?xml[^>]*\?>\s*<error[\s>]/
      private_constant :XML_ERROR_ROOT
      Rest::ErrorAnalyzer.instance.add_handler(Commands::ERROR_HANDLER) do |context|
        data = context[:data]
        success = Rest::ErrorAnalyzer.success?(context)
        if data.is_a?(String) && data.start_with?('<?xml')
          # With code 2XX, only the root element `error` is an error
          next if success && !data.match?(XML_ERROR_ROOT)
          parsed = XmlSimple.xml_in(data, {'ForceArray' => false}) rescue nil
          next unless parsed.is_a?(Hash) && parsed['content'].is_a?(String)
          next {messages: [parsed['content'].gsub(/\A"|"\z/, '')], details: Rest::ErrorAnalyzer.details(parsed, ['content'])}
        end
        next unless data.is_a?(Hash)
        error = data['error']
        next {messages: [error['description']], details: Rest::ErrorAnalyzer.details(error, ['description'])} if error.is_a?(Hash) && error['description'].is_a?(String)
        next if success || !data['work_order'].is_a?(Hash)
        {messages: [data['work_order']['status_details']] + Array(data['missing_parameters']).map { |param| "missing parameter: #{param}" }}
      end
    end
  end
end

# 17.Persist custom data
# 18.Fetch queued items from queue
# 20.List Task for a User
# 21. Fetch Task details
# 22. Submit Task
# 23. Control Process
# engine monitor worker
# 24. Lookup Queued Item
# 25. Reorder Queued Items
# 26. Bulk Reorder Queued Items
# 27. Queue Item (Add an item to a Queue)
#
# Required Input:
# Optional Input:
# 28.List all queues
# 29. Portlet Version
# 30. Plugin Version
# 31. Restart Work Order from a Step
# 32. Delete element from a Managed Queue
#
