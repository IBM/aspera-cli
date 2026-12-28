# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../reference'
require 'ipaddr'
require 'json'
require 'uri'

module Aspera
  module Secret
    module Store
      # Base class of stores of secrets, created by `Factory` from parameters: management by label, and read by reference (`Secret::Resolver`).
      # For references, errors are raised with the reason only, `Resolver` adds the reference.
      class Base
        CONTENT_KEYS = %i[label username password url description].freeze
        # Parameters of store: keyword arguments of `new`.
        # Secrets to access the store: the value, or `@file:<path>` (`Secret::Bootstrap`), when the type supports it.
        PARAMETERS = [].freeze
        # Options accepted in references
        REFERENCE_OPTIONS = [].freeze
        # Field of secret when the reference has none
        DEFAULT_FIELD = 'password'
        private_constant :DEFAULT_FIELD

        class << self
          # Checks the parameters of store
          # @param params [Hash] Parameters, Symbol keys
          # @raise [Error] Unsupported parameter
          def check_parameters(params)
            unsupported = params.keys - self::PARAMETERS
            raise Error, "unsupported keys: #{unsupported.join(', ')}" unless unsupported.empty?
          end

          # @param params [Hash] Parameters of store, checked, Symbol keys
          # @return [Hash] Keyword arguments of `new`
          # @raise [Error] Invalid parameter
          def arguments(params)
            params
          end

          # @param _error [StandardError] Error raised by the store
          # @return [String, nil] Reason of failure without secret, `nil` if the error is not specific to the type
          def error_reason(_error)
            nil
          end
        end

        # Returns a lightweight list: one Hash per secret with :label (and :id if the backend has one).
        # Override in subclasses that can provide this cheaply without fetching full item details.
        def ids
          all.map { |s| s.slice(:id, :label).compact }
        end

        def validate_set(options)
          Aspera.assert_type(options, Hash, type: Error) { 'options' }
          unsupported = options.keys - CONTENT_KEYS
          Aspera.assert(unsupported.empty?, type: Error) { "unsupported options: #{unsupported}, use #{CONTENT_KEYS.join(', ')}" }
          options.each_pair do |k, v|
            Aspera.assert_type(v, String, type: Error) { k.to_s }
          end
          Aspera.assert(options.key?(:label), 'label is required', type: Error)
        end

        # @return [Boolean] `true` if the type cannot create secrets
        def read_only? = false

        # Read one field of a secret by label
        # @param label [String] Label of the secret
        # @param field [String] Name of the field
        # @return [Object, nil] Value, `nil` if no such field
        def get_field(label:, field:) = get(label: label)[field.to_sym]

        # Labels are unique: `set` does not overwrite an existing secret
        def assert_new_label(label)
          Aspera.assert(get(label: label, exception: false).nil?, type: Error) { "secret #{label} already exist, delete first" }
        end

        # @param label [String] Label of a secret of `set` and `get`
        # @return [String] Path of the reference to this secret
        def reference_path(label)
          label
        end

        # Checks before access: options of reference, paths allowed by configuration
        # @param ref [Reference]
        # @raise [Error] Reference not allowed
        def check_reference(ref)
          unsupported = ref.options.keys - self.class::REFERENCE_OPTIONS
          raise Error, "unsupported options: #{unsupported.join(', ')}" unless unsupported.empty?
        end

        # Read a secret by reference: the path is the label, the field is `password` by default
        # @param ref [Reference]
        # @return [Hash] `value` (`String`), `version` (`nil` if store has no version), `updated_time` (`Time` or `nil`)
        # @raise [NotFound] No secret for the label, or no such field
        def read_reference(ref)
          entry = get(label: ref.path, exception: false)
          raise NotFound, "no label: #{ref.path}" if entry.nil?
          {value: field_value(entry, ref, default: DEFAULT_FIELD), version: nil, updated_time: nil}
        end

        # Secrets of the store that references can read, without their values: labels, no folder
        # @param path    [String]              Folder: empty, labels have no folder
        # @param options [Hash<String,String>] Options of references
        # @return [Array<Hash>] `name` (label), `folder` (`false`), by name
        # @raise [Error] Unsupported option, or a folder
        def list_folder(path, options = {})
          check_list_options(options)
          raise Error, "labels have no folder: #{path}" unless path.empty?
          ids.map { |item| {name: item[:label].to_s, folder: false} }.sort_by { |entry| entry[:name] }
        end

        # Field names of a secret by reference, without values: the path is the label
        # @param ref [Reference] Reference, its field is not used
        # @return [Hash] `fields` (`Array<String>`, fields that a reference can read), `version` (`nil`), `updated_time` (`nil`)
        # @raise [NotFound] No secret
        def read_fields(ref)
          entry = get(label: ref.path, exception: false)
          raise NotFound, "no label: #{ref.path}" if entry.nil?
          {fields: field_names(entry.reject { |name, _| name.to_s.eql?('label') }), version: nil, updated_time: nil}
        end

        # Write a new secret by reference.
        # Subclasses that support writing must override this method.
        # @param _ref    [Reference]          Reference (field is nil)
        # @param _fields [Hash<String,String>] Field name → value
        # @return [Hash] `version` (`Integer` or `nil`), `updated_time` (`Time` or `nil`)
        # @raise [Error] Always — writing is not supported by this store type
        def write_reference(_ref, _fields)
          raise Error, 'writing not supported by store type'
        end

        private

        # Secrets are not sent in clear on the network: `https`, or `http` to this computer only (e.g. simulator)
        # @param url  [String] URL of the store
        # @param name [String] Name of the parameter, for the error
        # @raise [ParameterError] Not a URL, or not secure
        def assert_secure_url(url, name)
          uri = URI.parse(url)
          return if uri.is_a?(URI::HTTPS) && !uri.hostname.to_s.empty?
          return if uri.is_a?(URI::HTTP) && loopback?(uri.hostname.to_s)
          raise ParameterError, "#{name}: expecting a URL https:// (http:// only for localhost)"
        rescue URI::InvalidURIError
          raise ParameterError, "#{name}: invalid URL"
        end

        # @param host [String] Host name or IP address
        # @return [Boolean] The host is this computer
        def loopback?(host)
          host.casecmp?('localhost') || IPAddr.new(host).loopback?
        rescue IPAddr::Error
          false
        end

        # @param text [String] Value of a secret
        # @return [Hash, nil] Fields of the value when it is a JSON object, `nil` for another text
        def json_object(text)
          data = JSON.parse(text)
          data if data.is_a?(Hash)
        rescue JSON::ParserError
          nil
        end

        # @param options [Hash<String,String>] Options of a listing: those of references
        # @raise [Error] Unsupported option
        def check_list_options(options)
          unsupported = options.keys - self.class::REFERENCE_OPTIONS
          raise Error, "unsupported options: #{unsupported.join(', ')}" unless unsupported.empty?
        end

        # @param data [Hash] Fields of secret, keys String or Symbol
        # @return [Array<String>] Names of the fields that `field_value` reads: String not empty, number or Boolean
        def field_names(data)
          data.filter_map do |name, value|
            readable = value.is_a?(String) ? !value.empty? : [Numeric, TrueClass, FalseClass].any? { |type| value.is_a?(type) }
            name.to_s if readable
          end
        end

        # @param data    [Hash]        Fields of secret, keys String or Symbol
        # @param ref     [Reference]   Reference with field
        # @param default [String, nil] Field when reference has none, `nil`: field required
        # @return [String] Value of field
        def field_value(data, ref, default: nil)
          field = ref.field || default
          raise Error, 'field required: #<field>' if field.nil?
          value = data.key?(field.to_sym) ? data[field.to_sym] : data[field]
          case value
          when nil then raise NotFound, "no field: #{field}"
          when String then value
          when Numeric, true, false then value.to_s
          else raise Error, "field #{field} is not a string"
          end
        end
      end
    end
  end
end
