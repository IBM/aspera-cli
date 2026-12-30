# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/assert'
require_relative '../../lib/aspera/secret/store/encrypted_hash'
require_relative 'paths'
require 'json'

# Temporary copy, in an encrypted file, of the secrets that the test configuration reads in its vault (`@vault:<label>.<field>`).
# The vault (e.g. 1Password) is then read only once, at the start: it can be locked during the tests.
# The password of the file is only in the environment of the tests: random, never written.
module TestVault
  # Copy of the secrets, in the temporary folder: deleted by `rake clobber`
  FILE = Paths::TMP / 'test_vault.bin'
  # Environment variable with the password of the file
  PASSWORD_VAR = 'TEST_VAULT_PASSWORD'
  # Name of the store in option `vault`
  STORE = 'test_copy'
  # Environment variables of options `vault` and `vault_password`
  OPTION_VARS = %w[ASCLI_VAULT ASCLI_VAULT_PASSWORD].freeze
  # Tests with these tags set their own vault
  OWN_VAULT_TAGS = %i[vault tmp_conf].freeze
  # Start of a reference to a secret
  PREFIX = '@vault:'
  private_constant :STORE, :OPTION_VARS, :OWN_VAULT_TAGS, :PREFIX

  class << self
    # @param config [Hash, Array, Object] Test configuration, or a part of it
    # @return [Array<String>] References found in its values, without `@vault:`
    def references(config)
      case config
      when Hash then config.values.flat_map { |value| references(value) }.uniq
      when Array then config.flat_map { |value| references(value) }.uniq
      when String
        # The reference may follow other decoders, e.g. `@json:@vault:my_label.password`
        config.start_with?('@') && config.include?(PREFIX) ? [config.rpartition(PREFIX).last] : []
      else []
      end
    end

    # @param config [Hash] Test configuration
    # @return [Array<String>] Labels of the secrets of the default store that the configuration reads
    # @raise [Aspera::AssertError] A reference to another store: it is not copied, so it would still need this store
    def labels(config)
      refs = references(config)
      others = refs.select { |ref| ref.start_with?('//') }
      Aspera.assert(others.empty?) { "Only secrets of the default store can be copied, not: #{others.join(', ')}" }
      refs.map { |ref| ref.rpartition('.').first }.uniq
    end

    # Create the file, or replace it. Nothing is left if a secret cannot be read.
    # @param config [Hash] Test configuration
    # @yieldparam label [String] Label of a secret
    # @yieldreturn [Hash] Fields of the secret, read in the vault of the configuration
    # @return [Array<String>] Labels of the secrets copied
    def create(config)
      Aspera.assert(!password.nil?) { "Missing environment variable: #{PASSWORD_VAR}" }
      delete
      secrets = labels(config).to_h { |label| [label, yield(label)] }
      store = Aspera::Secret::Store::EncryptedHash.new(file: FILE.to_s, password: password)
      secrets.each do |label, fields|
        content = fields.transform_keys(&:to_sym).slice(*Aspera::Secret::Store::Base::CONTENT_KEYS)
        store.set(content.compact.merge(label: label))
      end
      secrets.keys
    end

    # @return [Boolean] `true` if there was a file
    def delete
      lock = Pathname.new("#{FILE}.lock")
      lock.delete if lock.exist?
      return false unless FILE.exist?
      FILE.delete
      true
    end

    # @return [Boolean] `true` if the file exists, and its password is known
    def available?
      !password.nil? && FILE.exist?
    end

    # Options that replace the vault of the test configuration, as environment variables
    # @param command [String, nil] Command of the test: only `ascli` gets the options, e.g. not the specs (test `unit`), which set their own vault
    # @param args    [Array<String>] Arguments of the test
    # @param tags    [Array<Symbol>] Tags of the test
    # @return [Hash{String => String, nil}] Variable to value, `nil` for a variable to remove. Empty if there is no copy.
    def environment(command, args, tags)
      return {} unless available?
      own_vault = !command.eql?(Aspera::Cli::Info::CMD_NAME) || tags.intersect?(OWN_VAULT_TAGS) || args.any? { |arg| arg.to_s.start_with?('--vault') }
      return OPTION_VARS.to_h { |name| [name, nil] } if own_vault
      config = {default: STORE, stores: {STORE => {type: 'file', file: FILE.to_s}}}
      OPTION_VARS.zip(["@json:#{JSON.generate(config)}", password]).to_h
    end

    private

    # @return [String, nil] Password of the file
    def password
      value = ENV.fetch(PASSWORD_VAR, nil)
      value unless value.to_s.empty?
    end
  end
end
