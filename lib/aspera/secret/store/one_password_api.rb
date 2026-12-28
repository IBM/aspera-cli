# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../rest/call_error'
require_relative '../hider'
require_relative '../reference'
require_relative 'base'
require_relative 'one_password_base'
require_relative 'quiet_client'

module Aspera
  module Secret
    module Store
      # Manage secrets using the 1Password Connect REST API
      # https://developer.1password.com/docs/connect/connect-api-reference/
      class OnePasswordApi < Base
        include OnePasswordBase

        PARAMETERS = %i[url token vault_id].freeze
        # They would change the meaning of a filter
        REGEX_NOT_IN_FILTER = /["\\]/
        HTTP_NOT_FOUND = '404'
        private_constant :REGEX_NOT_IN_FILTER, :HTTP_NOT_FOUND

        # @param url      [String] Base URL of the 1Password Connect server (e.g. http://localhost:8080)
        # @param token    [String] Bearer token (Connect token or service-account token): the value, or `@file:<path>`, read at each request
        # @param vault_id [String] ID of the 1Password vault to operate on
        def initialize(url:, token:, vault_id:)
          super()
          @vault_id = vault_id
          @token = Bootstrap.new('token', token)
          @api = QuietClient.new(base_url: url)
          # The client is used by one thread at a time
          @lock = Mutex.new
        end

        def info
          {
            url:      @api.base_url,
            vault_id: @vault_id
          }
        end

        def all
          items.filter_map { |item| read_item(item['id']) }
        end

        def ids
          items.map { |item| {id: item['id'], label: item['title']} }
        end

        def set(options)
          validate_set(options)
          Aspera.assert(resolve_id(options[:label], exception: false).nil?) { "secret #{options[:label]} already exist, delete first" }
          # The body of the request is in logs, with the password in key `value`
          Secret::Hider.instance.add_secret_values(options[:password])
          request(:create, items_path, build_item(options))
          nil
        end

        def get(label:, id: nil, exception: true)
          iid = id || resolve_id(label, exception: exception)
          secret = read_item(iid) unless iid.nil?
          raise NotFound, "Secret '#{label || id}' not found" if secret.nil? && exception
          secret
        end

        def delete(label:, id: nil)
          iid = id || resolve_id(label, exception: true)
          request(:delete, "#{items_path}/#{iid}")
          nil
        end

        private

        def items_path = "v1/vaults/#{@vault_id}/items"

        # @param operation [Symbol] Method of `Rest::Client`
        # @param arguments [Array]  Its arguments
        # @return [Object] Body of response
        def request(operation, *arguments)
          @lock.synchronize { @api.public_send(operation, *arguments, headers: {'Authorization' => "Bearer #{@token.value}"}) }
        end

        # @return [Array<Hash>] Items of the vault, without their fields
        def items = request(:read, items_path)

        # @return [Hash, nil] Secret with its `id`, `nil` if there is no such item
        def read_item(id)
          item_to_secret(request(:read, "#{items_path}/#{id}")).merge(id: id)
        rescue Rest::CallError => e
          raise unless e.response.code.eql?(HTTP_NOT_FOUND)
          nil
        end

        # @return [Array<Hash>] Items with this title, without their fields
        def items_titled(title)
          return items.select { |item| item['title'].eql?(title) } if title.match?(REGEX_NOT_IN_FILTER)
          request(:read, items_path, {filter: "title eq \"#{title}\""})
        end

        # Resolve an item id from its title, or else from its id; raises if ambiguous or missing
        def resolve_id(label, exception: true)
          found = items_titled(label)
          raise NotFound, "Multiple secrets found with label '#{label}': use id to disambiguate" if found.length > 1
          # No title matches: the identifier may be an item id
          found = items.select { |item| item['id'] == label } if found.empty?
          raise NotFound, "Secret '#{label}' not found" if found.empty? && exception
          found.first&.fetch('id')
        end

        def build_item(options)
          fields = []
          fields << {'id' => FIELD_USERNAME, 'type' => 'STRING',    'value' => options[:username]}    if options[:username]
          fields << {'id' => FIELD_PASSWORD, 'type' => 'CONCEALED', 'value' => options[:password]}    if options[:password]
          fields << {'id' => FIELD_NOTES_ID, 'type' => 'STRING',    'value' => options[:description]} if options[:description]
          item = {
            'title'    => options[:label],
            'category' => ITEM_CATEGORY.upcase,
            'vault'    => {'id' => @vault_id},
            'fields'   => fields
          }
          # Website of the item
          item['urls'] = [{'href' => options[:url], 'primary' => true}] if options[:url]
          item
        end
      end
    end
  end
end
