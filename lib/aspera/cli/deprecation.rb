# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'version'
require_relative '../assert'

module Aspera
  module Cli
    # Deprecation of a feature (e.g. an option).
    # Of the gem by default; of a plugin released apart from the gem (bundle with a `version`): `last` is a version of the plugin.
    # @!attribute last    [String]      Last released version supporting the feature without deprecation, e.g. `4.25.0`
    # @!attribute message [String]      What to use instead, e.g. `use --out.level`
    # @!attribute plugin  [String, nil] Name of the plugin whose version is `last`, `nil`: version of the gem
    # @!attribute version [String, nil] Current version of the plugin, with `plugin`
    # @!attribute key     [String, nil] For an option: key of the option of type `Hash` that replaces it, e.g. `out.level` (or this option alone, e.g. `http`):
    #   the value is given to this key, with its source, so that the source with the highest priority wins, whatever the form it uses, see `Parser#key_setter`
    # @!attribute convert [Symbol, #call, nil] With `key`: gives the value of the key from the one of the option; a Symbol is a method of the target of the callbacks, as `on_set`
    Deprecation = Struct.new(:last, :message, :plugin, :version, :key, :convert, keyword_init: true) do
      def initialize(**kwargs)
        super
        Aspera.assert_type(last, String) { 'deprecation last' }
        Aspera.assert(plugin.nil?.eql?(version.nil?)) { 'deprecation: plugin and version go together' }
        current = version || VERSION
        Aspera.assert(Gem::Version.correct?(last) && Gem::Version.correct?(current) && Gem::Version.new(last) < Gem::Version.new(current)) do
          "deprecation: last (#{last}) must be a released version#{" of plugin #{plugin}" unless plugin.nil?}, before #{current}"
        end
        Aspera.assert_type(message, String) { 'deprecation message' }
        Aspera.assert(convert.nil? || !key.nil?) { 'deprecation: convert goes with key' }
      end

      # @return [String] Last version without deprecation, with the name of the plugin if any, e.g. `4.25.0` or `slack 1.3.0`
      def after = [plugin, last].compact.join(' ')

      # @return [String] e.g. `deprecated after 4.25.0: use --out.level`, `deprecated after slack 1.3.0: use --channel`
      def to_s = "deprecated after #{after}: #{message}"

      class << self
        # @param value [Deprecation, Hash, nil] Deprecation, or its attributes: `{last:, message:}`, and optionally `key:`, `convert:`
        # @return [Deprecation, nil]
        def create(value)
          case value
          when nil, Deprecation then value
          when Hash then new(**value)
          else Aspera.error_unexpected_value(value.class) { 'deprecation, expect Hash {last:, message:}' }
          end
        end
      end
    end
    # Last released version in which the commands of `config` moved or replaced since (e.g. `config transferd`, `config ascp install`, `config preset update`) were not deprecated
    Deprecation::CONFIG_COMMANDS_LAST = '4.28.0'
  end
end
