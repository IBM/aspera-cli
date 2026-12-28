# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../assert'
require_relative '../environment'
require_relative 'egress'
require_relative 'error'
require_relative '../secret/hider'
require 'singleton'

module Aspera
  module Cli
    # Security level: restricts the features that access local resources (files, environment, network) or execute code.
    # On the command line, the default level is `low`: the user can do anything that the account is allowed to do.
    # It can be raised, for example in MCP server mode, where commands come from a client.
    #
    # @!method self.instance
    #   Returns the singleton instance of Security
    #   @return [Security] the singleton instance
    class Security
      include Singleton

      # Security levels, from least to most restrictive
      LEVELS = %i[low medium high].freeze
      # Extended-value handlers restricted by security level, with the levels that allow them
      # `zlib`: a small value can decompress to gigabytes (decompression bomb), a limit on its size would not limit the number of values
      EXTENDED_VALUE_LEVELS = {
        ruby: %i[low],
        uri:  %i[low],
        env:  %i[low],
        zlib: %i[low],
        file: %i[low medium]
      }.freeze
      # Levels that allow processing a secret (e.g. by an extended value): the result could reveal it, as only declared values are hidden
      SECRET_PROCESSING_LEVELS = %i[low].freeze
      # Sources (`Option::Source`) of an option value set by the one who starts the process (environment, defaults, the program itself), not by a client.
      # A value from a preset is not one of them: a preset can also be given by the client (e.g. `--preset=@json:...`), see #add_configured.
      OPERATOR_SOURCES = %i[default code env].freeze
      # Keys of an object that receive its secrets, when its schema has no `x-sent-to`, see #check_credentials_in
      DEFAULT_SENT_TO = %w[url].freeze
      # Names of values of the configuration hidden as secrets, but that are identifiers, sent to other hosts than the secret: `crn` (instance of IBM Cloud)
      IDENTIFIERS = %w[crn].freeze
      # Min length of a secret looked for in any text of a request: a shorter one may be a common word (e.g. in a path),
      # it is found only as the whole value of a key whose name denotes a secret
      SECRET_IN_TEXT_LENGTH = 12
      # At levels `medium` and `high`, maximum delay, in seconds, asked by a server (`Retry-After`) for which a request is retried, see #retry_delay_allowed?
      RETRY_DELAY_MAX = 60
      private_constant :IDENTIFIERS, :SECRET_IN_TEXT_LENGTH, :RETRY_DELAY_MAX
      private_constant :DEFAULT_SENT_TO, :EXTENDED_VALUE_LEVELS, :SECRET_PROCESSING_LEVELS, :OPERATOR_SOURCES

      def initialize
        reset
      end

      # Back to default: level `low`, no allowed path, not locked, no value read from the configuration
      # @return [nil]
      def reset
        @level = nil
        @default_level = LEVELS.first
        @allowed_paths = []
        @writable_paths = []
        @own_folders = []
        @locked = nil
        # Value => names of the keys that hold it
        @configured_values = {}
        @service_urls = Set.new
        @trusted_origins = nil
        nil
      end

      # @return [Symbol] Level set by option `security`, else default level
      def level = @level || @default_level

      # Set by option `security`.
      # When locked, the value can only be set again to the current one.
      # @param value [Hash] `level`, `allowed_paths` and `writable_paths`, see schema `SecurityOptions`
      # @return [nil]
      def options=(value)
        Aspera.assert_type(value, Hash, type: BadArgument) { 'security' }
        # When locked, each command starts with the empty value of a Hash option: not a change
        return if @locked && value.empty?
        value = value.transform_keys(&:to_sym)
        new_level = value[:level]&.to_sym
        Aspera.assert_values(new_level, LEVELS, type: BadArgument) { 'security.level' } unless new_level.nil?
        new_paths = existing_real_paths(value[:allowed_paths], 'allowed_paths')
        new_writable_paths = existing_real_paths(value[:writable_paths], 'writable_paths')
        if @locked
          Aspera.assert((new_level || @default_level).eql?(level) && new_paths.eql?(@allowed_paths) && new_writable_paths.eql?(@writable_paths), type: BadArgument) do
            "security cannot be changed #{@locked}"
          end
          return
        end
        @level = new_level
        @allowed_paths = new_paths
        @writable_paths = new_writable_paths
        nil
      end

      # Prevent further changes, e.g. by commands of an MCP client
      # @param reason [String] For error messages, e.g. `in MCP server mode`
      # @param default [Symbol, nil] Level if not set by option
      # @return [nil]
      def lock(reason, default: nil)
        Aspera.assert_values(default, LEVELS) unless default.nil?
        @default_level = default unless default.nil?
        @locked = reason
        nil
      end

      # @param max_level [Symbol, nil] `security:` attribute of an option or command: most restrictive level that allows it, `nil` for any level
      # @return [Boolean] `true` if the feature is available at current level
      def allowed?(max_level)
        max_level.nil? || LEVELS.index(level) <= LEVELS.index(max_level)
      end

      # Features that execute code (own or downloaded), or load code, declare `security: :low`.
      # @param max_level [Symbol, nil] `security:` attribute of an option or command
      # @param what      [String] Feature, e.g. `option notify.template`
      # @raise [BadArgument] If the feature is refused at current level
      def check_level(max_level, what)
        return if allowed?(max_level)
        raise BadArgument, "#{what}: disabled by security level #{level}: use level #{max_level} (#{where_to_set})"
      end

      # The commands of the clients are executed one at a time (`mcp server`): the options that make a command wait have a maximum (`x-security-max` in the schema),
      # so that a client cannot keep the others waiting for ever. The one who starts the process can give more (configuration, environment).
      # @param maximum [Numeric] Maximum value at levels `medium` and `high`
      # @param what    [String]  Feature, e.g. `option http.retry_max`
      # @yieldreturn [Numeric] Value given by a client, evaluated only if the level has a maximum
      # @raise [BadArgument] If the value is refused at current level
      def check_maximum(maximum, what)
        return if level.eql?(:low) || yield <= maximum
        raise BadArgument, "#{what}: maximum #{maximum} at security level #{level}: set it in the configuration, or use level low (#{where_to_set})"
      end

      # Same as #check_maximum, for a delay chosen by a server, itself maybe chosen by a client
      # @param delay [Numeric] Delay, in seconds, that a server asks before the request is sent again
      # @return [Boolean] `false` if the request shall not be retried at current level
      def retry_delay_allowed?(delay) = level.eql?(:low) || delay <= RETRY_DELAY_MAX

      # A value stored to be used later (e.g. in a preset) is evaluated when used, maybe at another level (e.g. `low` on the command line).
      # So it must not use an extended value that is refused at current level, e.g. `@val:@ruby:...`.
      # @param value [Object] Value to store (`Hash`, `Array`, `String`)
      # @param what  [String] What stores the value, e.g. `preset option ts`
      # @raise [BadArgument] If the value contains an extended value refused at current level
      def check_stored_value(value, what)
        case value
        when Hash then value.each { |k, v| [k, v].each { |item| check_stored_value(item, what) } }
        when Array then value.each { |v| check_stored_value(v, what) }
        when String
          EXTENDED_VALUE_LEVELS.each do |handler, levels|
            next if levels.include?(level) || !value.include?("@#{handler}:")
            raise BadArgument, "#{what}: cannot store @#{handler}: extended value, disabled by security level #{level} (#{where_to_set})"
          end
        end
        nil
      end

      # @param handler [Symbol] Extended-value handler
      # @raise [BadArgument] If the handler is refused at current level, with the level that allows it and where to set it
      def check_extended_value(handler)
        allowed = EXTENDED_VALUE_LEVELS[handler]
        return if allowed.nil? || allowed.include?(level)
        # the least permissive level that allows it
        needed = handler.eql?(:file) ? "level #{allowed.last} with the file in security.allowed_paths" : "level #{allowed.last}"
        raise BadArgument, "@#{handler}: extended value is disabled by security level #{level}: use #{needed} (#{where_to_set}), or give the value itself"
      end

      # A secret (e.g. read by `@vault:`, `@secret:`, `@preset:`) is hidden in results only as declared: the result of processing it
      # could reveal it (e.g. split by `@list:`, in an error message of `@json:`, short value in a text by `@extend:`, converted as name of parameter).
      # @param what [String] What processes the value, e.g. `@list`
      # @param hint [String] What to do instead
      # @yieldreturn [Boolean] `true` if the value contains a secret, evaluated only if the level refuses it
      # @raise [BadArgument] If the value contains a secret and processing it is refused at current level
      def check_secret_processing(what, hint: 'give the secret as the whole value')
        return if SECRET_PROCESSING_LEVELS.include?(level) || !yield
        raise BadArgument, "#{what}: cannot process a secret at security level #{level}, as the result could reveal it: #{hint}, or use level low (#{where_to_set})"
      end

      # Declare values of the configuration of the server: read from a preset (by its name) or the vault, or set in the environment of the process.
      # The provenance of a value is known by the value itself, whatever the way it is referenced (`--preset=<name>`, `@preset:`, `@vault:`, in a preset),
      # so that #check_credential_host knows that a secret is the one of the server, and that a URL is one of its configuration.
      # @param value [Object] Value read: a `String`, or a `Hash` or `Array` of values
      # @param key   [String, Symbol, nil] Name of the value (e.g. key of the preset, option), so that #check_egress knows a secret; in a `Hash`: its keys
      # @return [Object] The value
      def add_configured(value, key: nil)
        case value
        when Hash then value.each { |k, v| add_configured(v, key: k) }
        when Array then value.each { |v| add_configured(v, key: key) }
        when String
          (@configured_values[value] ||= Set.new).add(key.to_s)
          @trusted_origins = nil
        end
        value
      end

      # URL of a service that receives secrets of the configuration, though it is not in the configuration: fixed in the code of a plugin
      # (e.g. authentication service of a cloud), or given by a server. To call before the first request, else refused by #check_egress.
      # The default value of an option is declared by the option: not to declare here.
      # @param url  [String]      URL of the service, `http` or `https`: its scheme, host and port are accepted
      # @param from [String, nil] For a URL given by a server, or derived from its URL: URL of this server, as in the configuration.
      #   The URL is not declared if this one is chosen by a client. `nil`: URL fixed in the code, never a value given by a client or a server
      # @return [String] `url`
      # @api public
      def service_url(url, from: nil)
        Aspera.assert(!Egress.origin(url).nil?) { "URL of a service: #{url}" }
        # The exact URL, not only its host: with another path, a client could make the server give a URL of its choice (e.g. redirect)
        if from.nil? || configured?(from) || @service_urls.include?(from)
          @service_urls.add(url)
          @trusted_origins = nil
        end
        url
      end

      # Last check of a secret of the configuration, where it leaves: at levels `medium` and `high`, a request with such a secret, in any part,
      # is refused unless it goes to the origin (scheme, host, port) of a URL of the configuration, or of a service (#service_url).
      # For another protocol (SSH, SMTP, transfer), only the host is compared: the configuration may give it alone, or in a URL with another scheme or port.
      # In addition to the checks where the secret comes in (#check_credential_host, #check_credentials_in): those know only the names of options and keys, and are made
      # before anything is sent; this one knows the values, whatever the way that they were given.
      # Not found: a token obtained with a secret, a secret in a stream.
      # @param url   [String, nil] URL of the request (with its path), or address as given to an option
      # @param host  [String, nil] Host, when there is no URL
      # @param parts [Hash{Symbol => Object}] Parts of the request before serialization, e.g. `headers`, `query`, `body`, and what signs it (`auth`: `private_key`)
      # @return [nil]
      # @raise [BadArgument] If, at level `medium` or `high`, a secret of the configuration would be sent to another host
      def check_egress(url: nil, host: nil, **parts)
        return if level.eql?(:low) || (url.nil? ? trusted_host?(host) : trusted_url?(url))
        secrets = configured_secrets
        path, = {url: url, host: host, **parts}.flat_map { |name, value| Egress.texts(value, name.to_s) }.find { |_, key, text| secret_in?(text, key, secrets) }
        return if path.nil?
        # Not shown if the secret is in the address itself
        destination = (host || Egress.origin(url) unless %w[url host].include?(path)) || 'this address'
        raise BadArgument, "#{path}: a secret of the configuration cannot be sent to #{destination}, which is not in the configuration, at security level #{level}: " \
          "use the URL of the configuration, or give the secret itself (#{where_to_set})"
      end

      # The configuration is the one of the operator: at levels `medium` and `high`, a command that shows it to the client (presets, entries of the vault)
      # shows the names of its values, and only the values that the block accepts by their name (e.g. `url`, `username`).
      # A secret is known by the name of its key (see `Secret::Hider#secret?`), but it can be stored under any name, e.g. `key`: the other texts and numbers are hidden.
      # @param data [Object] Preset, entry of the vault, or a part of it; not modified
      # @param key  [String, Symbol, nil] Name of `data` in the structure that holds it
      # @yieldparam key [String, Symbol, nil] Name of a text or number
      # @yieldreturn [Boolean] `true` if a value with this name is shown
      # @return [Object] `data` at level `low`, else a copy with the other texts and numbers replaced with the marker of hidden secrets
      def shown_configuration(data, key = nil, &shown)
        return data if level.eql?(:low)
        case data
        when Hash then data.to_h { |name, value| [name, shown_configuration(value, name, &shown)] }
        when Array then data.map { |value| shown_configuration(value, key, &shown) }
        when String, Numeric then yield(key) ? data : Secret::Hider.instance.hidden_marker
        else data
        end
      end

      # @param value [Object] Value of an option
      # @return [Boolean] `true` if the value was read from the configuration, see #add_configured
      def configured?(value)
        value.is_a?(String) && @configured_values.key?(value)
      end

      # @param value  [Object]      Value of an option
      # @param source [Symbol, nil] Source of the option value (`Option::Source`)
      # @return [Boolean] `true` if the value is the one of the operator: read from the configuration (see #add_configured), or set in the environment
      def operator_value?(value, source)
        configured?(value) || OPERATOR_SOURCES.include?(source)
      end

      # @param url        [String, nil] Value of option `url`
      # @param url_source [Symbol, nil] Source of option `url` (`Option::Source`)
      # @return [Boolean] `true` if, at level `medium` or `high`, the URL is chosen by a client: neither read from the configuration nor set in the environment
      def client_url?(url, url_source)
        !level.eql?(:low) && !url.nil? && !operator_value?(url, url_source)
      end

      # A secret of the server must not be sent to a host (option `url`) chosen by a client, so that a client cannot redirect the saved credentials of the server
      # to a host it controls: at levels `medium` and `high`, a secret of the server can be sent only to a URL of its configuration.
      # A secret is the one of the server when it is read from the configuration (preset, vault), whatever the way it is referenced (e.g. `@preset:<name>.password`),
      # or when it comes from an operator source (environment). Same for the URL.
      # The configuration cannot be changed by a client at these levels (commands that write presets and the vault are refused), so its URLs are the ones of the operator.
      # A secret of the server sent to the URL of another of its presets is not refused.
      # @param what          [String]      For the error message, e.g. `option password`
      # @param secret        [Object]      Value of the secret option
      # @param secret_source [Symbol, nil] Source of the secret option value (`Option::Source`)
      # @param url           [String, nil] Value of option `url`
      # @param url_source    [Symbol, nil] Source of option `url`
      # @param hint          [String]      For the error message: how to send a secret to that URL
      # @raise [BadArgument] If, at level `medium` or `high`, the secret is the one of the server, and the URL is not one of its configuration
      def check_credential_host(what:, secret:, secret_source:, url:, url_source:, hint: 'use the preset that has both the URL and the secret')
        # The secret is not the one of the server (the client's own), or the URL is one of the configuration
        return unless client_url?(url, url_source) && operator_value?(secret, secret_source)
        raise BadArgument, "#{what}: a secret of the configuration cannot be sent to a URL that is not in the configuration at security level #{level}: " \
          "#{hint}, or give the secret itself (#{where_to_set})"
      end

      # Same as #check_credential_host for the secret keys (by name, see `Secret::Hider#secret?`) of a `Hash`, at any depth,
      # e.g. the parameters of agent `node` in option `transfer`, or option `smtp`.
      # A secret is sent to the hosts of the object that holds it, and of the objects that enclose it (e.g. the token obtained with the secret of `smtp.oauth`
      # goes to `smtp.server`): the keys named by `x-sent-to` in the schema of the object (e.g. `server` in `SmtpOptions`), else key `url`.
      # So a client cannot keep the secret of a preset and change only its host (a `Hash` option of the command line is merged with the one of the preset).
      # The provenance of a key is known only by its value, see #add_configured.
      # @param value  [Object]              Value of an option: a `Hash` or an `Array` is checked
      # @param what   [String]              For the error message, e.g. `option transfer`
      # @param schema [Schema::Reader, nil] Schema of the value, for `x-sent-to`
      # @param hosts  [Array<Array(String, Symbol)>] Other hosts that receive the secrets of the value (e.g. other options), with their source (`Option::Source`)
      # @raise [BadArgument] If, at level `medium` or `high`, a secret of the configuration is sent to a host that is not in the configuration
      def check_credentials_in(value, what:, schema: nil, hosts: [])
        return if level.eql?(:low)
        each_secret_and_hosts(value, schema, [], hosts) do |path, secret, secret_hosts|
          secret_hosts.each do |host, host_source|
            check_credential_host(what: "#{what}: #{path.join('.')}", secret: secret, secret_source: nil, url: host, url_source: host_source)
          end
        end
      end

      # Path of a local file given by the user, to read it: checked with the security level (option `security`), to call before any read.
      # At level `medium`, the real path is checked, so that neither `..` nor a symbolic link leads outside of allowed paths.
      # A missing file gets the same error as a file outside allowed paths: no information on other files.
      # @param path [String] Path of a file to read
      # @return [String] Path to read
      # @raise [BadArgument] If reading the file is refused at current level
      # @api public
      def readable_path(path)
        path = File.expand_path(path)
        case level
        when :low then path
        when :medium
          real_path = File.realpath(path) rescue nil
          Aspera.assert(!real_path.nil? && @allowed_paths.any? { |allowed| Environment.inside_folder?(real_path, allowed) }, type: BadArgument) do
            "no such file in security.allowed_paths: #{path}"
          end
          real_path
        else raise BadArgument, "reading files is disabled by security level #{level}"
        end
      end

      # Read a local file chosen by the caller, e.g. `@file:`, or a command that reads a file to display something about it.
      # For the local files of an upload, see `readable_path` in `TransferAgent#start`.
      # @param path [String] Path of a file to read
      # Other arguments are those of `File.read`, e.g. `binmode: true` for bytes
      # @return [String] Content of the file
      # @raise [BadArgument] If reading the file is refused at current level
      def read_file(path, ...) = File.read(readable_path(path), ...)

      # A file or folder found by a command, e.g. in a folder given by the client, can be outside of allowed paths (symbolic link):
      # the command skips it, instead of failing. Same rules as `readable_path`.
      # @param path [String] Path of a file or folder to read
      # @return [Boolean] `true` if reading it is allowed at current level
      def readable_path?(path)
        readable_path(path)
        true
      rescue BadArgument
        false
      end

      # Path of a local file or folder given by the user, to write it: checked with the security level (option `security`), to call before any write.
      # Writing a file where the client chooses (e.g. downloaded file) could replace a file that is used later (e.g. plugin, shell startup file).
      # At level `medium` and `high`, files can be written only in `writable_paths` (none by default): the real path of the folder is checked,
      # so that neither `..` nor a symbolic link leads outside of them.
      # @param path [String] Local path of a file or folder to write, that may not exist yet
      #   (not called for a transfer agent that writes on a remote system, see `Agent::Base#local_files?`)
      # @return [String] Path to write: unchanged at level `low` (no restriction), else the real path
      # @raise [BadArgument] If writing is refused at current level
      # @api public
      def writable_path(path)
        return path if level.eql?(:low)
        path = File.expand_path(path)
        # The first existing parent gives the real path, the missing part contains no link.
        # A symbolic link exists even when its target does not (`File.exist?` follows it): writing creates its target, wherever it is
        existing = path
        missing = []
        until File.exist?(existing) || File.symlink?(existing) || File.dirname(existing).eql?(existing)
          missing.unshift(File.basename(existing))
          existing = File.dirname(existing)
        end
        Aspera.assert(File.exist?(existing), type: BadArgument) do
          "writing is refused by security level #{level}: symbolic link to a missing file: #{existing}"
        end
        real_path = File.join(File.realpath(existing), *missing)
        Aspera.assert((@writable_paths + @own_folders).any? { |allowed| Environment.inside_folder?(real_path, allowed) }, type: BadArgument) do
          "writing is refused by security level #{level}: not in security.writable_paths: #{path} (#{where_to_set})"
        end
        real_path
      end

      # Execute the block with a folder created, then deleted, by the command (e.g. its temporary folder), where it writes files:
      # `writable_path` accepts it, as the client did not choose it. Do not use it for a folder given by the client.
      # @param folder [String] Folder, that exists
      # @return [Object] Value of the block
      def with_own_folder(folder)
        previous = @own_folders
        @own_folders = [*previous, File.realpath(folder)]
        yield
      ensure
        @own_folders = previous
      end

      # @return [String] Where to set the level, for error messages
      def where_to_set
        @locked.nil? ? 'option security' : "option security when starting, as it cannot be changed #{@locked}"
      end

      private

      # @param url [String] URL, or address of the configuration without scheme, e.g. `127.0.0.1:55002`
      # @return [Boolean] `true` if it is in the configuration, or has the origin of a URL of the configuration or of a service
      def trusted_url?(url) = configured?(url) || trusted_origins.include?(Egress.origin(url))

      # @param host [String, nil] Host name or address
      # @return [Boolean] `true` if it is in the configuration, alone or in a URL
      def trusted_host?(host) = configured?(host) || trusted_origins.any? { |origin| URI.parse(origin).hostname.casecmp?(host.to_s) }

      # @return [Set<String>] Scheme, host and port of the URLs of the configuration and of the services
      def trusted_origins
        @trusted_origins ||= [*@configured_values.keys.grep(%r{\A\w+://}), *@service_urls].filter_map { |url| Egress.origin(url) }.to_set
      end

      # @return [Array<String>] Secrets of the configuration, by the names of their keys
      def configured_secrets
        @configured_values.filter_map do |value, keys|
          value if !value.empty? && keys.any? { |key| Secret::Hider.instance.secret_name?(key) && !IDENTIFIERS.include?(key.downcase) }
        end
      end

      # @param text    [String]        Text in the request
      # @param key     [String]        Name of its key
      # @param secrets [Array<String>] Secrets of the configuration
      # @return [Boolean] `true` if the text is, or contains, one of the secrets
      def secret_in?(text, key, secrets)
        return true if secrets.any? { |secret| secret.length >= SECRET_IN_TEXT_LENGTH ? text.include?(secret) : text.eql?(secret) && Secret::Hider.instance.secret?(key, text) }
        signing = Egress.private_key(text)
        !signing.nil? && secrets.any? { |secret| signing.eql?(Egress.private_key(secret, secrets)) }
      end

      # @param value  [Object]              Value or part of it
      # @param schema [Schema::Reader, nil] Schema of `value`, if known
      # @param path   [Array]               Keys from the value of the option to `value`
      # @param hosts  [Array<Array(String, Symbol)>] Hosts of the objects that enclose `value`, with their source (`nil`: in the value)
      # @yieldparam path   [Array]          Keys of the secret
      # @yieldparam secret [String]         Value of the secret
      # @yieldparam hosts  [Array<Array(String, Symbol)>] Hosts that receive it
      # @return [nil]
      def each_secret_and_hosts(value, schema, path, hosts, &block)
        case value
        when Hash
          host_keys = schema&.current&.fetch('x-sent-to', nil) || DEFAULT_SENT_TO
          hosts += host_keys.filter_map { |name| value.find { |key, _| key.to_s.eql?(name) }&.last }.grep(String).map { |host| [host, nil] }
          value.each do |key, item|
            if Secret::Hider.instance.secret?(key, item)
              yield(path + [key], item, hosts)
            else
              each_secret_and_hosts(item, sub_schema(schema, 'properties', key.to_s), path + [key], hosts, &block)
            end
          end
        when Array
          value.each_with_index { |item, index| each_secret_and_hosts(item, sub_schema(schema, 'items'), path + [index], hosts, &block) }
        end
        nil
      end

      # @param schema [Schema::Reader, nil] Schema
      # @param keys   [Array<String>]       Path in the schema
      # @return [Schema::Reader, nil] Schema at path, `nil` if not declared
      def sub_schema(schema, *keys)
        return if schema.nil? || !schema.current.dig(*keys).is_a?(Hash)
        schema.dig(*keys)
      end

      # @param paths [Array<String>, nil] Paths given to option `security`
      # @param key   [String] Name of key, for error messages
      # @return [Array<String>] Real paths
      def existing_real_paths(paths, key)
        Array(paths).map do |path|
          path = File.expand_path(path)
          Aspera.assert(File.exist?(path), type: BadArgument) { "security.#{key}: no such file or folder: #{path}" }
          File.realpath(path)
        end
      end
    end
  end
end
