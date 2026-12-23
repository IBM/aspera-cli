# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require_relative 'preset_manager'
require_relative 'security'

module Aspera
  module Cli
    # Resolves the secret (password) for a given URL + username pair.
    # Injected into Context as :secret_finder so that any component
    # (plugins, Plugins::Aoc::Api, ...) can look up secrets without going through Plugins::Config.
    class SecretFinder
      # Special value for the :secret option that triggers a preset lookup
      PRESET_MAGIC = 'PRESET'

      # @param options [Parser]       CLI options manager (provides :secret)
      # @param presets [PresetManager] preset resolver (provides #lookup_preset_name and #read_key)
      def initialize(options, presets)
        @options = options
        @presets = presets
      end

      # Return the secret for the given URL + username.
      # If the :secret option equals 'PRESET', the preset store is searched for a
      # matching url/username entry and its 'password' field is returned: the secret of a preset goes to the URL of that preset.
      # Else the value of option `secret` is returned, for any `url`: a URL that may come from a server (e.g. the URL of a node returned by
      # Aspera on Cloud, which a client can change), not from option `url`. So, at levels `medium` and `high`, a secret of the configuration
      # is refused for a URL that is not in the configuration, see `Security#check_credential_host` (option `secret` is declared with `sent_to: false`).
      # @param url        [String]      URL that receives the secret
      # @param username   [String]      User name, or access key
      # @param url_source [Symbol, nil] `Option::Source` of the URL when the caller knows it, e.g. `:code` for a URL fixed by the code (not chosen by a client),
      #   `nil`: that of option `url` if it is the same URL, else none (from a server)
      # @return [String, nil] The secret, `nil` if none
      # @raise [BadArgument] If, at level `medium` or `high`, a secret of the configuration would be sent to a URL that is not in the configuration
      def lookup(url:, username:, url_source: nil)
        secret_option = @options.option_def(:secret)
        secret = @options.get_option(:secret)
        if secret.eql?(PRESET_MAGIC)
          name = @presets.lookup_preset_name(url: url, username: username)
          return if name.nil?
          Log.log.debug { "Found preset #{name} with URL and username" }
          # Read as `@preset:<name>.password`: reference evaluated (e.g. `@vault:`), secret hidden, and the values of the preset (the secret, its URL, hosts)
          # declared as read from the configuration, see #check_sent_to
          return @presets.read_key(name, 'password')
        end
        url_value, url_source = url_source.nil? ? url_and_source(url) : [url, url_source]
        Security.instance.check_credential_host(
          what:          "option secret (access key #{username} at #{url})",
          secret:        secret,
          secret_source: secret_option.source,
          url:           url_value,
          url_source:    url_source,
          hint:          "set option secret to #{PRESET_MAGIC} with a preset that has url #{url}, username #{username} and the secret in password"
        )
        secret
      end

      # A secret returned by #lookup can also go to another host than the URL it was found for, e.g. in the token of the transfers of a node
      # (Basic authentication: access key and secret) to its transfer endpoint given by Aspera on Cloud, which a client can change.
      # At levels `medium` and `high`, a secret of the configuration is refused for a host that is not in the configuration.
      # @param secret [String] Secret returned by #lookup
      # @param host   [String] Host or URL that receives the secret
      # @param what   [String] For the error message: what receives the secret
      # @param hint   [String] For the error message: how to send the secret to that host
      # @raise [BadArgument] If, at level `medium` or `high`, a secret of the configuration would be sent to a host that is not in the configuration
      def check_sent_to(secret:, host:, what:, hint:)
        # The value of option `secret`, or the password of a preset (#lookup with `PRESET`), declared as read from the configuration
        secret_source = secret.eql?(@options.get_option(:secret)) ? @options.option_def(:secret).source : nil
        host, host_source = url_and_source(host)
        Security.instance.check_credential_host(what: what, secret: secret, secret_source: secret_source, url: host, url_source: host_source, hint: hint)
      end

      private

      # The URL that receives the secret, with its source: that of option `url` if it is the same URL, e.g. the Node API of plugin `node`
      # (its base URL is normalized), else none (from a server).
      # @param url [String] URL that receives the secret
      # @return [Array(String, Symbol)] URL and its `Option::Source` (`nil` if not option `url`)
      def url_and_source(url)
        return [url, nil] unless @options.option_declared?(:url)
        url_option = @options.option_def(:url)
        same = url_option.value.is_a?(String) && url.is_a?(String) && PresetManager.canonical_url(url_option.value).eql?(PresetManager.canonical_url(url))
        same ? [url_option.value, url_option.source] : [url, nil]
      end
    end
  end
end
