# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../rest'
require_relative '../../rest/aspera_errors'
require_relative '../../oauth/client/base'
require_relative '../../oauth/client/jwt'
require_relative '../../oauth/client/web'
require_relative '../../rest/list'
require_relative '../../hash_ext'
require 'digest'
using Aspera::HashExt

module Aspera
  module Plugins
    module Faspex5
      # OAuth for Faspex public link
      class FaspexPubLink < OAuth::Base
        class << self
          attr_accessor :additional_info
        end
        # @param context        [String] The `context` query parameter in public link
        # @param redirect_uri   [String] URI of web UI login
        # @param path_authorize [String] Path to provide passcode
        # @param base_params    [Hash] Parameters for base class
        def initialize(
          context:,
          redirect_uri:,
          path_authorize: 'authorize_public_link',
          **base_params
        )
          # a unique identifier could also be the passcode inside
          super(**base_params, cache_ids: [Digest::SHA256.hexdigest(context)[0..23]])
          @context = context
          @redirect_uri = redirect_uri
          @path_authorize = path_authorize
        end

        def create_token
          # Exchange context (passcode) for code
          http = api.call(
            operation: 'GET',
            subpath:   @path_authorize,
            query: {
              response_type: :code,
              state:         @context,
              client_id:     params[:client_id],
              redirect_uri:  @redirect_uri
            },
            exception: false,
            ret:       :resp
          )
          # code / state located in redirected URL query
          info = Rest.query_to_h(URI.parse(http['Location']).query)
          # The code is a credential: hidden wherever it appears, also in this dump
          Secret::Hider.instance.add_secret_values(info['code'])
          Log.dump(:info, info)
          raise AuthenticationError, info['action_message'] if info['action_message']
          Aspera.assert(info['code'], 'Missing code in answer')
          # Exchange code for token
          create_token_base(
            grant_type:   'authorization_code',
            code:         info['code'],
            redirect_uri: @redirect_uri
          )
        end
      end
      OAuth::Factory.instance.register_token_creator(FaspexPubLink)
      # Aspera Faspex 5 API Client
      class Api < Rest::Client
        include Rest::List
        include Rest::List::LimitOffset

        # endpoint for authentication API
        PATH_AUTH = 'auth'
        PATH_API_V5 = 'api/v5'
        PATH_HEALTH = 'configuration/ping'
        RECIPIENT_TYPES = %w[user workgroup external_user distribution_list shared_inbox].freeze
        # Types of recipients that are a group of users
        GROUP_RECIPIENT_TYPES = %w[workgroup shared_inbox].freeze
        # Values of `upload_status` after which the upload of a package does not change, `error`: see `TRANSIENT_UPLOAD_ERRORS`
        UPLOAD_TERMINATED = %w[completed failed error stopped timed_out validation_failed validation_timed_out partially_completed].freeze
        # Values of `status` (upload, then processing by the server) or `upload_status` after which a package will not be available
        PACKAGE_FAILED = (%w[deleted file_processing_failed file_processing_timed_out incorrect_transfer_spec] + UPLOAD_TERMINATED - %w[completed]).freeze
        # Values of `upload_status` when a transfer session failed: Faspex gives the same value whether the server tries again or not
        TRANSIENT_UPLOAD_ERRORS = %w[error will_retry].freeze
        # list of supported mailbox types (to list packages)
        SENT_MAILBOX_TYPES = %w[outbox outbox_history].freeze
        API_LIST_MAILBOX_TYPES = (%w[inbox inbox_history inbox_all inbox_all_history pending pending_history all] + SENT_MAILBOX_TYPES).freeze
        # PACKAGE_SEND_FROM_REMOTE_SOURCE = 'remote_source'
        # Faspex API v5: get transfer spec for connect
        TRANSFER_CONNECT = 'connect'
        ADMIN_RESOURCES = %i[
          accounts
          distribution_lists
          contacts
          jobs
          workgroups
          shared_inboxes
          nodes
          oauth_clients
          registrations
          saml_configs
          metadata_profiles
          email_notifications
          events_purge_policies
          alternate_addresses
          webhooks
          file_processing
        ].freeze
        # states for jobs not in final state
        JOB_RUNNING = %w[queued working].freeze
        PATH_STANDARD_ROOT = '/aspera/faspex'
        PATH_API_DETECT = "#{PATH_API_V5}/#{PATH_HEALTH}".freeze
        HEADER_X_NEXT_ITER_TOKEN = 'X-Aspera-Next-Iteration-Token'
        HEADER_FASPEX_VERSION = 'X-IBM-Aspera'
        EMAIL_NOTIF_LIST = %w[
          welcome_email
          forgot_password
          package_received
          package_received_cc
          package_sent_cc
          package_downloaded
          package_downloaded_cc
          workgroup_package
          upload_result
          upload_result_cc
          relay_started_cc
          relay_finished_cc
          relay_error_cc
          shared_inbox_invitation
          shared_inbox_submit
          personal_invitation
          personal_submit
          account_approved
          account_denied
          package_file_processing_failed_sender
          package_file_processing_failed_recipient
          relay_failed_admin
          relay_failed
          admin_sync_failed
          sync_failed
          account_exist
          mfa_code
        ].freeze
        class << self
          # @return [Boolean] true if the URL is a public link
          def public_link?(url)
            url.include?('?context=')
          end

          # Depending on box, the package files are either: `received` or `sent`
          # @return [:sent, :received] the type of mailbox
          def box_type(box)
            SENT_MAILBOX_TYPES.include?(box) || box == 'ALL' ? :sent : :received
          end
        end
        # @return [Hash, nil] public link context decoded from URL (keys: resource, type, id, passcode, package_id, email), or nil if not a public link
        attr_reader :pub_link_context

        # @param url            [String] Faspex URL, can be a public link
        # @param auth           [Symbol] Authentication method: :boot (token in header), :web (open browser), :jwt (client_id + private key), :public_link (context in URL)
        # @param root           [String] Root path for API
        # @param password       [String, nil] For :boot auth, the token copied directly from browser in developer mode
        # @param client_id      [String, nil] For :web and :jwt auth, the client_id of web UI application
        # @param client_secret  [String, nil] For :web auth, the client_secret of the API client, required if it has HTTP basic auth enabled (not needed for :jwt)
        # @param redirect_uri   [String, nil] For :web auth, the redirect_uri of web UI application (must be the same as in application configuration)
        # @param username       [String, nil] For :jwt auth, the username of the user to impersonate
        # @param private_key    [String, nil] For :jwt auth, the private key to sign JWT token
        # @param passphrase     [String, nil] For :jwt auth, the passphrase of the private key
        def initialize(
          url:,
          auth:,
          root: PATH_API_V5,
          password: nil,
          client_id: nil,
          client_secret: nil,
          redirect_uri: nil,
          username: nil,
          private_key: nil,
          passphrase: nil,
          session: nil
        )
          auth = :public_link if self.class.public_link?(url)
          # Created here for the server of `url`: a public link may redirect to another one
          session = Rest::SessionSettings.create(session, url: url)
          # @type [Hash, nil]
          @pub_link_context = nil
          super(session: session, **
            case auth
            when :public_link
              # The passcode in the context of the link is a secret, and so is the context (base64 JSON), which reveals it once decoded:
              # declared before any log (URL, `state` of the authorization), as in the URL and decoded
              Secret::Hider.instance.add_secrets_in(url)
              # Get URL of final redirect of provided public link
              final_url = Rest::Client.new(base_url: url, redirect_max: 3, session: session).call(operation: 'GET', ret: :resp).uri.to_s
              # Its context, if the link redirects to another one
              Secret::Hider.instance.add_secrets_in(final_url)
              Log.dump(:final_url, final_url, level: :trace1)
              # Get context from query
              encoded_context = Rest.query_to_h(URI.parse(final_url).query)['context']
              Aspera.assert(!encoded_context.nil?, type: ParameterError) { 'Bad faspex5 public link, missing context in query' }
              # public link information (contains passcode and allowed usage)
              @pub_link_context = JSON.parse(Base64.decode64(encoded_context))
              Log.dump(:pub_link_context, @pub_link_context, level: :trace1)
              # Get the base url, i.e. .../aspera/faspex
              base_url = final_url.gsub(%r{/public/.*}, '').gsub(/\?.*/, '')
              # Get web UI client_id and redirect_uri
              # TODO: change this for something more reliable
              config = JSON.parse(Rest::Client.new(base_url: "#{base_url}/config.js", redirect_max: 3, session: session).call(operation: 'GET').sub(/^[^=]+=/, '').gsub(/([a-z_]+):/, '"\1":').delete("\n ").tr("'", '"')).symbolize_keys
              Log.dump(:config_js, config)
              {
                base_url: "#{base_url}/#{root}",
                auth:     {
                  type:         :oauth2,
                  base_url:     "#{base_url}/#{PATH_AUTH}",
                  grant_method: :faspex_pub_link,
                  context:      encoded_context,
                  params:       {
                    client_id: config[:client_id]
                  },
                  redirect_uri: config[:redirect_uri]
                }
              }
            # old: headers:  {'Passcode' => @pub_link_context['passcode']}
            when :boot
              Aspera.assert(password, 'Missing password', type: ParameterError)
              # the password here is the token copied directly from browser in developer mode
              {
                base_url: "#{url}/#{root}",
                headers:  {'Authorization' => password}
              }
            when :web
              Aspera.assert(client_id, 'Missing client_id', type: ParameterError)
              Aspera.assert(redirect_uri, 'Missing redirect_uri', type: ParameterError)
              # opens a browser and ask user to auth using web
              {
                base_url: "#{url}/#{root}",
                auth:     {
                  type:         :oauth2,
                  base_url:     "#{url}/#{PATH_AUTH}",
                  grant_method: :web,
                  # Faspex 5.0.16+ checks the code verifier, earlier versions ignore it
                  pkce:         true,
                  params:       {
                    client_id:     client_id,
                    # required when the API client has HTTP basic auth enabled, else ignored by Faspex
                    client_secret: client_secret
                  }.compact,
                  redirect_uri: redirect_uri
                }
              }
            when :jwt
              Aspera.assert(client_id, 'Missing client_id', type: ParameterError)
              Aspera.assert(private_key, 'Missing private_key', type: ParameterError)
              {
                base_url: "#{url}/#{root}",
                auth:     {
                  type:            :oauth2,
                  base_url:        "#{url}/#{PATH_AUTH}",
                  grant_method:    :jwt,
                  params:          {
                    client_id: client_id
                  },
                  payload:         {
                    iss: client_id, # issuer
                    aud: client_id, # audience (this field is not clear...)
                    sub: "user:#{username}" # subject is a user
                  },
                  private_key_obj: OpenSSL::PKey::RSA.new(private_key, passphrase),
                  headers:         {typ: 'JWT'}
                }
              }
            else Aspera.error_unexpected_value(auth, type: ParameterError) { 'auth' }
            end
          )
        end

        # Recipient on behalf of whom a received package is read: the server refuses (403) another user, unless the current user is admin.
        # In this order: the group given by `group_name`, the current user, a group of the current user, else the first recipient (admin).
        # @param package_id [String]      Package identifier
        # @param group_name [String, nil] Name of a shared inbox or workgroup preferred by the user
        # @return [Hash{String => String}] Query parameter: `recipient_user_id` or `recipient_workgroup_id`, empty if not needed (public link)
        def recipient_query(package_id, group_name: nil)
          # With a public link, the recipient context is already encoded in the auth token: no extra query params needed
          return {} if @pub_link_context
          recipients = package_recipients(read("packages/#{package_id}"))
          recipient = recipients.length > 1 ? own_recipient(recipients, group_name) : recipients.first
          return {} if recipient.nil?
          {(group_recipient?(recipient) ? 'recipient_workgroup_id' : 'recipient_user_id') => recipient['id']}
        end

        # @param package [Hash]    Package, as given by the API
        # @param by_all  [Boolean] `false`: by anyone, `true`: by each recipient, and for a group, by at least one of its members
        # @return [Boolean] `true` if all the files of the package were downloaded
        def package_downloaded?(package, by_all: false)
          users = Array(package['downloaders']).map { |user| user['id'] }
          return false if users.empty?
          return true unless by_all
          package_recipients(package).all? do |recipient|
            group_recipient?(recipient) ? group_user_ids(recipient).intersect?(users) : users.include?(recipient['id'])
          end
        end

        private

        # @return [Array<Hash>] Recipients of the package, also the private ones (given only if visible to the current user)
        def package_recipients(package)
          %w[recipients private_recipients].flat_map { |key| Array(package[key]) }
        end

        def group_recipient?(recipient) = GROUP_RECIPIENT_TYPES.include?(recipient['recipient_type'])

        # Path of the resource of a group
        def group_entity(recipient) = recipient['recipient_type'].eql?('workgroup') ? 'workgroups' : 'shared_inboxes'

        # @return [Hash] One of the recipients, see `recipient_query`
        def own_recipient(recipients, group_name)
          groups, users = recipients.partition { |recipient| group_recipient?(recipient) }
          by_name = groups.find { |group| group['name'].eql?(group_name) } unless group_name.nil?
          return by_name if by_name
          user_id = read('account')['id']
          users.find { |user| user['id'].eql?(user_id) } ||
            groups.find { |group| own_group_ids(group_entity(group)).include?(group['id']) } ||
            recipients.first
        end

        # @param entity [String] `workgroups` or `shared_inboxes`
        # @return [Array<String>] Identifiers of the groups of the current user
        def own_group_ids(entity)
          (@own_group_ids ||= {})[entity] ||= list_entities_limit_offset_total_count(entity: entity).first.map { |group| group['id'] }
        end

        # @return [Array<String>] Identifiers of the users who are members of a group
        def group_user_ids(recipient)
          (@group_user_ids ||= {})[recipient['id']] ||=
            list_entities_limit_offset_total_count(entity: "#{group_entity(recipient)}/#{recipient['id']}/members").first.map { |member| member['user_id'] }
        end
      end
    end
  end
end
