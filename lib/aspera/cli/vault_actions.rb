# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'result'
require_relative 'security'
require_relative '../assert'
require_relative '../hash_ext'
require_relative '../log'
require_relative '../schema/registry'
require_relative '../secret/reference'
using Aspera::HashExt

module Aspera
  module Cli
    # Mixin for Config plugin: commands `config vault`, on the default store of `context.vault` (`VaultManager`)
    module VaultActions
      class << self
        def included(base) = base.extend(ClassMethods)
      end

      # Class-level DSL methods added to the plugin class that includes this module.
      module ClassMethods
        # Descriptions of the arguments of vault commands
        LABEL_DESCRIPTION = 'Label of the secret'
        ID_DESCRIPTION = 'Secret identifier, for stores that have one'
        private_constant :LABEL_DESCRIPTION, :ID_DESCRIPTION

        # Declare `config vault` and its sub-commands
        def vault_commands
          command :vault, description: 'Manage secrets in the vault'
          commands_under :vault do
            command :info,     description: 'Show vault information',
              action: ->(**) { Result::SingleObject.new(vault_required.info) }
            command :stores,   description: 'List stores of option vault, with their type and whether it is the default one, without parameters',
              action: ->(**) { Result::ObjectList.new(context.vault.stores) }
            command :ids,      description: 'List secret labels in the vault',
              action: ->(**) { Result::ObjectList.new(vault_required.ids) }
            command :list,     description: 'List all secrets with full details'
            command :overview, description: 'List labels of all secrets with their field names, without values',
              action: ->(**) { Result::ObjectList.new(vault_required.ids.map { |item| overview_entry(item[:label]) }) }
            command(
              :field,    description: 'List field names of a secret by label, without values',
              arguments: [{name: :label, description: LABEL_DESCRIPTION}],
              action: ->(label:, **) { Result::ValueList.new(context.vault.fields(label), name: 'field') }
            )
            command :show, description: 'Show a secret by label (or id)',
              arguments: [{name: :label, description: LABEL_DESCRIPTION}, {name: :id, description: ID_DESCRIPTION, mandatory: false, default: nil}]
            command(
              :create,   description: 'Add a new secret to the vault', security: :low,
              arguments: [{name: :secret, description: 'Secret to store, with its label', type: Hash, schema: Schema::Registry::VAULT_SECRET}],
              action: lambda do |secret:, **|
                vault_required.set(secret.symbolize_keys)
                Result::Status.new('Secret added')
              end
            )
            command :delete, description: 'Delete a secret by label (or id)', security: :low,
              arguments: [{name: :label, description: LABEL_DESCRIPTION}, {name: :id, description: ID_DESCRIPTION, mandatory: false, default: nil}]
            command(
              :password, description: 'Set a new password for the vault', security: :low,
              arguments: [{name: :new_password, description: 'New password of the vault'}],
              action: lambda do |new_password:, **|
                Aspera.assert(vault_required.respond_to?(:change_password), 'The password of this type of vault cannot be changed', type: Cli::BadArgument)
                vault_required.change_password(new_password)
                Result::Status.new('Vault password updated')
              end
            )
            command :import, description: 'Import secrets from a JSON array (supports --bulk)', security: :low,
              arguments: [{name: :secrets, description: 'Secrets to store, each with its label', type: Array, schema: {type: 'array', items: {'$ref' => Schema::Registry::VAULT_SECRET}}}]
            command :check, description: 'Check that a reference to a store of option vault can be read, without its value',
              arguments: [{name: :reference, description: 'Reference //<STORE>/<PATH>[#<FIELD>], with or without @vault:', evaluate: :none}]
          end
        end
      end

      # Fields of an entry of the vault whose value is shown to a client at security levels `medium` and `high`: they tell which entry it is.
      # A store may return any other field (e.g. the keys of a secret of HashiCorp Vault): its value is hidden, see `Security#shown_configuration`
      SHOWN_FIELDS = %w[label id url username description].freeze
      private_constant :SHOWN_FIELDS

      def action_vault_list(**)
        Result::ObjectList.new(shown_entry(vault_required.all))
      end

      def action_vault_show(label:, id: nil, **)
        store = vault_required
        Result::SingleObject.new(shown_entry(store.get(label: label, **id_argument(store.method(:get), id))))
      end

      # @param data [Hash, Array<Hash>] Entry of the vault, or entries
      # @return [Hash, Array<Hash>] `data` at security level `low`, else a copy with the values of the fields that are not `SHOWN_FIELDS` hidden
      def shown_entry(data)
        Security.instance.shown_configuration(data) { |field| SHOWN_FIELDS.include?(field.to_s) }
      end

      # Import secrets from a JSON array; skips entries missing :label
      def action_vault_import(secrets:, **)
        bulk_result(secrets, command: :import, id_result: 'label') do |entry|
          vault_required.set(entry.symbolize_keys)
          {'label' => entry['label'] || entry[:label]}
        end
      end

      def action_vault_delete(label:, id: nil, **)
        store = vault_required
        store.delete(label: label, **id_argument(store.method(:delete), id))
        Result::Status.new("Secret deleted: #{label}")
      end

      # Checks a reference to a store of option `vault`, without its value
      # @param reference [String] `@vault://<store>/<path>[?<options>][#<field>]`, or without `@vault:`
      def action_vault_check(reference:, **)
        Result::SingleObject.new(context.vault.metadata(reference.delete_prefix('@vault:')))
      end

      # @param method [Method]      Method of a store
      # @param id     [String, nil] Identifier given by the user
      # @return [Hash] Argument `id` of the method, empty if not given
      # @raise [BadArgument] The store has no identifiers: without this error, another secret than the one asked could be deleted
      def id_argument(method, id)
        return {} if id.nil?
        # A read only store accepts any argument: its error tells that it is read only
        supported = method.parameters.any? { |type, name| name.eql?(:id) || type.eql?(:keyrest) }
        Aspera.assert(supported, 'This type of vault has no secret identifier: give the label only', type: Cli::BadArgument)
        {id: id}
      end

      # @param label [String] Label of a secret
      # @return [Hash] `label` and `fields`, no field if the secret cannot be read, with a warning
      def overview_entry(label)
        {'label' => label, 'fields' => context.vault.fields(label)}
      rescue Aspera::Secret::AuthenticationError
        raise
      rescue Aspera::Secret::Error => e
        Log.log.warn { "#{label}: #{e.message}" }
        {'label' => label, 'fields' => []}
      end

      # @return [Secret::Store::Base, nil] Default store of option `vault`, `nil` if not configured
      def vault
        context.vault.store
      end

      # @return [Secret::Store::Base] Default store of option `vault`, raises if not configured
      def vault_required
        context.vault.store(mandatory: true)
      end
    end
  end
end
