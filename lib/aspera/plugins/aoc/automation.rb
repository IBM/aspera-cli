# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../log'
require_relative '../../rest/list'
require_relative '../../uri_reader'

module Aspera
  module Plugins
    module Aoc
      # Workflows of AoC Automation.
      # A workflow has ordered steps (`step_order`), a step has ordered actions (`action_order`).
      class Automation
        GUIDE_URLS = [
          'https://raw.githubusercontent.com/laurent-martin/aspera-orchestrator-plugins-doc/main/docs/aoc/aoc-automation-development-guide.md'
        ].freeze
        # Reference to an action output in a string: step_id_<STEP>.action_id_<ACTION>
        ACTION_OUTPUT_REFERENCE = /step_id_((?>[^.\s{}"']{1,256}))\.action_id_((?>[^.\s{}"']{1,256}))/
        private_constant :GUIDE_URLS, :ACTION_OUTPUT_REFERENCE

        class << self
          # @return [String] Development guide, in markdown (from GitHub, no connection to AoC)
          def guide
            UriReader.read_first(GUIDE_URLS, what: 'AoC Automation Development Guide')
          end
        end

        # @param api [Rest::Client] AoC Automation API
        def initialize(api)
          @api = api
        end

        # @return [Array<Hash>] Actions of all steps of a workflow, in order
        def actions(workflow_id)
          workflow = @api.read("workflows/#{workflow_id}")
          Array(workflow['step_order']).flat_map do |step_id|
            step = @api.read("steps/#{step_id}")
            Array(step['action_order']).map { |action_id| @api.read("actions/#{action_id}") }
          end
        end

        # Add a step with one action at the end of a workflow
        # @param action [Hash] Default type is `manual`
        # @return [Hash] The new action
        def add_action(workflow_id, action)
          workflow = @api.read("workflows/#{workflow_id}")
          step = @api.create('steps', {'workflow_id' => workflow_id})
          @api.update("workflows/#{workflow_id}", {'step_order' => Array(workflow['step_order']) + [step['id']]})
          new_action = @api.create('actions', {'type' => 'manual'}.merge(action).merge('step_id' => step['id']))
          @api.update("steps/#{step['id']}", {'action_order' => [new_action['id']]})
          new_action
        end

        # Get one job. `GET workflow_instances/<id>` does not answer on the server (the job is searched without an index on `instance_id`),
        # so use the list, which does. The search string `q` matches the UUID (`instance_id`) but not the numeric identifier:
        # in this case, browse the list.
        # @param instance_id [String] Numeric identifier or UUID of the job
        # @return [Hash, nil] The job, `nil` if not found
        def find_instance(instance_id)
          instance_id = instance_id.to_s
          is_uuid = instance_id.include?('-')
          query = {'limit' => 1000, 'offset' => 0, 'sort' => '-state_change_time'}
          query = query.merge('q' => instance_id, Rest::List::MAX_PAGES => 1) if is_uuid
          Rest::List.read_pages(Rest::Paging::Offset.new, query: query, items_key: 'workflow_instances', into: nil) do |page_query|
            page = @api.read('workflow_instances', page_query)
            found = page['workflow_instances'].find { |job| job[is_uuid ? 'instance_id' : 'id'].eql?(instance_id) }
            return found unless found.nil?
            [page, nil]
          end
          nil
        end

        # @return [Hash] The workflow, with its steps (`steps`), and the actions of each step (`actions`), in order
        def details(workflow_id)
          workflow = @api.read("workflows/#{workflow_id}")
          steps = Array(workflow['step_order']).map do |step_id|
            step = @api.read("steps/#{step_id}")
            actions = Array(step['action_order']).map { |action_id| @api.read("actions/#{action_id}") }
            step.merge('actions' => actions)
          end
          workflow.merge('steps' => steps)
        end

        # @return [Hash] Definition of the workflow without identifiers of the server, for `import`
        def export(workflow_id)
          wf = details(workflow_id)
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

        # Create a workflow. Nothing is left on the server if a call fails.
        # @param manifest [Hash] Definition, see `export`
        # @return [Hash] The new workflow, see `details`
        def import(manifest)
          Aspera.assert_type(manifest, Hash) { 'manifest' }
          wf_params = {
            'name'                   => manifest['name'] || 'Imported Workflow',
            'trigger_type'           => manifest['trigger_type'] || 'manual',
            'allow_notifications'    => manifest['allow_notifications'] || false,
            'workflow_notifications' => manifest['workflow_notifications'] || {}
          }
          new_wf = @api.create('workflows', wf_params)
          wf_id = new_wf['id']

          step_id_map = {}
          action_id_map = {}
          created_step_ids = []

          begin
            Array(manifest['steps']).each_with_index do |step_data, s_idx|
              step_name = step_data['name'] || "Step #{s_idx + 1}"
              old_step_ref = step_data['ref_id'] || step_data['id'] || "step_#{s_idx + 1}"
              new_step = @api.create('steps', {'workflow_id' => wf_id, 'name' => step_name})
              new_step_id = new_step['id']
              step_id_map[old_step_ref] = new_step_id
              created_step_ids << new_step_id
              # The API refuses an action whose step is not yet in the workflow
              @api.update("workflows/#{wf_id}", {'step_order' => created_step_ids})

              created_action_ids = []
              Array(step_data['actions']).each_with_index do |action_data, a_idx|
                old_action_ref = action_data['ref_id'] || action_data['id'] || "action_#{s_idx + 1}_#{a_idx + 1}"
                action_payload = {
                  'step_id' => new_step_id,
                  'name'    => action_data['name'] || (s_idx.zero? && a_idx.zero? ? 'Trigger' : "Action #{a_idx + 1}"),
                  'type'    => action_data['type'] || 'manual',
                  'data'    => remap_references(action_data['data'] || {}, step_id_map, action_id_map)
                }
                new_act = @api.create('actions', action_payload)
                new_act_id = new_act['id']
                action_id_map[old_action_ref] = new_act_id
                created_action_ids << new_act_id
              end
              @api.update("steps/#{new_step_id}", {'action_order' => created_action_ids})
            end
          rescue StandardError
            # do not leave a partial workflow behind
            begin
              @api.delete("workflows/#{wf_id}")
            rescue StandardError => e
              Log.log.warn { "Could not delete partial workflow #{wf_id}: #{e.message}" }
            end
            raise
          end

          details(wf_id)
        end

        # The copy is made by the server: the API does not return secrets (tokens, passwords), so an export/import would lose them.
        def duplicate(workflow_id, new_name: nil)
          new_name ||= @api.read("workflows/#{workflow_id}/default_copy_name")['default_copy_name']
          @api.create("workflows/#{workflow_id}/copy", {'name' => new_name})
        end

        private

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
      end
    end
  end
end
