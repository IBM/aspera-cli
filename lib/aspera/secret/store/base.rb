# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../reference'
require 'ipaddr'
require 'net/http'
require 'openssl'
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
        # Options accepted in a listing (`list_folder`)
        LIST_OPTIONS = [].freeze
        # Field of secret when the reference has none
        DEFAULT_FIELD = 'password'
        # Errors of a connection to a server
        NETWORK_ERRORS = [SystemCallError, SocketError, IOError, Timeout::Error, OpenSSL::SSL::SSLError, Net::ProtocolError, Net::HTTPBadResponse].freeze
        # Segments of a path that a server could read as another path
        INVALID_SEGMENTS = ['', '.', '..'].freeze
        private_constant :NETWORK_ERRORS, :INVALID_SEGMENTS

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

          private

          # @param error [StandardError] Error raised by the store
          # @return [String, nil] Reason of a failed connection to a server, `nil` for another error
          def network_reason(error)
            "cannot connect: #{error.message}" if NETWORK_ERRORS.any? { |type| error.is_a?(type) }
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
            # Not `assert_type`: its message has the value, which may be a password, e.g. `1234` in YAML
            Aspera.assert(v.is_a?(String), type: Error) { "#{k}: expecting a text, but have #{v.class}" }
          end
          Aspera.assert(!options[:label].to_s.empty?, 'label is required', type: Error)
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
          check_options(ref.options, self.class::REFERENCE_OPTIONS)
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
        # @param options [Hash<String,String>] Options of the listing
        # @return [Array<Hash>] `name` (label), `folder` (`false`), by name
        # @raise [Error] Unsupported option, or a folder
        def list_folder(path, options = {})
          check_options(options, self.class::LIST_OPTIONS)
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

        # @param name  [String] Name of a parameter of the store, for the error
        # @param value [Object] Value of the parameter
        # @return [String] The value
        # @raise [ParameterError] Not a text, empty, or with a control character
        def text_parameter(name, value)
          valid = value.is_a?(String) && !value.empty? && !value.match?(/[[:cntrl:]]/)
          raise ParameterError, "#{name}: expecting a text" unless valid
          value
        end

        # URL of a server that receives credentials or gives secrets, which are not sent in clear on the network:
        # `https`, or `http` to this computer only (e.g. simulator)
        # @param name [String]  Name of the parameter of the store, for the error
        # @param url  [Object]  Value of the parameter
        # @param path [Boolean] `true` if the URL can have a path
        # @return [String] URL without `/` at the end
        # @raise [ParameterError] Not such a URL
        def server_url(name, url, path: true)
          uri = URI.parse(url.to_s)
          secure = uri.is_a?(URI::HTTPS) || (uri.is_a?(URI::HTTP) && loopback?(uri.hostname.to_s))
          only_server = [uri.userinfo, uri.query, uri.fragment].all?(&:nil?) && (path || ['', '/'].include?(uri.path))
          raise URI::InvalidURIError unless secure && only_server && !uri.hostname.to_s.empty?
          url[0..url.rindex(%r{[^/]})]
        rescue URI::InvalidURIError
          raise ParameterError, "#{name}: expecting https://<host>[:<port>]#{'[/<path>]' if path} (http:// only for localhost)", cause: nil
        end

        # @param host [String] Host name or IP address
        # @return [Boolean] The host is this computer
        def loopback?(host)
          host.casecmp?('localhost') || IPAddr.new(host).loopback?
        rescue IPAddr::Error
          false
        end

        # @param path [String] Path of a secret or folder, segments are separated by `/`
        # @raise [Error] A segment is empty, `.` or `..`: the server could read another path than the one that was checked
        def check_path(path)
          raise Error, "invalid path: #{path}" if path.split('/', -1).any? { |segment| INVALID_SEGMENTS.include?(segment) }
        end

        # @return [Float] Time in seconds, not changed when the clock of the computer is set: for durations
        def monotonic_time
          ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
        end

        # @param folder [String] Folder, `/` at the end optional, empty for the top
        # @return [String] Beginning of the names of its secrets: ends with `/`, empty for the top
        def folder_prefix(folder)
          folder = folder.delete_suffix('/')
          folder.empty? ? '' : "#{folder}/"
        end

        # Content of a folder, for a store without folders, but where names of secrets contain `/`
        # @param names  [Array<String>] Names of all secrets
        # @param folder [String]        Folder, see `folder_prefix`
        # @return [Array<Hash>] Result of `list_folder`
        def folder_entries(names, folder)
          prefix = folder_prefix(folder)
          entries = names.select { |name| name.start_with?(prefix) }.map do |name|
            rest = name.delete_prefix(prefix)
            # A `/` at the beginning is part of the name
            slash = rest.index('/', 1)
            {name: rest[0...slash], folder: !slash.nil?}
          end
          sort_entries(entries.uniq)
        end

        # @param entries [Array<Hash>] `name`, `folder`
        # @return [Array<Hash>] By name, a folder before the secret of same name
        def sort_entries(entries)
          entries.sort_by { |entry| [entry[:name], entry[:folder] ? 0 : 1] }
        end

        # @param options   [Hash<String,String>] Options of a reference or of a listing
        # @param supported [Array<String>]       Names of supported options
        # @raise [Error] Unsupported option
        def check_options(options, supported)
          unsupported = options.keys - supported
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

        # @param data [Hash<String,Object>] Fields of secret
        # @return [Hash<Symbol,String>] Fields that a reference can read, with the same values
        def readable_fields(data)
          field_names(data).to_h { |name| [name.to_sym, data[name].to_s] }
        end

        # @param data    [Hash]        Fields of secret, keys String or Symbol
        # @param ref     [Reference]   Reference with field
        # @param default [String, nil] Field when reference has none, `nil`: field required
        # @return [String] Value of field, not empty
        # @raise [NotFound] No such field, or empty
        def field_value(data, ref, default: nil)
          field = ref.field || default
          raise Error, 'field required: #<field>' if field.nil?
          value = data.key?(field.to_sym) ? data[field.to_sym] : data[field]
          case value
          when nil then raise NotFound, "no field: #{field}"
          # Not a value to use: same rule as `field_names`
          when '' then raise NotFound, "field #{field} is empty"
          when String then value
          when Numeric, true, false then value.to_s
          else raise Error, "field #{field} is not a string"
          end
        end
      end
    end
  end
end
