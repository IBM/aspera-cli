# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../command'
require_relative '../error'
require_relative '../result'
require_relative '../../assert'
require_relative '../../log'
require_relative '../../mime'
require_relative '../../rest/list'
require_relative '../../schema/registry'
require 'uri'

module Aspera
  module Cli
    class Command
      # Commands on the entities of a REST API (`list`, `show`, `create`, `modify`, `delete`): declaration, and execution. Included by `Plugins::Base`.
      module Entities
        module Operations
          # Operations without id: `create` `list`
          GLOBAL = %i[create list].freeze
          # Operations on singleton: `modify` `show`
          SINGLETON = %i[modify show].freeze
          # Operations with id: `modify` `show` `delete`
          INSTANCE = (SINGLETON + %i[delete]).freeze
          # All standard operations: `create` `list` `modify` `show` `delete`
          ALL = (GLOBAL + INSTANCE).freeze
        end

        class << self
          def included(base) = base.extend(ClassMethods)
        end

        # Methods of the plugin class
        module ClassMethods
          # Words displayed with specific case in descriptions
          NOUN_WORDS = {'smtp' => 'SMTP', 'ldap' => 'LDAP', 'saml' => 'SAML', 'oauth' => 'OAuth', 'kms' => 'KMS', 'api' => 'API'}.freeze
          private_constant :NOUN_WORDS

          # Derive a lowercase noun from an entity path, singular unless told otherwise.
          # e.g. 'access_keys' -> 'access key', 'data/smtp_server' -> 'SMTP server'
          # @param entity   [String, Symbol] REST path or entity name
          # @param singular [Boolean]        Singularize the last word
          # @return [String]
          def entity_noun(entity, singular: true)
            words = entity.to_s.split('/').last.split('_').map { |w| NOUN_WORDS.fetch(w, w) }
            words[-1] = words[-1].sub(/ies\z/, 'y').sub(/(ss|x|sh|ch)es\z/, '\1').sub(/(?<!s)s\z/, '') if singular
            words.join(' ')
          end

          # Standard description of a CRUD operation on an entity.
          # e.g. (:list, 'access key') -> 'List access keys', (:show, 'access key') -> 'Show access key'
          # @param verb [Symbol] Operation
          # @param noun [String] Singular noun of entity
          # @return [String]
          def operation_description(verb, noun)
            return "#{verb.capitalize} #{noun}" unless verb.eql?(:list)
            plural =
              case noun
              when /[^aeiou]y\z/ then noun.sub(/y\z/, 'ies') # cspell:disable-line
              when /(s|x|sh|ch)\z/ then "#{noun}es"
              else "#{noun}s"
              end
            "List #{plural}"
          end

          # Description of an identifier argument, same wording in all plugins.
          # e.g. ('access key') -> 'Access key identifier', ('user', '%name:<NAME>') -> 'User identifier, or %name:<NAME>'
          # @param noun     [String]      Singular noun of entity
          # @param selector [String, nil] Accepted percent selector, `nil` if none
          # @return [String]
          def identifier_description(noun, selector = nil)
            ["#{noun[0].upcase}#{noun[1..]} identifier", ("or #{selector}" if selector)].compact.join(', ')
          end

          # Description of the body argument of `create` and `modify`, same wording in all plugins.
          # The fields themselves are documented by the schema of the argument.
          # @param verb [Symbol] `:create` or `:modify`
          # @param noun [String] Singular noun of entity
          # @return [String]
          def body_description(verb, noun)
            case verb
            when :create then "Fields of the new #{noun}"
            when :modify then "Fields of the #{noun} to change"
            else Aspera.error_unexpected_value(verb) { 'operation with a body' }
            end
          end

          # DSL class method: declare CRUD commands for a REST entity.
          #
          # For each verb in operations:, registers one Command with:
          #   - description: operation_description(verb, name)
          #   - arguments:   [{name: id_name, type: :identifier, lookup: lookup}] for instance verbs
          #                  (:show, :modify, :delete) when not a singleton; none for global verbs
          #                  body of :create and :modify is named after the entity (e.g. <access_key>), passed as data:
          #   - action:      calls entity_<verb>(api:, entity:, **shared, **ctx)
          #
          # api: is resolved at runtime: :@ivar -> instance_variable_get, else -> send.
          # entity: may also be a Symbol — resolved at runtime as a ctx key (e.g. :sf_entity).
          #   This covers cases where the entity path is injected by a parent setup: method.
          #
          # @param api        [Symbol, String] Runtime API ref (:@ivar or method name) or literal string
          # @param entity     [String, Symbol] REST sub-path, or ctx key Symbol resolved at runtime
          # @param operations [Array<Symbol>]  Verbs to expose; defaults to Operations::ALL
          # @param name       [String, nil]    Singular display name; defaults to last segment of entity (static only)
          # @param lookup     [Symbol, Proc, Array<String>, nil] Percent-selector resolution: instance method, lambda,
          #                   or fields with unique values, looked up in the list of entities (plain Array of Hash)
          # @param selector   [String, nil]    Percent selector shown in the description of the identifier, with a `Symbol` or `Proc` lookup
          #                   (with an Array of fields: its first field)
          # @param id_description [String, nil] Description of the identifier, when not the standard one (`identifier_description`)
          # @param id_name    [Symbol, nil]    Name of identifier argument; defaults to <name>_id, or id_as_arg field, or :id
          # @param schema_entity [String, nil] REST sub-path in the API schema (body_component), when entity is a ctx key Symbol
          # @param display_fields  [Array, nil]      Fields displayed by :list, :show and :create
          # @param items_key       [String, nil]     Key of the list in the answer of :list
          # @param list_query      [Hash, nil]       Default query of :list
          # @param query_component [String, nil]     API schema of the query of :list and :delete, for --query=help
          # @param body_component  [String, nil]     API schema of the body of :create and :modify
          # @param schema_id       [String]          Name of the identifier in the path of an instance in the API schema
          # @param is_singleton    [Boolean]         The entity is the full path, there is no identifier
          # @param id_as_arg       [Boolean, String] The identifier is this query parameter, not in the path
          # @param delete_style    [String, nil]     :delete sends the identifiers in the body, with this key
          def crud_commands(
            api:, entity:, operations: nil, name: nil, lookup: nil, id_name: nil, schema_entity: nil,
            display_fields: nil, items_key: nil, list_query: nil, query_component: nil, body_component: nil, schema_id: 'id', is_singleton: false, id_as_arg: false,
            delete_style: nil, selector: nil, id_description: nil
          )
            name ||= entity_noun(entity, singular: !is_singleton) unless entity.is_a?(Symbol)
            # Given to each `entity_<verb>`, which uses those it needs
            shared = {
              display_fields:  display_fields,
              items_key:       items_key,
              list_query:      list_query,
              query_component: query_component,
              is_singleton:    is_singleton,
              id_as_arg:       id_as_arg,
              delete_style:    delete_style
            }
            operations ||= Operations::ALL
            schema_entity ||= entity if entity.is_a?(String)
            if lookup.is_a?(Array)
              unique_fields = lookup
              selector ||= "%#{unique_fields.first}:<#{unique_fields.first.upcase}>"
              # `%id:<id>` is the id itself (no lookup), other fields are looked up in the list of entities
              lookup = lambda do |field, value, **ctx|
                return value if field.eql?('id')
                resolved_entity = entity.is_a?(Symbol) ? ctx.fetch(entity) : entity
                label = name || resolved_entity
                Aspera.assert_values(field, unique_fields, type: Cli::BadArgument) { "#{label} search field" }
                Rest::List.lookup_entity_generic(field: field, value: value, entity: label) { crud_api(api).read(resolved_entity) }['id']
              end
            end
            # Body argument is named after the entity, e.g. <access_key>, and passed as data: to entity_<verb>
            data_name = name ? name.downcase.tr(' ', '_').to_sym : :data
            # Identifier argument is named after the entity, e.g. <access_key_id>, and passed as id: to entity_<verb>
            id_name ||=
              if id_as_arg.is_a?(String) then id_as_arg.to_sym
              elsif name then :"#{data_name}_id"
              else :id
              end
            noun = name || 'entry'
            id_description ||= identifier_description(noun, selector)
            operations.each do |verb|
              id_arg = ({name: id_name, description: id_description, type: :identifier, lookup: lookup} if Operations::INSTANCE.include?(verb) && !is_singleton)
              schema_val =
                if body_component && schema_entity
                  case verb
                  when :create then Schema::Registry.req_body(body_component, "#{schema_entity}.post")
                  when :modify then Schema::Registry.req_body(body_component, "#{schema_entity}#{"/{#{schema_id}}" unless is_singleton}.put")
                  end
                end
              args =
                case verb
                when :create
                  [{name: data_name, description: body_description(verb, noun), type: Hash, bulk: true, schema: schema_val}]
                when :modify
                  [id_arg, {name: data_name, description: body_description(verb, noun), type: Hash, schema: schema_val}].compact
                when :delete
                  id_arg ? [id_arg.merge(bulk: true)] : nil
                else
                  id_arg ? [id_arg] : nil
                end
              action_proc = lambda do |**ctx|
                resolved_entity = entity.is_a?(Symbol) ? ctx.fetch(entity) : entity
                ctx = ctx.merge(data: ctx[data_name]) if ctx.key?(data_name)
                ctx = ctx.merge(id: ctx[id_name]) if ctx.key?(id_name)
                send(:"entity_#{verb}", api: crud_api(api), entity: resolved_entity, **shared, **ctx)
              end
              cmd_attrs = {description: operation_description(verb, name || entity.inspect), action: action_proc}
              cmd_attrs[:arguments] = args if args
              cmd_attrs[:query_schema] = Schema::Registry.query_params(query_component, entity) if verb.eql?(:list) && query_component && entity.is_a?(String)
              command(verb, **cmd_attrs)
            end
          end
        end

        # Convenience wrapper: reads :bulk and :bfail from options, normalizes `items`
        # to an Array, then delegates to Result.bulk.
        # Use this in action methods instead of the three-line boilerplate:
        #   is_bulk = options.get_option(:bulk)
        #   items   = x.is_a?(Array) ? x : [x]
        #   Result.bulk(items, is_bulk: is_bulk, ...)
        # @param items     [Object, Array]  Single item or Array; wrapped in Array when needed
        # @param command   [Symbol]         Operation name (:create, :delete, ...)
        # @param id_result [String]         Key used as item identifier in the result row
        # @param fields    [Object]         Fields hint passed to Result constructor (non-bulk only)
        # @yieldparam item [Object]         Each item in `items`
        # @return [Result::ObjectList, Result::SingleObject]
        # @api public
        def bulk_result(items, command:, id_result: 'id', fields: :default, &block)
          items = items.is_a?(Array) ? items : [items]
          Result.bulk(
            items,
            is_bulk:   options.get_option(:bulk),
            command:   command,
            id_result: id_result,
            fields:    fields,
            bfail:     options.get_option(:bfail),
            &block
          )
        end

        # Resolve the `api:` reference given to `crud_commands`.
        # @param api [Symbol, Proc, Object] `:@ivar`, method name, Proc (instance_exec), or the API object itself
        # @return [Rest::Client]
        def crud_api(api)
          if api.is_a?(Symbol)
            api.to_s.start_with?('@') ? instance_variable_get(api) : send(api)
          elsif api.is_a?(Proc)
            instance_exec(&api)
          else
            api
          end
        end

        # --- Per-verb entity action methods ---
        # Each method handles exactly one CRUD verb.
        # The resource id (when needed) is received as `id:` from ctx — it must be
        # resolved upstream via an Argument(type: :identifier) on the command,
        # NOT read from the CLI queue inside the method.

        # List all instances of an entity: all pages if the API client declares its paging (`Rest::Client#paging`), else one request.
        # @param api             [Aspera::Rest::Client]  REST API object
        # @param entity          [String]        API sub-path
        # @param display_fields  [Array, nil]    Fields to display
        # @param items_key       [String, nil]   Sub-key in response containing the array
        # @param list_query      [Hash, nil]     Default query parameters
        # @param query_component [String, nil]   Registry key for --query=help schema
        def entity_list(api:, entity:, display_fields: nil, items_key: nil, list_query: nil, query_component: nil, **)
          qs_path = query_component ? Schema::Registry.query_params(query_component, entity) : nil
          query = query_read_delete(default: list_query, schema: qs_path)
          unless api.paging.nil?
            data, total = api.read_list(entity, query: query, items_key: items_key)
            return Result::ObjectList.new(data, total: total, fields: display_fields)
          end
          data, http = api.read(entity, query, ret: :both)
          return Result::Empty.new if http.code == '204'
          if !data.is_a?(Hash)
            # already the list
          elsif items_key
            data = data[items_key]
          elsif http['Content-Type'].start_with?(Mime::JSON_API)
            # JSON:API: list is under the entity name
            data = data[entity]
          end
          case data
          when Hash then Result::SingleObject.new(data, fields: display_fields)
          when Array
            return Result::ObjectList.new(data, fields: display_fields) if data.empty? || data.first.is_a?(Hash)
            Result::ValueList.new(data)
          else Aspera.error_unexpected_value(data.class.name) { 'list type' }
          end
        end

        # Show one instance of an entity.
        # @param api            [Aspera::Rest::Client]    REST API object
        # @param entity         [String]          API sub-path
        # @param id             [String, nil]     Resource identifier; nil when is_singleton: true
        # @param display_fields [Array, nil]      Fields to display
        # @param is_singleton   [Boolean]         When true, entity is the full path (no id appended)
        # @param id_as_arg      [Boolean, String] When set, id is appended as ?<id_as_arg>=<id>
        def entity_show(api:, entity:, id: nil, display_fields: nil, is_singleton: false, id_as_arg: false, **)
          path = entity_res_path(entity, id, is_singleton: is_singleton, id_as_arg: id_as_arg)
          Result::SingleObject.new(api.read(path), fields: display_fields)
        end

        # Create one or more instances of an entity (supports bulk).
        # @param api            [Aspera::Rest::Client]      REST API object
        # @param entity         [String]            API sub-path
        # @param data           [Hash, Array<Hash>] Entity data (Array with bulk), from the command's declared `data` argument
        # @param display_fields [Array, nil]        Fields to display
        def entity_create(api:, entity:, data:, display_fields: nil, **)
          bulk_result(data, command: :create, fields: display_fields) do |params|
            api.create(entity, params)
          end
        end

        # Modify an existing instance of an entity.
        # @param api            [Aspera::Rest::Client]    REST API object
        # @param entity         [String]          API sub-path
        # @param id             [String, nil]     Resource identifier; nil when is_singleton: true
        # @param is_singleton   [Boolean]         When true, entity is the full path (no id appended)
        # @param id_as_arg      [Boolean, String] When set, id is appended as ?<id_as_arg>=<id>
        # @param data           [Hash]            Modified fields, from the command's declared `data` argument
        def entity_modify(api:, entity:, data:, id: nil, is_singleton: false, id_as_arg: false, **)
          path = entity_res_path(entity, id, is_singleton: is_singleton, id_as_arg: id_as_arg)
          api.update(path, data)
          Result::Status.new('modified')
        end

        # Delete one or more instances of an entity (supports bulk).
        # @param api             [Aspera::Rest::Client]    REST API object
        # @param entity          [String]          API sub-path
        # @param id              [String, Array, nil] Resource identifier(s)
        # @param id_as_arg       [Boolean, String] When set, id is appended as ?<id_as_arg>=<id>
        # @param delete_style    [String, nil]     When set, deletes by sending id array in payload
        # @param query_component [String, nil]     Registry key for --query=help schema
        def entity_delete(api:, entity:, id: nil, id_as_arg: false, delete_style: nil, query_component: nil, **)
          qs_path = query_component ? Schema::Registry.query_params(query_component, entity) : nil
          if !delete_style.nil?
            ids = id.is_a?(Array) ? id : [id]
            Aspera.assert_type(ids, Array, type: Cli::BadArgument)
            api.delete(entity, nil, content_type: Mime::JSON, body: {delete_style => ids})
            return Result::Status.new('deleted')
          end
          bulk_result(id, command: :delete) do |one_id|
            api.delete(
              id_as_arg ? "#{entity}?#{id_as_arg}=#{one_id}" : "#{entity}/#{one_id}",
              query_read_delete(schema: qs_path)
            )
            {'id' => one_id}
          end
        end

        # Build the resource path for an instance operation.
        # @param entity       [String]          API sub-path
        # @param id           [String, nil]     Resource identifier
        # @param is_singleton [Boolean]         When true, entity IS the full path
        # @param id_as_arg    [Boolean, String] When set, id appended as ?<id_as_arg>=<id>
        # @return [String]
        def entity_res_path(entity, id, is_singleton: false, id_as_arg: false)
          return entity if is_singleton
          return "#{entity}?#{id_as_arg}=#{id}" if id_as_arg
          "#{entity}/#{id}"
        end

        # Query parameters in URL suitable for REST: list/`GET` and delete/`DELETE`
        # @param default [Hash, nil] Default query parameters
        # @param schema [String, nil] Contextual schema path for --query help display
        # @return [Hash, nil] Query parameters
        # @api public
        def query_read_delete(default: nil, schema: nil)
          # Dup default, as it could be frozen
          query = options.get_option(:query, schema: schema) || default&.dup
          Log.dump(:query_read_delete, query)
          begin
            # Check it is suitable
            URI.encode_www_form(query) unless query.nil?
          rescue StandardError => e
            raise Cli::BadArgument, "Query must be an extended value (Hash, Array) which can be encoded with URI.encode_www_form. Refer to manual. (#{e.message})"
          end
          return query
        end
      end
    end
  end
end
