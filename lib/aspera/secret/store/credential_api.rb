# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../reference'

module Aspera
  module Secret
    module Store
      # Generic credentials of Windows Credential Manager, with the Win32 functions of `advapi32.dll`.
      # https://learn.microsoft.com/en-us/windows/win32/api/wincred/
      #
      # A credential is a `Hash`:
      # - `target`: name of the credential, unique, not case-sensitive
      # - `username`, `comment`: text or `nil`
      # - `blob`: secret, bytes
      # - `attributes`: name → value (bytes)
      class CredentialApi
        # Name of Win32 function → number of arguments: all are pointers, or 32-bit integers (`:int`)
        FUNCTIONS = {
          read:      ['CredReadW', %i[pointer int int pointer]],
          write:     ['CredWriteW', %i[pointer int]],
          delete:    ['CredDeleteW', %i[pointer int int]],
          enumerate: ['CredEnumerateW', %i[pointer int pointer pointer]],
          free:      ['CredFree', %i[pointer]]
        }.freeze
        TYPE_GENERIC = 1
        # Kept after logoff, not copied to other computers (roaming profile)
        PERSIST_LOCAL_MACHINE = 2
        ERROR_NOT_FOUND = 1168
        ERROR_NO_SUCH_LOGON_SESSION = 1312
        # Encoding of strings of functions `...W`
        WIDE = Encoding::UTF_16LE
        POINTER_SIZE = [0].pack('J').bytesize
        # Pointers are aligned: 4 more bytes after an odd number of 32-bit integers on 64-bit Windows
        PADDING = POINTER_SIZE.eql?(8) ? 'x4' : ''
        # `CREDENTIALW`: Flags, Type, TargetName, Comment, LastWritten (2), CredentialBlobSize, CredentialBlob, Persist,
        # AttributeCount, Attributes, TargetAlias, UserName
        CREDENTIAL_FORMAT = "L2J2L3#{PADDING}JL2J3".freeze
        # `CREDENTIAL_ATTRIBUTEW`: Keyword, Flags, ValueSize, Value
        ATTRIBUTE_FORMAT = 'JL2J'
        CREDENTIAL_SIZE = ([0] * 13).pack(CREDENTIAL_FORMAT).bytesize
        ATTRIBUTE_SIZE = ([0] * 4).pack(ATTRIBUTE_FORMAT).bytesize
        private_constant :FUNCTIONS, :TYPE_GENERIC, :PERSIST_LOCAL_MACHINE, :ERROR_NOT_FOUND, :ERROR_NO_SUCH_LOGON_SESSION,
          :WIDE, :POINTER_SIZE, :PADDING, :CREDENTIAL_FORMAT, :ATTRIBUTE_FORMAT, :CREDENTIAL_SIZE, :ATTRIBUTE_SIZE

        class << self
          # `fiddle` is part of Ruby: a default gem before 4.0, then a bundled gem, which can be removed, and which Bundler loads only if declared
          # @raise [Error] `fiddle` is not available
          def load_fiddle
            require 'fiddle'
          rescue LoadError
            raise Error, 'type credential_manager requires gem fiddle: gem install fiddle (with Bundler: add it to the Gemfile)'
          end

          # @return [Hash{Symbol => #call}] Functions of `advapi32.dll`, by key of `FUNCTIONS`
          def native_functions
            library = Fiddle.dlopen('advapi32.dll')
            types = {pointer: Fiddle::TYPE_VOIDP, int: Fiddle::TYPE_INT}
            # Calling convention of the Win32 API: different from the default one only on 32-bit Windows
            convention = Fiddle::Function.const_defined?(:STDCALL) ? Fiddle::Function::STDCALL : Fiddle::Function::DEFAULT
            # `need_gvl`: no other Ruby thread runs until the error code is read, else it is sometimes lost (code 0)
            FUNCTIONS.transform_values do |name, arguments|
              Fiddle::Function.new(library[name], arguments.map { |type| types.fetch(type) }, name.eql?('CredFree') ? Fiddle::TYPE_VOID : Fiddle::TYPE_INT, convention, need_gvl: true)
            end
          end

          # @return [Integer] Error code of the last function called by this thread
          def last_error
            Fiddle.win32_last_error.to_i
          end
        end

        def initialize
          self.class.load_fiddle
          @functions = self.class.native_functions
        end

        # @param target [String] Name of the credential
        # @return [Hash, nil] Credential, `nil` if not found
        def read(target)
          name = wide(target)
          fetch(:read, name, TYPE_GENERIC, 0) { |address| credential(address) }
        end

        # Create or replace a credential
        # @param credential [Hash] Credential
        def write(credential)
          # The buffers are referenced here until the end of the call
          buffers = []
          attributes = credential[:attributes].map do |name, value|
            [address(wide(name), buffers), 0, value.bytesize, address(value, buffers)].pack(ATTRIBUTE_FORMAT)
          end
          structure = [
            0,
            TYPE_GENERIC,
            address(wide(credential[:target]), buffers),
            address(wide(credential[:comment]), buffers),
            0,
            0,
            credential[:blob].bytesize,
            address(credential[:blob], buffers),
            PERSIST_LOCAL_MACHINE,
            attributes.length,
            attributes.empty? ? 0 : address(attributes.join, buffers),
            0,
            address(wide(credential[:username]), buffers)
          ].pack(CREDENTIAL_FORMAT)
          call(:write, structure, 0)
          nil
        end

        # @param target [String] Name of the credential
        # @return [Boolean] `false` if not found
        def delete(target)
          call(:delete, wide(target), TYPE_GENERIC, 0)
        end

        # @param prefix [String] Beginning of the names of credentials
        # @return [Array<Hash>] Generic credentials
        def list(prefix)
          count = "\0".b * 4
          filter = wide("#{prefix}*")
          found = fetch(:enumerate, filter, 0, count) do |array|
            pointers = memory(array, count.unpack1('L') * POINTER_SIZE).unpack('J*')
            pointers.filter_map { |address| credential(address) }
          end
          found || []
        end

        private

        # Calls a function whose last argument receives the address of a result, and releases the result
        # @yieldparam address [Integer] Address of the result
        # @return [Object, nil] Value of block, `nil` if not found
        def fetch(function, *)
          result = "\0".b * POINTER_SIZE
          return unless call(function, *, result)
          address = result.unpack1('J')
          begin
            yield(address)
          ensure
            @functions.fetch(:free).call(address)
          end
        end

        # @return [Boolean] `false` if there is no such credential
        # @raise [Error] Other failure
        def call(function, *)
          return true unless @functions.fetch(function).call(*).zero?
          code = self.class.last_error
          name = FUNCTIONS.fetch(function).first
          case code
          when ERROR_NOT_FOUND
            raise Error, "#{name}: credential not found" if function.eql?(:write)
            false
          when ERROR_NO_SUCH_LOGON_SESSION
            raise Error, 'Windows Credential Manager is not available in this logon session (e.g. SSH, WinRM): use a desktop session, or a scheduled task run with the password of the user'
          else
            raise Error, "#{name}: Windows error #{code} (see: net helpmsg #{code})"
          end
        end

        # @param address [Integer] Address of a `CREDENTIALW`
        # @return [Hash, nil] Credential, `nil` if it is not a generic one
        def credential(address)
          _, type, target, comment, _, _, blob_size, blob, _, attribute_count, attributes, _, username =
            memory(address, CREDENTIAL_SIZE).unpack(CREDENTIAL_FORMAT)
          return unless type.eql?(TYPE_GENERIC)
          {
            target:     text(target),
            username:   text(username),
            comment:    text(comment),
            blob:       memory(blob, blob_size),
            attributes: Array.new(attribute_count) do |index|
              name, _, size, value = memory(attributes + (index * ATTRIBUTE_SIZE), ATTRIBUTE_SIZE).unpack(ATTRIBUTE_FORMAT)
              [text(name), memory(value, size)]
            end.to_h
          }
        end

        # @param data    [String, nil]   Bytes, `nil` for a null pointer
        # @param buffers [Array<Object>] Receives the objects to keep as long as the address is used
        # @return [Integer] Address of the bytes
        def address(data, buffers)
          return 0 if data.nil?
          pointer = Fiddle::Pointer[data]
          buffers.push(data, pointer)
          pointer.to_i
        end

        # @param address [Integer] Address, `0` for no data
        # @param size    [Integer] Number of bytes
        # @return [String] Copy of the bytes
        def memory(address, size)
          return ''.b if address.zero? || size.zero?
          Fiddle::Pointer.new(address)[0, size].b
        end

        # @param value [String, nil] Text
        # @return [String, nil] Bytes in UTF-16, with the end of string
        def wide(value)
          "#{value}\0".encode(WIDE).b unless value.nil?
        end

        # @param address [Integer] Address of a UTF-16 string, `0` for none
        # @return [String, nil] Text in UTF-8
        def text(address)
          return if address.zero?
          length = 0
          length += 2 until memory(address + length, 2).eql?("\0\0".b)
          memory(address, length).force_encoding(WIDE).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
        end
      end
    end
  end
end
