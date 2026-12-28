# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../agent/factory'
require_relative '../schema/registry'
require_relative 'command_line_builder'
require_relative '../assert'
require_relative '../hash_ext'
require_relative '../units/decimal'
using Aspera::HashExt

module Aspera
  module Transfer
    # Parameters for Transfer Spec
    # Parameters are generated from JSON Schema.
    class Spec
      # default transfer username for access key based transfers
      ACCESS_KEY_TRANSFER_USER = 'xfer'
      # default ports for SSH and UDP
      SSH_PORT = 33_001
      UDP_PORT = 33_001
      # base transfer spec for access keys
      AK_TSPEC_BASE = {
        'remote_user' => ACCESS_KEY_TRANSFER_USER,
        'ssh_port'    => SSH_PORT,
        'fasp_port'   => UDP_PORT
      }.freeze
      # fields for WSS
      WSS_FIELDS = %w[wss_enabled wss_port].freeze
      # Modification times of the source files: `Integer` or `String`, see `stringify_exclude_times`
      EXCLUDE_TIMES = %w[exclude_newer_than exclude_older_than].freeze
      # all fields for transport
      TRANSPORT_FIELDS = (%w[remote_host] + AK_TSPEC_BASE.keys + WSS_FIELDS).freeze
      # reserved tag for Aspera
      TAG_RESERVED = 'aspera'
      # Specific fields to not display
      SPECIFIC = %w{token paths direction source_root destination_root}.freeze
      # Value of agent for documentation with one column per agent
      DOC_OVERVIEW = :overview
      # Kinds of rules of parameter `filters`
      FILTER_KINDS = %w[include exclude].freeze
      # Kinds of rules of `filters` in the order where an agent applies them, for the agents that do not keep the order of the list
      FILTERS_ORDER = {
        connect:   %w[exclude include],
        transferd: %w[include exclude]
      }.freeze
      # Name of the list of patterns of each kind of rule, for Connect
      CONNECT_PATTERNS = {'include' => 'include_patterns', 'exclude' => 'exclude_patterns'}.freeze
      private_constant :FILTERS_ORDER, :CONNECT_PATTERNS
      class << self
        # translate upload/download to send/receive
        def transfer_type_to_direction(transfer_type)
          XFER_TYPE_TO_DIR.fetch(transfer_type)
        end

        # translate send/receive to upload/download
        def direction_to_transfer_type(direction)
          XFER_DIR_TO_TYPE.fetch(direction)
        end

        # Resolve pseudo-parameter `target_rate` (bps) into `target_rate_kbps` (rounded down), overriding it if both are present.
        # @param transfer_spec [Hash] Transfer spec, modified in place
        def resolve_target_rate(transfer_spec)
          return unless transfer_spec.key?('target_rate')
          rate = transfer_spec.delete('target_rate')
          transfer_spec['target_rate_kbps'] = Units::Decimal.rate_string_to_bps(rate) / 1000 unless rate.nil?
        end

        # Parameters `exclude_newer_than` and `exclude_older_than` given as an `Integer` are sent as a `String`:
        # the Node API ignores a number, `transferd` refuses it, and `ascp` reads a text anyway.
        # @param transfer_spec [Hash] Transfer spec, modified in place
        def stringify_exclude_times(transfer_spec)
          EXCLUDE_TIMES.each { |key| transfer_spec[key] = transfer_spec[key].to_s if transfer_spec[key].is_a?(Integer) }
        end

        # Rename the deprecated parameters to the parameter that replaces them (`x-replaced-by` of the schema), with a warning.
        # If both are present, the value of the deprecated one is dropped.
        # @param transfer_spec [Hash] Transfer spec, modified in place
        def replace_deprecated(transfer_spec)
          SCHEMA.current['properties'].each do |name, node|
            next unless node.key?('x-replaced-by') && transfer_spec.key?(name)
            Log.log.warn { "Transfer spec parameter #{name} is deprecated, use #{node['x-replaced-by']}" }
            rename_parameters(transfer_spec, {name => node['x-replaced-by']})
          end
        end

        # Final form of a transfer spec completed by the user, with the names of the schema, before it is given to an agent (see `for_agent`):
        # pseudo-parameters are resolved, deprecated parameters are renamed, and the values that are `nil`, also nested ones, are removed (the user removes a value of the server so).
        # @param transfer_spec [Hash] Transfer spec, modified in place
        def normalize(transfer_spec)
          resolve_target_rate(transfer_spec)
          stringify_exclude_times(transfer_spec)
          replace_deprecated(transfer_spec)
          transfer_spec.deep_do { |hash, key, value, _unused| hash.delete(key) if value.nil? }
        end

        # A transfer spec given by a peer (returned by the server of a command, or requested by a client of the Node API emulator) keeps only the parameters of the schema that a peer sets.
        # Removed:
        # - a parameter that only the user sets (`x-security` in the schema, in option `ts` at a security level that allows it), e.g. `ssh_args`, which can start a local program
        # - a key that is not a parameter of the schema: an agent could read it, e.g. `extra_opts` of `transferd` (any `ascp` option), or the keys of the transfer spec v2 of `transferd`
        # - with `direction`: a parameter that acts on the local host in that direction (`x-local-effect` in the schema), e.g. `remove_after_transfer` of an upload deletes local files,
        #   `source_root` of an upload chooses the local folder of the sources, `proxy` receives the proxy password of the local environment (`ASPERA_PROXY_PASS`)
        # A parameter with a local effect left unset by the peer (`null`, empty, `false`: no effect) is removed, not reported: the Node API returns an empty `source_root` for an upload.
        # @param transfer_spec [Hash]        Transfer spec, modified in place
        # @param from          [Symbol, nil] Agent whose names the transfer spec uses (e.g. `node` for the Node API emulator), `nil`: names of the schema
        # @param direction     [String, nil] Direction of the command on the local host (`send`, `receive`), `nil`: parameters with a local effect are kept (the Node API emulator: its client sets them as on a real node)
        # @return [Array<String>] Keys removed, except the unset parameters with a local effect
        def restrict_to_peer(transfer_spec, from: nil, direction: nil)
          Aspera.assert_values(direction, [nil] + DIRECTION_ENUM_VALUES) { 'direction' }
          names = from.nil? ? {} : agent_name_map(from)
          allowed = PEER_PARAMETERS + PEER_PARAMETERS.filter_map { |name| names[name] }
          local = direction.nil? ? [] : LOCAL_EFFECT.select { |_, directions| directions.include?(direction) }.keys
          removed = transfer_spec.keys.reject { |key| allowed.include?(key.to_s) && !local.include?(key.to_s) }
          removed.filter_map do |key|
            value = transfer_spec.delete(key)
            key.to_s unless local.include?(key.to_s) && (value.nil? || value.eql?(false) || value.eql?(''))
          end
        end

        # Adapt the transfer spec to an agent that reads some names or values differently (`x-agent-read` of the schema).
        # A value is converted only if listed: e.g. a value already in the form of the agent is kept.
        # A parameter is not renamed if the transfer spec already has the name of the agent.
        # @param transfer_spec [Hash]        Transfer spec, modified in place
        # @param agent         [Symbol]      Agent that receives the transfer spec
        # @param from          [Symbol, nil] Agent whose names the transfer spec already uses (e.g. `node` for the Node API emulator), `nil`: names of the schema. Values are those of the schema.
        def for_agent(transfer_spec, agent, from: nil)
          rename_parameters(transfer_spec, agent_name_map(from).invert) unless from.nil?
          convert_filters(transfer_spec, agent)
          convert_values(transfer_spec, agent)
          rename_parameters(transfer_spec, agent_name_map(agent))
        end

        # Rules of parameter `filters`
        # @param filters [Object] Value of parameter `filters`
        # @return [Array<Array(String, String)>] Kind (`include` or `exclude`) and pattern of each rule, in the order of the list
        # @raise [ParameterError] If a rule is not an object with one key, `include` or `exclude`, and a `String` pattern
        def filter_rules(filters)
          Aspera.assert_type(filters, Array, type: ParameterError) { 'filters' }
          filters.map do |rule|
            Aspera.assert(rule.is_a?(Hash) && rule.length.eql?(1), type: ParameterError) { "filters: a rule has one key, include or exclude: #{rule.inspect}" }
            kind, pattern = rule.first
            Aspera.assert_values(kind.to_s, FILTER_KINDS, type: ParameterError) { 'filters: kind of rule' }
            Aspera.assert_type(pattern, String, type: ParameterError) { "filters: pattern of #{kind}" }
            [kind.to_s, pattern]
          end
        end

        # Options of `Schema::Documentation` for the transfer spec: supported agents and `ascp` options
        # @param agent [Symbol, nil] `nil`: all parameters, name of agent: parameters it supports, `DOC_OVERVIEW`: one column per agent
        # @return [Hash] Keyword arguments of `Schema::Documentation.new`
        def doc_options(agent = nil)
          return {annotate: ->(node, formatter) { doc_lines(node, formatter, agent: agent) }} unless agent.eql?(DOC_OVERVIEW)
          {
            annotate:      ->(node, formatter) { doc_lines(node, formatter, agents_line: false) },
            extra_columns: Agent::Factory::ALL.sort_by { |_, names| names[:short] }.to_h do |sym, names|
              [names[:short].to_s, ->(node, formatter) { formatter.tick(CommandLineBuilder.supported_by_agent(sym, node)) }]
            end
          }
        end

        private

        # @param agent [Symbol] Agent name
        # @return [Hash{String => String}] Name in the schema => name read by the agent
        def agent_name_map(agent)
          SCHEMA.current['properties'].each_with_object({}) do |(name, node), result|
            agent_name = node.dig('x-agent-read', agent.to_s, 'name')
            result[name] = agent_name unless agent_name.nil?
          end
        end

        # Check that an agent that applies the rules of `filters` by kind gets them in that order, and give them to Connect as lists of patterns.
        # Another order would select other files than the list does.
        # @param transfer_spec [Hash]   Transfer spec with the names of the schema, modified in place
        # @param agent         [Symbol] Agent that receives the transfer spec
        # @raise [ParameterError] If the agent would apply the rules in another order
        def convert_filters(transfer_spec, agent)
          order = FILTERS_ORDER[agent]
          return if order.nil? || !transfer_spec.key?('filters')
          rules = filter_rules(transfer_spec['filters'])
          kinds = rules.map(&:first)
          Aspera.assert(kinds.eql?(kinds.sort_by { |kind| order.index(kind) }), type: ParameterError) do
            "filters: agent #{agent} applies the #{order.first} rules before the #{order.last} rules, put them first in the list"
          end
          return unless agent.eql?(:connect)
          transfer_spec.delete('filters')
          rules.group_by(&:first).each { |kind, kind_rules| transfer_spec[CONNECT_PATTERNS[kind]] = kind_rules.map(&:last) }
        end

        # @param transfer_spec [Hash]   Transfer spec with the names of the schema, modified in place
        # @param agent         [Symbol] Agent that receives the transfer spec
        def convert_values(transfer_spec, agent)
          SCHEMA.current['properties'].each do |name, node|
            values = node.dig('x-agent-read', agent.to_s, 'values')
            next unless transfer_spec.key?(name) && values&.key?(transfer_spec[name])
            Log.log.debug { "#{name}: #{transfer_spec[name]} sent as #{values[transfer_spec[name]]} to #{agent}" }
            transfer_spec[name] = values[transfer_spec[name]]
          end
        end

        # @param transfer_spec [Hash]                  Transfer spec, modified in place
        # @param names         [Hash{String => String}] Current name => new name
        def rename_parameters(transfer_spec, names)
          names.each do |name, new_name|
            next unless transfer_spec.key?(name)
            value = transfer_spec.delete(name)
            transfer_spec[new_name] = value unless transfer_spec.key?(new_name)
          end
        end

        # Documentation of supported agents and command line option of a parameter: `annotate` of `Schema::Documentation`
        # @param node        [Hash]               Schema of the parameter
        # @param formatter   [FormatterInterface] Formatter of the documentation
        # @param agent       [Symbol, nil]        Show only parameters supported by this agent, or all if `nil`
        # @param agents_line [Boolean]            `true`: add a line with supported agents, if not all
        # @return [Array<String>, nil] Lines added to the description, `nil` to hide the parameter
        def doc_lines(node, formatter, agent: nil, agents_line: true)
          agents = Agent::Factory::ALL.keys.select { |sym| CommandLineBuilder.supported_by_agent(sym, node) }
          return if agents.empty? || (agent && !agents.include?(agent))
          lines = []
          lines.push("(#{agents.map { |i| Agent::Factory::ALL[i][:short].to_s.upcase }.sort.join(', ')})") if agents_line && !agents.length.eql?(Agent::Factory::ALL.length)
          agent_read = node.fetch('x-agent-read', {})
          # Name read by an agent, if not the same: one line per name
          agent_read.filter_map { |sym, read| [sym, read['name']] if read.key?('name') }.group_by { |_, name| name }.each do |name, pairs|
            lines.push("(sent as #{formatter.markdown_text("`#{name}`")} to #{agent_shorts(pairs)})")
          end
          # Values read by an agent, if not the same: one line per conversion
          agent_read.filter_map { |sym, read| [sym, read['values']] if read.key?('values') }.group_by { |_, values| values }.each do |values, pairs|
            conversions = values.map { |value, agent_value| "#{formatter.markdown_text("`#{value}`")} as #{formatter.markdown_text("`#{agent_value}`")}" }.join(', ')
            lines.push("(values sent to #{agent_shorts(pairs)}: #{conversions})")
          end
          lines.concat(CommandLineBuilder.doc_lines(node, formatter))
        end

        # @param pairs [Array<Array>] Pairs of agent name and value, from an extension of the schema
        # @return [String] Short names of the agents, sorted, e.g. `C, D, H`
        def agent_shorts(pairs)
          pairs.filter_map { |sym, _| Agent::Factory::ALL[sym.to_sym]&.fetch(:short)&.to_s&.upcase }.sort.join(', ')
        end
      end
      # Schema of the parameters, documented with the agents that support them and their option of the command line of `ascp`
      Schema::Registry.register(Schema::Registry::TRANSFER_SPEC, File.join(__dir__, 'spec.schema.yaml'), doc_options: -> { doc_options })
      SCHEMA = CommandLineBuilder.read_schema(Schema::Registry::TRANSFER_SPEC, ascp: true)
      # Parameters that a peer sets: not those restricted by the security level, see `restrict_to_peer`
      PEER_PARAMETERS = SCHEMA.current['properties'].reject { |_, node| node.key?('x-security') }.keys.freeze
      private_constant :PEER_PARAMETERS
      # Define constants for enums of parameters: <parameter>_<enum>, e.g. CIPHER_AES_128, DIRECTION_SEND, HTTP_FALLBACK_TRUE, ...
      SCHEMA.current['properties'].each do |name, description|
        next unless description['enum'].is_a?(Array)
        const_set(:"#{name.to_s.upcase}_ENUM_VALUES", description['enum'])
        description['enum'].each do |enum|
          const_set("#{name.to_s.upcase}_#{enum.to_s.upcase.gsub(/[^A-Z0-9]/, '_')}", enum.freeze)
        end
      end
      # Parameters that act on the local host, with the directions of the command in which they do (`x-local-effect`), see `restrict_to_peer`
      LOCAL_EFFECT = SCHEMA.current['properties'].each_with_object({}) do |(name, node), result|
        next unless node.key?('x-local-effect')
        directions = node['x-local-effect']
        Aspera.assert(directions.is_a?(Array) && !directions.empty? && (directions - DIRECTION_ENUM_VALUES).empty?) { "x-local-effect of #{name}: #{directions.inspect}" }
        result[name] = directions.freeze
      end.freeze
      private_constant :LOCAL_EFFECT
      # DIRECTION_* are read from yaml
      XFER_TYPE_TO_DIR = {upload: DIRECTION_SEND, download: DIRECTION_RECEIVE}.freeze
      XFER_DIR_TO_TYPE = XFER_TYPE_TO_DIR.invert.freeze
      private_constant :XFER_TYPE_TO_DIR, :XFER_DIR_TO_TYPE
    end
  end
end
