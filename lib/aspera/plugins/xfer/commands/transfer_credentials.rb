# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../../assert'
require_relative '../../../cli/error'
require_relative '../../../cli/security'

module Aspera
  module Plugins
    module Xfer
      # Namespace of the files of folder `commands`: the bundle has no commands of its own, only modules mounted in `config`, and a service
      module Commands
        # Secrets of a transfer spec: at security levels `medium` and `high`, those of the server (`Cli::Security#configured?`, or given by the application)
        # are not sent to a host chosen by the client with options `ts` and `transfer`.
        module TransferCredentials
          # Paths (keys of nested `Hash`) of the parameters of a transfer spec that hold a credential for its `remote_host`
          CREDENTIAL_PATHS = [['remote_password'], ['token'], ['ssh_private_key'], ['ssh_private_key_passphrase']].freeze
          # Credentials that authenticate to `remote_host`: also a key file, e.g. of a preset (the key is not given to the host, but it opens a session there)
          HOST_CREDENTIAL_PATHS = [*CREDENTIAL_PATHS, ['ssh_private_key_path']].freeze
          # Paths of the secrets of a transfer spec: the credentials for its `remote_host`, and the secrets used by the agent
          # (encryption of files, Windows user of the node, password of the HTTP fallback proxy)
          SECRET_PATHS = [*CREDENTIAL_PATHS, ['content_protection_password'], ['password'], %w[http_fallback_proxy password]].freeze
          # Parameters with the hosts of the transfer: `remote_hosts` is set by a parameter of agent `connect`
          REMOTE_HOSTS = %w[remote_host remote_hosts].freeze
          # Parameters that describe a proxy: all the traffic of the transfer goes through it
          PROXIES = %w[proxy fasp_proxy http_fallback_proxy].freeze
          # Parameters used by the agent only, not sent to the remote host
          AGENT_PARAMETERS = %w[content_protection_password password].freeze
          # Keys of a proxy that are not its address
          PROXY_CREDENTIALS = %w[username password user pass].freeze
          private_constant :CREDENTIAL_PATHS, :HOST_CREDENTIAL_PATHS, :SECRET_PATHS, :REMOTE_HOSTS, :AGENT_PARAMETERS, :PROXY_CREDENTIALS

          class << self
            # A transfer spec built by a command holds credentials for its `remote_host` (e.g. a token of the application, or the password of a preset):
            # at levels `medium` and `high`, option `ts` cannot send them to another host, or through a proxy (it could intercept them),
            # unless that host is in the configuration (see `Security#add_configured`).
            # Credentials given in option `ts` with the host are the ones of the client.
            # @param transfer_spec      [Hash]        Final transfer spec, option `ts` merged
            # @param user_transfer_spec [Hash]        Option `ts`
            # @param application_host   [String, nil] `remote_host` of the transfer spec of the command, before option `ts`
            # @raise [Cli::BadArgument] If, at level `medium` or `high`, option `ts` changes the host of credentials that it does not give
            def check_transfer_host(transfer_spec, user_transfer_spec, application_host:)
              return if security.level.eql?(:low)
              name, = addresses(user_transfer_spec).find { |_, address| !address.eql?(application_host) && !security.configured?(address) }
              return if name.nil?
              credentials = secrets_of_server(transfer_spec, user_transfer_spec, HOST_CREDENTIAL_PATHS)
              return if credentials.empty?
              raise Cli::BadArgument, "option ts: #{name}: the credentials of the transfer (#{credentials.join(', ')}) cannot be sent to a host that is not in the configuration " \
                "at security level #{security.level}: use the host of the command, or give the credentials with the host (#{security.where_to_set})"
            end

            # The agent of option `transfer` (e.g. `node`, or `transferd` attached to a daemon) receives the final transfer spec, with its secrets:
            # at levels `medium` and `high`, an agent URL chosen by the client cannot receive the secrets of the transfer spec of the command
            # (e.g. a token of the application, the password of a preset), nor those of the configuration in option `ts`.
            # Secrets given in option `ts` are the ones of the client.
            # @param transfer_spec      [Hash]        Final transfer spec, option `ts` merged
            # @param user_transfer_spec [Hash]        Option `ts`
            # @param agent_url          [String, nil] URL given by option `transfer` that receives the transfer spec, see `Agent::Base.transfer_spec_url`
            # @raise [Cli::BadArgument] If, at level `medium` or `high`, the agent URL is not in the configuration and the transfer spec has secrets that the client does not give
            def check_agent_url(transfer_spec, user_transfer_spec, agent_url:)
              return if security.level.eql?(:low) || agent_url.nil? || security.configured?(agent_url)
              secrets = secrets_of_server(transfer_spec, user_transfer_spec, SECRET_PATHS)
              return if secrets.empty?
              raise Cli::BadArgument, "option transfer: url: the secrets of the transfer (#{secrets.join(', ')}) cannot be sent to an agent that is not in the configuration " \
                "at security level #{security.level}: use an agent of the configuration (preset), or give the secrets in option ts (#{security.where_to_set})"
            end

            # Last check, before the transfer is started: a secret of the configuration, in any parameter that goes to the remote host,
            # is sent only to a host of the configuration, also through a proxy. The agent checks what it receives itself.
            # @param transfer_spec    [Hash]        Final transfer spec
            # @param application_host [String, nil] `remote_host` given by the application, if the application is not chosen by the client
            # @raise [Cli::BadArgument] See `Cli::Security#check_egress`
            def check_egress(transfer_spec, application_host:)
              sent = transfer_spec.except(*AGENT_PARAMETERS, *PROXIES)
              addresses(transfer_spec).each do |name, address|
                case name
                when *REMOTE_HOSTS then security.check_egress(host: address, ts: sent) unless address.eql?(application_host)
                when *PROXIES then security.check_egress(url: address, ts: sent.merge(transfer_spec.slice(name)))
                else Aspera.error_unexpected_value(name)
                end
              end
            end

            private

            # @param transfer_spec [Hash] Transfer spec
            # @return [Array<Array(String, String)>] Name of the parameter, and address of a server that receives the transfer: remote host, proxies
            def addresses(transfer_spec)
              transfer_spec.slice(*REMOTE_HOSTS, *PROXIES).compact.flat_map do |name, value|
                # The keys of `fasp_proxy` are not declared: any of its values can be the address
                texts = value.is_a?(Hash) ? value.except(*PROXY_CREDENTIALS).values.compact.grep_v(Numeric).map(&:to_s) : Array(value)
                texts.map { |text| [name, text] }
              end
            end

            # @return [Cli::Security] Security level, and values of the configuration
            def security = Cli::Security.instance

            # Secrets of a transfer spec that are not the ones of the client: from the transfer spec of the command (not replaced by option `ts`),
            # or read from the configuration (see `Security#add_configured`).
            # @param transfer_spec      [Hash] Final transfer spec, option `ts` merged
            # @param user_transfer_spec [Hash] Option `ts`
            # @param paths              [Array<Array<String>>] Paths of the secrets to look for, e.g. `SECRET_PATHS`
            # @return [Array<String>] Names of the secrets found, e.g. `token`, `http_fallback_proxy.password`
            def secrets_of_server(transfer_spec, user_transfer_spec, paths)
              paths.select do |path|
                next false if value_at(transfer_spec, path).nil?
                given = value_at(user_transfer_spec, path)
                given.nil? || security.configured?(given)
              end.map { |path| path.join('.') }
            end

            # @param hash [Hash] Transfer spec
            # @param path [Array<String>] Keys of nested `Hash`
            # @return [Object, nil] Value at path, `nil` if absent, or if an intermediate value is not a `Hash`
            def value_at(hash, path)
              path.reduce(hash) { |value, key| value.is_a?(Hash) ? value[key] : nil }
            end
          end
        end
      end
    end
  end
end
