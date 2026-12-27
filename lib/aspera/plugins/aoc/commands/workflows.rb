# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../../schema/registry'
require_relative '../../../cli/result'
require_relative '../../../cli/error'
require_relative '../../../markdown'
require_relative '../../../rest'
require_relative '../../../assert'
require_relative '../api'
require_relative '../automation'
require_relative '../../../cli/plugins/base'

module Aspera
  module Plugins
    module Aoc
      class Commands < Cli::Plugins::Base
        # Commands `aoc automation`: workflows, their steps, actions and jobs, and the development guide
        module Workflows
          # Key of the schema of the AoC Automation API (see `plugin.yaml`)
          AUTOMATION_SCHEMA = 'automation'
          AUTOMATION_CRUD = {api: :@automation_api, body_component: AUTOMATION_SCHEMA}.freeze
          private_constant :AUTOMATION_CRUD

          class << self
            def included(base) = base.extend(ClassMethods)
          end

          # Methods of the class that includes this module: declaration of the commands
          module ClassMethods
            # Declare the commands under `automation`
            def automation_commands
              commands_under :automation do
                command :guide, description: 'AoC Automation Development Guide (from GitHub, no AoC connection needed)'
                command :workflows, description: 'Manage workflows', setup: :setup_automation_api
                command :instances, description: 'Manage workflow instances (jobs)', setup: :setup_automation_api
                command :steps, description: 'Manage workflow steps', setup: :setup_automation_api
                command :actions, description: 'Manage workflow actions', setup: :setup_automation_api

                commands_under :guide do
                  command :toc, description: 'List sections of the AoC Automation Development Guide: level, title, anchor',
                    arguments: [{name: :level, description: 'Deepest heading level listed (default: 3)', type: Integer, mandatory: false, default: 3}],
                    action: ->(level: 3, **) { automation_guide_toc(level) }
                  command :full, description: 'Display the whole AoC Automation Development Guide',
                    action: ->(**) { Cli::Result::Text.new(Automation.guide) }
                  command :section, description: 'Display one section of the guide (anchor given by `toc`)',
                    arguments: [{name: :anchor, description: 'Anchor of the section, listed by `guide toc`', type: String}],
                    action: ->(anchor:, **) { automation_guide_section(anchor) }
                end
                commands_under :workflows do
                  crud_commands(**AUTOMATION_CRUD, entity: 'workflows', items_key: 'workflows', query_component: AUTOMATION_SCHEMA)
                  command :details, description: 'Get full workflow structure with all steps and actions',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
                    action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(automation.details(workflow_id)) }
                  command :export, description: 'Export workflow definition to a portable structure',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
                    action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(automation.export(workflow_id)) }
                  command :import, description: 'Import workflow definition and create steps and actions',
                    arguments: [{name: :workflow, type: Hash, description: 'Workflow structure with steps and actions'}],
                    action: ->(workflow:, **) { Cli::Result::SingleObject.new(automation.import(workflow)) }
                  command :duplicate, description: 'Duplicate workflow and all its steps and actions',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier},
                                {name: :name, type: String, mandatory: false, default: nil, description: 'New workflow name'}],
                    action: ->(workflow_id:, name:, **) { Cli::Result::SingleObject.new(automation.duplicate(workflow_id, new_name: name)) }
                  command :launch, description: 'Launch a workflow',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
                    action: ->(workflow_id:, **) { Cli::Result::SingleObject.new(@automation_api.create("workflows/#{workflow_id}/launch", {})) }
                  command :update_state, description: 'Update state of workflow',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier},
                                {name: :state, description: 'State change of the workflow', type: Hash, schema: Schema::Registry.req_body(AUTOMATION_SCHEMA, 'workflows/{id}/update_state.put')}],
                    action: ->(workflow_id:, state:, **) { Cli::Result::SingleObject.new(@automation_api.update("workflows/#{workflow_id}/update_state", state)) }
                  command(
                    :cancel_instances, description: 'Cancel all jobs of workflow',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
                    action: lambda do |workflow_id:, **|
                      @automation_api.update("workflows/#{workflow_id}/cancel_instances", {})
                      Cli::Result::Status.new('canceled')
                    end
                  )
                  command(
                    :delete_instances, description: 'Delete all jobs of workflow',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}],
                    action: lambda do |workflow_id:, **|
                      @automation_api.delete("workflows/#{workflow_id}/delete_instances")
                      Cli::Result::Status.new('deleted')
                    end
                  )
                  command :action, description: 'Manage actions of workflow',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}]
                  command :permissions, description: 'Manage permissions of workflow',
                    arguments: [{name: :workflow_id, description: 'Workflow identifier', type: :identifier}]
                end
                # workflow_id is resolved by the parent command
                commands_under %i[workflows action] do
                  command :list,   description: 'List actions of all steps of workflow'
                  command :create, description: 'Add a step with one action at the end of workflow',
                    arguments: [{name: :action, description: 'Fields of the action of the new step', type: Hash, mandatory: false, default: {}, schema: Schema::Registry.req_body(AUTOMATION_SCHEMA, 'actions.post')}]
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
                    arguments: [{name: :workflow_permission, description: 'Fields of the new workflow permission', type: Hash, bulk: true, schema: Schema::Registry.req_body(AUTOMATION_SCHEMA, 'workflow_permissions.post')}],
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
                    arguments: [{name: :workflow_instance_id, description: 'Workflow instance identifier, or its UUID', type: :identifier}],
                    action: ->(workflow_instance_id:, **) { action_automation_instance_show(workflow_instance_id) }
                  command :cancel, description: 'Cancel workflow instance',
                    arguments: [{name: :workflow_instance_id, description: 'Workflow instance identifier', type: :identifier}],
                    action: ->(workflow_instance_id:, **) { Cli::Result::SingleObject.new(@automation_api.update("workflow_instances/#{workflow_instance_id}", {'status' => 'canceled'})) }
                end
                commands_under :steps do
                  crud_commands(**AUTOMATION_CRUD, entity: 'steps', operations: %i[create show modify delete])
                end
                commands_under :actions do
                  crud_commands(**AUTOMATION_CRUD, entity: 'actions', operations: %i[create show modify delete])
                end
              end
            end
          end

          private

          # Build automation API and store in @automation_api ivar.
          def setup_automation_api(**)
            change_api_scope(Api::Scope::ADMIN_USER)
            @automation_api = Rest::Client.new(**aoc_api.params, base_url: aoc_api.base_url.gsub('/api/', '/automation/'), paging: Rest::Paging::Offset.new(size: 1000))
            {}
          end

          # @return [Automation] Operations on workflows, with the API of `setup_automation_api`
          def automation = Automation.new(@automation_api)

          # automation > workflows > action > list
          def action_automation_workflows_action_list(workflow_id:, **)
            Cli::Result::ObjectList.new(automation.actions(workflow_id))
          end

          # automation > workflows > action > create
          def action_automation_workflows_action_create(workflow_id:, action:, **)
            Cli::Result::SingleObject.new(automation.add_action(workflow_id, action))
          end

          def action_automation_instance_show(instance_id)
            job = automation.find_instance(instance_id)
            raise Cli::BadIdentifier.new('Workflow instance', instance_id) if job.nil?
            Cli::Result::SingleObject.new(job)
          end

          def automation_guide_toc(level)
            Cli::Result::ObjectList.new(Markdown.toc(Automation.guide, max_level: level || 3), fields: %w[level title anchor])
          end

          def automation_guide_section(anchor)
            text = Markdown.extract_section(Automation.guide, anchor)
            Aspera.assert(!text.nil?, type: Cli::Error) { "Section not found: #{anchor}, use `toc` to list anchors" }
            Cli::Result::Text.new(text)
          end
        end
      end
    end
  end
end
