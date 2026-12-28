# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative '../reference'
require_relative 'base'
require 'json'

module Aspera
  module Secret
    module Store
      # A store where the value of a secret is a text, without fields. Rule, the same for all these stores:
      # - a text that is a JSON object has the fields of this object
      # - another text has one field: `password`, the default field of references
      #
      # The class defines `read_secret(path, options = {})`:
      # - `path` is the label of the secret, or the path of a reference, and `options` those of the reference
      # - it returns a Hash: `value` (`String`, `nil` if it is binary), `version`, `updated_time`, and `id` if the store has one
      # - it raises `NotFound` if there is no such secret, and `Unreadable` if only this secret cannot be read
      module TextSecrets
        # This secret cannot be read, but others may be, e.g. no permission for this one: not for an error of connection or authentication
        class Unreadable < Error
        end

        # The value of the secret is not a text
        class BinaryValue < Unreadable
          def initialize(message = 'the secret has a binary value: not supported') = super
        end

        # Secrets that can be read: with a warning for the others. A secret deleted since the listing is not in the result
        def all
          ids.filter_map do |item|
            get(**item, exception: false)
          rescue Unreadable => e
            Log.log.warn { "#{item[:label]}: #{e.message}" }
            nil
          end
        end

        # Same fields as a reference: `label` and `id` are not those added by `get`
        def get_field(label:, field:)
          readable_fields(text_fields(read_secret(label)))[field.to_sym]
        end

        # @param label     [String]  Label of the secret
        # @param exception [Boolean] Raise if not found
        # @return [Hash, nil] Fields that a reference can read, `label`, and `id` if the store has one. `nil` if not found and `exception` is `false`
        def get(label:, exception: true)
          secret = read_secret(label)
          readable_fields(text_fields(secret)).merge(label: label, **secret.slice(:id))
        rescue NotFound
          raise if exception
          nil
        end

        # The field is `password` by default
        def read_reference(ref)
          secret = read_secret(ref.path, ref.options)
          {value: field_value(text_fields(secret), ref, default: Base::DEFAULT_FIELD), **secret.slice(:version, :updated_time)}
        end

        # A binary value has no field
        def read_fields(ref)
          secret = read_secret(ref.path, ref.options)
          fields = secret[:value].nil? ? [] : field_names(text_fields(secret))
          {fields: fields, **secret.slice(:version, :updated_time)}
        end

        private

        # @param secret [Hash] Result of `read_secret`
        # @return [Hash<String,Object>] Fields of the secret
        # @raise [BinaryValue]
        def text_fields(secret)
          text = secret[:value]
          raise BinaryValue if text.nil?
          json_object(text) || {Base::DEFAULT_FIELD => text}
        end

        # @param text [String] Value of a secret
        # @return [Hash, nil] Fields of the value when it is a JSON object, `nil` for another text
        def json_object(text)
          data = JSON.parse(text)
          data if data.is_a?(Hash)
        rescue JSON::ParserError
          nil
        end
      end
    end
  end
end
