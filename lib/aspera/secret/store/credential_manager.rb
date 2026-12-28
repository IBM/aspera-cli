# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../environment'
require_relative 'base'
require_relative 'credential_api'

module Aspera
  module Secret
    module Store
      # Manage secrets in Windows Credential Manager: generic credentials of the user, on this computer.
      # The name (target) of a credential is `<name>:<label>`, it is not case-sensitive.
      # The password is stored in UTF-16, like `cmdkey` and most tools do: each one can read the credentials of the others.
      class CredentialManager < Base
        PARAMETERS = %i[name].freeze
        # Between the name of the group and the label
        SEPARATOR = ':'
        # Attribute of the credential that holds `url`
        ATTRIBUTE_URL = 'Aspera_url'
        # Limits of Windows (measured: those of `wincred.h`, without the end of string), with the unit of the size
        LIMITS = {
          label:       [32_000, :characters],
          username:    [512, :characters],
          password:    [2560 / 2, :characters],
          url:         [256, :bytes],
          description: [255, :characters]
        }.freeze
        private_constant :SEPARATOR, :ATTRIBUTE_URL, :LIMITS

        # @param name [String] Name of the group of secrets: beginning of the names of the credentials
        def initialize(name: 'ascli')
          super()
          raise Error, 'type credential_manager: only on Windows' unless Environment.instance.os.eql?(Environment::OS_WINDOWS)
          Aspera.assert_type(name, String, type: Error) { 'name' }
          # `*`: wildcard of the function that lists credentials
          raise Error, "name: shall not be empty, nor contain #{SEPARATOR} or *" if name.empty? || name.match?(/[:*\0]/)
          @name = name
          @prefix = "#{name}#{SEPARATOR}"
          @api = CredentialApi.new
        end

        def info
          {name: @name}
        end

        def all
          @api.list(@prefix).map { |credential| secret(credential) }
        end

        # The passwords are not decoded
        def ids
          @api.list(@prefix).map { |credential| {label: label_of(credential)} }
        end

        # Store a new secret
        # @param options [Hash] `label`, `password`, `username`, `url`, `description`
        def set(options)
          validate_set(options)
          Aspera.assert(options.key?(:password), 'password is required', type: Error)
          options.each { |key, value| check_value(key, value) }
          assert_new_label(options[:label])
          @api.write(
            target:     target(options[:label]),
            username:   options[:username],
            comment:    options[:description],
            blob:       options[:password].encode(Encoding::UTF_16LE).b,
            attributes: options.key?(:url) ? {ATTRIBUTE_URL => options[:url].encode(Encoding::UTF_8).b} : {}
          )
          nil
        end

        # @param label     [String]  Label of the secret
        # @param exception [Boolean] Raise if not found
        # @return [Hash, nil] Secret, `nil` if not found and `exception` is `false`
        def get(label:, exception: true)
          credential = @api.read(target(label))
          return secret(credential) unless credential.nil?
          raise NotFound, "Secret '#{label}' not found" if exception
        end

        # @param label [String] Label of the secret
        def delete(label:)
          raise NotFound, "Secret '#{label}' not found" unless @api.delete(target(label))
          nil
        end

        private

        # @param label [String] Label of a secret
        # @return [String] Name of its credential
        # @raise [Error] Windows would use only what is before the null character: another secret
        def target(label)
          raise Error, 'label: null character not supported' if label.include?("\0")
          "#{@prefix}#{label}"
        end

        # @param credential [Hash] Credential of this store
        # @return [String] Label, with the case given when the secret was created
        def label_of(credential)
          credential[:target][@prefix.length..]
        end

        # @param credential [Hash] Credential of this store
        # @return [Hash] Secret as in other stores
        def secret(credential)
          label = label_of(credential)
          password = credential[:blob].dup.force_encoding(Encoding::UTF_16LE)
          raise Error, "secret #{label}: the password is not text in UTF-16" unless password.valid_encoding?
          {
            label:       label,
            username:    credential[:username],
            password:    password.encode(Encoding::UTF_8),
            url:         credential[:attributes][ATTRIBUTE_URL]&.dup&.force_encoding(Encoding::UTF_8),
            description: credential[:comment]
          }.compact
        end

        # Checks a value before it is given to Windows, whose errors are not clear. The value is not in the error.
        # @param key   [Symbol] Field of secret
        # @param value [String] Its value
        # @raise [Error] The value cannot be stored
        def check_value(key, value)
          raise Error, "#{key}: invalid characters for encoding #{value.encoding}" unless value.valid_encoding?
          # Texts of Windows end with a null character
          raise Error, "#{key}: null character not supported" if value.include?("\0") && !key.eql?(:password)
          limit, unit = LIMITS.fetch(key)
          size =
            case unit
            when :characters then value.encode(Encoding::UTF_16LE).bytesize / 2
            when :bytes then value.encode(Encoding::UTF_8).bytesize
            else Aspera.error_unexpected_value(unit)
            end
          raise Error, "#{key}: too long for Windows Credential Manager: #{size} #{unit}, maximum #{limit}" if size > limit
        end
      end
    end
  end
end
