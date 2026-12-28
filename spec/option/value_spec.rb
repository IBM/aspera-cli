# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/cli/option/value'

RSpec.describe(Aspera::Cli::Option::Value) do
  def hash_option(name = :opt, **)
    described_class.new(option: name, allowed: [Hash], **)
  end

  describe '#assign_value' do
    it 'merges a value of a lower source under a value set by code' do
      option = hash_option(:table_style)
      option.assign_value({'a' => 1}, source: :code)
      option.assign_value({'a' => 2, 'b' => 3}, source: :preset)
      expect(option.value).to(eq({'a' => 1, 'b' => 3}))
    end

    # Values by source, in any order of arrival: the value is the same
    [
      {plugin_preset: {'a' => 1, 'b' => 1, 'c' => 1, 'n' => {'x' => 1, 'y' => 1}}, preset: {'b' => 2, 'c' => 2, 'n' => {'x' => 2}}, env: {'c' => nil}, cmdline: {'d' => 4}},
      {default: {'a' => 0, 'l' => [0]}, preset: {'a' => [1, 2]}, code: {'l' => []}}
    ].each do |values|
      values.to_a.permutation.each do |order|
        it "merges each key by priority: #{order.map(&:first).join(', ')}" do
          option = hash_option
          order.each { |source, value| option.assign_value(value, source: source) }
          expect(option.value).to(eq(values.values.reduce { |a, b| a.merge(b) { |_, x, y| x.is_a?(Hash) ? x.merge(y) : y } }))
        end
      end
    end

    it 'sets a key by its path in the value of the lower sources, also when they come later' do
      [%i[cmdline preset], %i[preset cmdline]].each do |order|
        option = hash_option
        order.each do |source|
          case source
          when :cmdline then option.assign_value('z', source: source, path: %w[n l 1])
          when :preset then option.assign_value({'a' => 1, 'n' => {'l' => %w[x y], 'b' => 2}}, source: source)
          end
        end
        expect(option.value).to(eq({'a' => 1, 'n' => {'l' => %w[x z], 'b' => 2}}))
      end
    end

    it 'adds the values of a list' do
      option = described_class.new(option: :opt, allowed: Aspera::Cli::Option::Type::STRING_ARRAY)
      {plugin_preset: 'a', cmdline: 'b', preset: 'c'}.each { |source, value| option.assign_value(value, source: source) }
      # A list that comes later from a lower source is before the others
      expect(option.value).to(eq(%w[c a b]))
    end

    it 'ignores a value of a lower source when the value is final, also a container' do
      option = hash_option(:vault)
      option.assign_value({'a' => 1}, source: :code, final: true)
      %i[preset plugin_preset env].each { |source| option.assign_value({'b' => 2}, source: source) }
      expect(option.value).to(eq({'a' => 1}))
    end

    it 'does not check the security level of the value of a lower source when the value is final' do
      Aspera::Cli::Security.instance.lock('spec', default: :high)
      option = hash_option(:vault, security: :low)
      option.assign_value({'a' => 1}, source: :code, final: true)
      expect { option.assign_value({'b' => 2}, source: :preset) }.not_to(raise_error)
      expect { option.assign_value({'b' => 2}, source: :cmdline) }.to(raise_error(Aspera::Cli::BadArgument, /option vault: disabled by security level high/))
      expect(option.value).to(eq({'a' => 1}))
    ensure
      Aspera::Cli::Security.instance.reset
    end

    # The configuration is read-only for a client at levels `medium` and `high`: the values of a preset read from it are the ones of the operator
    it 'checks the security level of a preset given by the client, not of a preset read from the configuration' do
      Aspera::Cli::Security.instance.options = {'level' => 'high'}
      expect { hash_option(:vault, security: :low).assign_value({'a' => 1}, source: :preset) }.to(raise_error(Aspera::Cli::BadArgument, /option vault: disabled by security level high/))
      %i[preset plugin_preset].each do |source|
        option = hash_option(:vault, security: :low)
        expect { option.assign_value({'a' => 1}, source: source, configured: true) }.not_to(raise_error)
        expect(option.value).to(eq({'a' => 1}))
      end
    ensure
      Aspera::Cli::Security.instance.reset
    end
  end

  # Options with the URLs that receive a secret option, checked by `Parser#check_credential_host`
  describe '#sent_to' do
    it 'is option url for a secret option, by name' do
      %i[password apikey api_key client_secret secret ats_secret dynamic_key].each do |name|
        expect(described_class.new(option: name).sent_to).to(eq([:url]))
      end
      expect(described_class.new(option: :username).sent_to).to(eq([]))
    end

    it 'is the options declared, or none' do
      expect(described_class.new(option: :apikey, sent_to: %i[identity endpoint]).sent_to).to(eq(%i[identity endpoint]))
      expect(described_class.new(option: :crn, sent_to: :endpoint).sent_to).to(eq([:endpoint]))
      expect(described_class.new(option: :vault_password, sent_to: false).sent_to).to(eq([]))
    end

    it 'is declared only for a secret option' do
      expect { described_class.new(option: :username, sent_to: :url) }.to(raise_error(Aspera::AssertError, /username: sent_to is for a secret option/))
    end
  end

  # Keys of a `Hash` option listed in help, one line each
  describe '#help_keys' do
    def key_paths(**)
      described_class.new(option: :opt, **).help_keys.map(&:first)
    end

    it 'lists the keys of the schema, one level by default' do
      expect(key_paths(schema: Aspera::Schema::Registry::LOG_OPTIONS)).to(eq(%w[level type format secrets]))
      expect(key_paths(schema: Aspera::Schema::Registry::OUT_OPTIONS)).to(include('img'))
      expect(key_paths(schema: Aspera::Schema::Registry::OUT_OPTIONS)).not_to(include('img.reserve'))
    end

    it 'gives the schema of each key, with $ref resolved' do
      keys = described_class.new(option: :out, schema: Aspera::Schema::Registry::OUT_OPTIONS).help_keys.to_h
      expect(keys['format']['enum']).to(include('json'))
      expect(keys['img']['properties']).to(include('reserve'))
    end

    it 'lists the keys of keys down to help_depth levels, none with 0' do
      expect(key_paths(schema: Aspera::Schema::Registry::OUT_OPTIONS, help_depth: 2)).to(include('img', 'img.reserve', 'table.pivot'))
      expect(key_paths(schema: Aspera::Schema::Registry::LOG_OPTIONS, help_depth: 0)).to(eq([]))
    end

    it 'lists no key without schema, or of variants (oneOf)' do
      expect(key_paths(allowed: [Hash])).to(eq([]))
      expect(key_paths(schema: Aspera::Schema::Registry::VAULT_OPTIONS)).to(eq([]))
    end

    it 'refuses a help_depth that is not an Integer, 0 or more' do
      expect { described_class.new(option: :opt, help_depth: -1) }.to(raise_error(Aspera::AssertError, /opt: help_depth must be an Integer, 0 or more/))
      expect { described_class.new(option: :opt, help_depth: nil) }.to(raise_error(Aspera::AssertError, /help_depth/))
    end
  end
end
