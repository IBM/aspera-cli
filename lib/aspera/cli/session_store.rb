# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'info'
require_relative '../assert'
require_relative '../log'
require_relative '../secret/hider'
require 'json'
require 'time'

module Aspera
  module Cli
    # Session of a plugin, saved by its command `login` (e.g. a token, cookies of a browser): a `Hash`, saved as JSON in the persistency folder,
    # under the name of the plugin (`<PLUGIN>_session`), with the date of the save (key `saved`).
    # Its secret values are declared to `Secret::Hider` when it is loaded or saved (hidden in logs and results):
    # values of keys whose names denote a secret (e.g. `token`, `password`, `client_secret`), and values of cookies (keys whose names contain `cookie`:
    # a header `<NAME>=<VALUE>; ...` and its values, cookies of a browser with their `value`, or a `Hash` by name; values of at least 16 characters).
    # @api public
    class SessionStore
      # Suffix of the identifier in the persistency folder
      ID_SUFFIX = '_session'
      # Key of the date of the save (ISO 8601, UTC)
      SAVED_KEY = 'saved'
      # Values of cookies at least this long are secrets: shorter ones are not credentials (e.g. a language, a flag), and would be hidden everywhere
      COOKIE_VALUE_LENGTH = 16
      private_constant :ID_SUFFIX, :SAVED_KEY, :COOKIE_VALUE_LENGTH

      # @param persistency [PersistencyFolder] Persistency folder of the engine
      # @param plugin      [String]            Name of the plugin
      def initialize(persistency:, plugin:)
        Aspera.assert_type(plugin, String)
        @persistency = persistency
        @plugin = plugin
      end

      # Session saved by `login`, with its secret values declared
      # @param mandatory [Boolean] `true`: error when there is no session
      # @return [Hash, nil] Session, `nil` when there is none and not mandatory
      # @raise [BadArgument] No session and mandatory: `No session of plugin <PLUGIN>: execute: ascli <PLUGIN> login`
      def load(mandatory: true)
        saved = @persistency.get(id)
        data =
          begin
            JSON.parse(saved) unless saved.nil?
          rescue JSON::ParserError => e
            Log.log.warn { "session of plugin #{@plugin}: ignored: #{e.message}" }
            nil
          end
        unless data.is_a?(Hash)
          raise BadArgument, "No session of plugin #{@plugin}: execute: #{Info::CMD_NAME} #{@plugin} login" if mandatory
          return
        end
        declare_secrets(data)
        data
      end

      # Save the session, with the date of the save, and declare its secret values
      # @param data [Hash] Session (e.g. `token`, `cookie`, `user`), with keys that are Strings
      # @return [Hash] Session saved: data with key `saved`
      def save(data)
        Aspera.assert_type(data, Hash)
        data = data.merge(SAVED_KEY => Time.now.utc.iso8601)
        declare_secrets(data)
        @persistency.put(id, JSON.generate(data))
        data
      end

      # Delete the saved session (none: nothing done)
      # @return [nil]
      def delete
        @persistency.delete(id)
        nil
      end

      private

      # @return [String] Identifier in the persistency folder
      def id = "#{@plugin}#{ID_SUFFIX}"

      # Declare the secret values of the session: by key name, and values of cookies
      # @param data [Hash] Session
      def declare_secrets(data)
        Secret::Hider.instance.add_secrets_in(data)
        declare_cookies(data)
      end

      # Declare the values of cookies, at any depth (e.g. header `Cookie` in a Hash of headers)
      # @param data [Object] Structure
      def declare_cookies(data)
        case data
        when Array then data.each { |item| declare_cookies(item) }
        when Hash
          data.each do |key, value|
            next declare_cookies(value) unless key.to_s.downcase.include?('cookie')

            Secret::Hider.instance.add_secret_values(*cookie_values(value).select { |v| v.length >= COOKIE_VALUE_LENGTH })
          end
        end
      end

      # @param value [Object] Header `<NAME>=<VALUE>; ...`, cookie of a browser (`Hash` with `value`), `Hash` by name, or a list of them
      # @return [Array<String>] Values of the cookies, and the header itself
      def cookie_values(value)
        case value
        when String then [value, *value.split(/;\s*/).filter_map { |pair| pair.split('=', 2)[1] }]
        when Array then value.flat_map { |item| cookie_values(item) }
        when Hash then value.key?('value') ? cookie_values(value['value']) : value.values.flat_map { |item| cookie_values(item) }
        else []
        end
      end
    end
  end
end
