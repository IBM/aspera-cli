# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../environment'
require_relative 'base'
require_relative 'one_password_base'
require 'json'

module Aspera
  module Secret
    module Store
      # Manage secrets using the 1Password CLI (`op`)
      # https://developer.1password.com/docs/cli/
      class OnePasswordCli < Base
        include OnePasswordBase

        OP_EXECUTABLE = 'op'
        private_constant :OP_EXECUTABLE
        PARAMETERS = %i[vault account].freeze

        # @param vault   [String, nil] Name or ID of the 1Password vault (optional, uses default vault if omitted)
        # @param account [String, nil] Account shorthand for `op` (optional, uses default account if omitted)
        def initialize(vault: nil, account: nil)
          super()
          @vault   = vault
          @account = account
        end

        def info
          h = {}
          h[:vault]   = @vault   unless @vault.nil?
          h[:account] = @account unless @account.nil?
          h
        end

        def all
          items = op_json('item', 'list', '--categories', ITEM_CATEGORY)
          return items.map do |item|
            item_to_secret(op_json('item', 'get', item['id'])).merge(id: item['id'])
          end
        end

        def ids
          op_json('item', 'list', '--categories', ITEM_CATEGORY).map { |item| {id: item['id'], label: item['title']} }
        end

        def set(options)
          validate_set(options)
          assert_new_label(options[:label])
          args = ['item', 'create', '--category', ITEM_CATEGORY, "--title=#{options[:label]}"]
          args << "--url=#{options[:url]}" if options[:url]
          # `op` reads an item template from its standard input when it is not a terminal (always the case here):
          # fields are given in the template, which also keeps the secret out of the command line
          fields = []
          fields << {id: FIELD_USERNAME, type: 'STRING', purpose: 'USERNAME', label: FIELD_USERNAME, value: options[:username]} if options[:username]
          fields << {id: FIELD_PASSWORD, type: 'CONCEALED', purpose: 'PASSWORD', label: FIELD_PASSWORD, value: options[:password]} if options[:password]
          fields << {id: FIELD_NOTES_ID, type: 'STRING', purpose: 'NOTES', label: FIELD_NOTES_ID, value: options[:description]} if options[:description]
          op_capture(*args, stdin_data: JSON.generate({fields: fields}), exception: true)
          nil
        end

        def get(label:, id: nil, exception: true)
          output = on_item('get', id || label, '--format=json')
          if output.nil?
            raise NotFound, "Secret '#{label}' not found" if exception
            return
          end
          full = JSON.parse(output)
          return item_to_secret(full).merge(id: full['id'])
        end

        def delete(label:, id: nil)
          raise NotFound, "Secret '#{label}' not found" if on_item('delete', id || label).nil?
          nil
        end

        private

        # Execute a command of `op` on one item
        # @param command    [String]        `get` or `delete`
        # @param identifier [String]        Title or id of the item
        # @param options    [Array<String>] Options of the command
        # @return [String, nil] Output of `op`, `nil` if there is no such item
        # @raise [NotFound] Several items
        # @raise [Error] Other failure
        def on_item(command, identifier, *options)
          # The identifier may come from a reference given by a client
          raise Error, "invalid name: #{identifier}: it would be an option of #{OP_EXECUTABLE}" if identifier.start_with?('-')
          stdout, stderr, status = op_capture('item', command, identifier, *options, exception: false)
          return stdout if status.success?
          raise NotFound, "Multiple secrets found with label '#{identifier}': use id to disambiguate, or option vault to restrict" if stderr.to_s.match?(/more than one item/i)
          return if stderr.to_s.match?(/isn't an item|not found/i)
          # Other failures (e.g. not signed in) must not be reported as a missing secret
          # `op` prefixes its messages with `[ERROR] <date> <time>`
          raise Error, "1Password CLI failed for '#{identifier}': #{stderr.to_s.sub(%r{\A\[ERROR\]\s+\d{4}/\d\d/\d\d\s+[\d:]+\s+}, '').strip}"
        end

        def common_flags
          flags = []
          flags.push('--vault',   @vault)   unless @vault.nil?
          flags.push('--account', @account) unless @account.nil?
          flags
        end

        def op_json(*args)
          stdout, = op_capture(*args, '--format=json', exception: true)
          JSON.parse(stdout)
        end

        # @param stdin_data [String, nil] Data sent to standard input of `op` (e.g. an item template)
        def op_capture(*args, exception: true, stdin_data: nil)
          # The output may have secrets: not in logs
          kwargs = {mode: :capture, exception: exception, log_output: false}
          kwargs[:stdin_data] = stdin_data unless stdin_data.nil?
          Environment.instance.class.secure_execute(OP_EXECUTABLE, *args, *common_flags, **kwargs)
        rescue Errno::ENOENT
          raise Error, "#{OP_EXECUTABLE} not found: install 1Password CLI (https://developer.1password.com/docs/cli/)"
        end
      end
    end
  end
end
