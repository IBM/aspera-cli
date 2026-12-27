# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../hash_ext'
require_relative '../../environment'
require_relative '../../log'
require_relative '../../assert'
require_relative 'base'
require_relative '../../yaml'
require 'openssl'
require 'yaml'
using Aspera::HashExt

module Aspera
  module Secret
    module Store
      # Manage secrets in a simple Hash
      class EncryptedHash < Base
        LEGACY_CIPHER_NAME = 'aes-256-cbc'
        DEFAULT_CIPHER_NAME = 'aes-256-cbc'
        FILE_TYPE = 'encrypted_hash_vault'
        FILE_KEYS = %w[version type cipher data].sort.freeze
        FILE_KEYS_KDF = (%w[kdf] + FILE_KEYS).sort.freeze
        # PBKDF2 parameters for new vaults
        KDF_ITERATIONS = 200_000
        KDF_DIGEST = 'SHA256'
        KDF_SALT_BYTES = 16
        private_constant :LEGACY_CIPHER_NAME, :DEFAULT_CIPHER_NAME, :FILE_TYPE, :FILE_KEYS, :FILE_KEYS_KDF,
          :KDF_ITERATIONS, :KDF_DIGEST, :KDF_SALT_BYTES
        PARAMETERS = %i[file password].freeze

        class << self
          # `password` is the value, or `@file:<path>`
          def arguments(params)
            params.merge(password: Bootstrap.new('password', params[:password]))
          end
        end

        # The vault file is read when used, and again when it, or the file of the password, is modified.
        # It is created by the first `set`.
        # @param file     [String]            Vault file
        # @param password [String, Bootstrap] Password of vault file: the value, or a `Bootstrap`
        def initialize(file:, password:)
          super()
          Aspera.assert_type(file, String) { 'path to vault file' }
          @path = file
          @password = password.is_a?(Bootstrap) ? password : Bootstrap.new('password', password)
          # Modification times of vault file (`nil` if absent) and file of password, when read, `nil` before
          @mtimes = nil
          @lock = Mutex.new
          Log.dump(:vault_file, File.expand_path(@path))
        end

        def info
          return {
            file: @path
          }
        end

        def all
          result = []
          secrets.each do |label, values|
            normal = values.symbolize_keys
            normal[:label] = label
            CONTENT_KEYS.each { |k| normal[k] = '' unless normal.key?(k) }
            result.push(normal)
          end
          return result
        end

        # set a secret
        # @param options [Hash] with keys :label, :username, :password, :url, :description
        def set(options)
          validate_set(options)
          label = options.delete(:label)
          with_lock do
            assert_new_label(label)
            secrets_unlocked[label] = options.symbolize_keys
            save
          end
        end

        def get(label:, exception: true)
          Aspera.assert(secrets.key?(label), type: NotFound) { "Label not found: #{label}" } if exception
          result = secrets[label].clone
          result[:label] = label if result.is_a?(Hash)
          return result
        end

        def delete(label:)
          with_lock do
            Aspera.assert(secrets_unlocked.key?(label), type: NotFound) { "Label not found: #{label}" }
            secrets_unlocked.delete(label)
            save
          end
        end

        def change_password(password)
          secrets
          # Generate new KDF params so a password change also re-salts the vault
          # (and migrates a legacy vault to PBKDF2)
          @legacy_key = false
          @kdf_params = nil
          @cipher = cipher(password)
          @password = Bootstrap.new('password', password)
          save
        end

        # Modification time of vault file
        def read_reference(ref)
          raise Error, "no vault file: #{@path}" unless File.exist?(@path)
          super.merge(updated_time: @mtimes&.first)
        end

        # Modification time of vault file
        def read_fields(ref)
          raise Error, "no vault file: #{@path}" unless File.exist?(@path)
          super.merge(updated_time: @mtimes&.first)
        end

        # Write a new secret by reference: label = path of reference, fields within CONTENT_KEYS
        # @param ref    [Reference]          Reference without field
        # @param fields [Hash<String,String>] Field name → value
        # @return [Hash] `version: nil`, `updated_time: nil`
        def write_reference(ref, fields)
          symbol_fields = fields.transform_keys(&:to_sym)
          unsupported = symbol_fields.keys - CONTENT_KEYS
          raise Error, "unsupported fields: #{unsupported.join(', ')}, use #{CONTENT_KEYS.join(', ')}" unless unsupported.empty?
          with_lock do
            assert_new_label(ref.path)
            secrets_unlocked[ref.path] = symbol_fields
            save
          end
          {version: nil, updated_time: nil}
        end

        private

        # @return [Hash] Secrets: label → fields (caller must hold file lock)
        def secrets_unlocked
          @all_secrets
        end

        # @return [Hash] Secrets: label → fields, reloaded if file changed
        def secrets
          @lock.synchronize do
            mtimes = current_mtimes
            unless mtimes.eql?(@mtimes)
              load_file(@password.value)
              @mtimes = mtimes
            end
          end
          @all_secrets
        rescue SystemCallError => e
          raise Error, e.message
        end

        # Acquire a file lock and reload secrets, then yield, then save.
        # Prevents two concurrent processes (web + ascli) from overwriting each other.
        def with_lock
          lock_path = "#{@path}.lock"
          File.open(lock_path, File::CREAT | File::RDWR, 0o600) do |lf|
            # Same owner as the vault file, so that it can be locked by whoever owns the vault, not only by who created the lock file
            give_owner(lock_path, File.stat(@path)) if File.exist?(@path)
            lf.flock(File::LOCK_EX)
            # Reload inside the lock so we see any write done by another process
            load_file(@password.value)
            @mtimes = current_mtimes
            yield
          end
        rescue SystemCallError => e
          raise Error, e.message
        end

        # @return [Array<Time, nil>] Modification times of vault file (`nil` if absent) and file of password (`nil` for a value)
        def current_mtimes
          [File.exist?(@path) ? File.mtime(@path) : nil, @password.mtime]
        end

        # Read and decrypt vault file, if it exists
        # @param password [String] Password of vault file
        def load_file(password)
          @all_secrets = {}
          @cipher_name = DEFAULT_CIPHER_NAME
          @kdf_params = nil
          # true when the vault was created by v4.26.0 (password padded with zeros, no KDF)
          @legacy_key = false
          vault_encrypted_data = nil
          if File.exist?(@path)
            vault_file = File.read(@path)
            if vault_file.start_with?('---')
              vault_info = Yaml.safe_load(vault_file)
              Aspera.assert_type(vault_info, Hash, type: Error) { "Invalid vault file: #{@path}" }
              sorted_keys = vault_info.keys.sort
              Aspera.assert(sorted_keys == FILE_KEYS || sorted_keys == FILE_KEYS_KDF, type: Error) { "Invalid vault file: #{@path}: #{sorted_keys}" }
              @cipher_name = vault_info['cipher']
              @kdf_params  = vault_info['kdf']
              # vault created before PBKDF2 was introduced (v4.26.0 format: no kdf field)
              @legacy_key = @kdf_params.nil?
              vault_encrypted_data = vault_info['data']
            else
              # legacy vault file (binary, pre-YAML format)
              @cipher_name = LEGACY_CIPHER_NAME
              @legacy_key = true
              vault_encrypted_data = File.read(@path, mode: 'rb')
            end
          end
          # setting password also creates the cipher
          @cipher = cipher(password)
          @all_secrets = decrypt(vault_encrypted_data) unless vault_encrypted_data.nil?
        end

        # @param data [String] Encrypted secrets
        # @return [Hash] Secrets
        # @raise [AuthenticationError] Wrong password
        def decrypt(data)
          Yaml.safe_load(@cipher.decrypt(data)) || {}
        rescue OpenSSL::Cipher::CipherError, Psych::Exception
          # Psych: rarely, a wrong key gives valid padding, then garbage
          raise AuthenticationError, "cannot decrypt #{@path} (password?)"
        end

        # Minimal cipher wrapper using OpenSSL, compatible with the SymmetricEncryption
        # binary format: a 6-byte header "@EnC\x00\x00" followed by AES ciphertext
        # produced with a zero IV (encoding: :none, no random IV in header).
        class OsslCipher
          HEADER = "@EnC\x00\x00".b.freeze
          HEADER_SIZE = HEADER.bytesize

          def initialize(cipher_name, key)
            @cipher_name = cipher_name
            @key         = key
          end

          def encrypt(plaintext)
            c = OpenSSL::Cipher.new(@cipher_name)
            c.encrypt
            c.key = @key
            c.iv  = "\x00".b * c.iv_len
            HEADER + c.update(plaintext.b) + c.final
          end

          def decrypt(ciphertext)
            body = ciphertext.b[HEADER_SIZE..]
            c = OpenSSL::Cipher.new(@cipher_name)
            c.decrypt
            c.key = @key
            c.iv  = "\x00".b * c.iv_len
            (c.update(body) + c.final).force_encoding(Encoding::UTF_8)
          end
        end

        # Derive an AES key from `new_password`.
        # @legacy_key is true for vaults created by v4.26.0 or earlier (no kdf field):
        #   key = password truncated/zero-padded to key_bytes (same as symmetric-encryption did).
        # Otherwise PBKDF2 is used. When @kdf_params is nil (new vault or password change)
        # a fresh salt is generated; when already set (existing vault) it is reused.
        def cipher(new_password)
          key_bytes = @cipher_name.split('-')[1].to_i / Environment::BITS_PER_BYTE
          key =
            if @legacy_key
              # Replicate the v4.26.0 key derivation: password + NUL padding, truncated to key_bytes
              (new_password + ("\x00" * key_bytes))[0, key_bytes]
            else
              if @kdf_params.nil?
                # New vault or password change: generate a fresh salt
                salt = OpenSSL::Random.random_bytes(KDF_SALT_BYTES)
                @kdf_params = {
                  'algo'       => 'PBKDF2',
                  'digest'     => KDF_DIGEST,
                  'iterations' => KDF_ITERATIONS,
                  'salt'       => [salt].pack('m0') # base64, no newlines
                }
              end
              salt = @kdf_params['salt'].unpack1('m0')
              OpenSSL::KDF.pbkdf2_hmac(
                new_password,
                salt:       salt,
                iterations: @kdf_params['iterations'],
                length:     key_bytes,
                hash:       @kdf_params['digest']
              )
            end
          OsslCipher.new(@cipher_name, key)
        end

        # Give the owner and group of a stat to a file, if allowed (only root can give a file to another user)
        # @param path [String]    File to change
        # @param stat [File::Stat] Owner and group to set
        def give_owner(path, stat)
          return if File.stat(path).uid.eql?(stat.uid) && File.stat(path).gid.eql?(stat.gid)
          File.chown(stat.uid, stat.gid, path)
        rescue SystemCallError, NotImplementedError => e
          Log.log.debug { "cannot set owner of #{path}: #{e.message}" }
        end

        # Save current data to file atomically (temp file + rename) so a concurrent reader
        # never sees a partial file.
        # The file that is replaced keeps its owner, group and mode.
        def save
          vault_info = {
            'version' => '1.1.0',
            'type'    => FILE_TYPE,
            'cipher'  => @cipher_name,
            'kdf'     => @kdf_params,
            'data'    => @cipher.encrypt(YAML.dump(@all_secrets))
          }
          content = YAML.dump(vault_info)
          tmp = "#{@path}.tmp#{::Process.pid}"
          begin
            File.write(tmp, content, perm: 0o600)
            if File.exist?(@path)
              stat = File.stat(@path)
              give_owner(tmp, stat)
              File.chmod(stat.mode & 0o7777, tmp)
            end
            File.rename(tmp, @path)
          rescue SystemCallError
            File.unlink(tmp) rescue nil
            raise
          end
          # Secrets in memory are those of the file
          @mtimes = current_mtimes
        end
      end
    end
  end
end
