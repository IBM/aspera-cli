# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../mime'
require_relative '../../rest'
require_relative '../../rest/poll_reader'
require_relative '../../transfer/error'
require_relative 'api'

module Aspera
  module Plugins
    module Faspex5
      # Packages of Faspex 5: creation, transfer specs, transfer by the server, status, lists.
      # Used by the commands of `ascli`, and by programs that use the library without the CLI:
      # values in, values out, no option, no display. A transfer spec is returned: the caller executes the transfer.
      # The keys of `Hash` given and returned are those of the API of Faspex, as `String`.
      class Packages
        # What can be expected of a package: end of the upload, package available to its recipients, downloaded by anyone, or by each recipient
        EVENTS = %i[uploaded completed downloaded downloaded_by_all].freeze
        # Fields of a package with a list of recipients
        RECIPIENT_LISTS = %w[recipients private_recipients notified_on_upload notified_on_download notified_on_receipt].freeze
        # Fields that identify a contact given as text. The name first: it identifies the recipient, several users may have the same email.
        CONTACT_FIELDS = %w[name email].freeze
        # Value of `box` for the packages of all users (administrator)
        ALL_BOXES = 'ALL'
        # Time during which the upload of a package may be in error, in seconds: longer than the usual retry of a transfer by a server
        MAX_UPLOAD_ERROR_SEC = 180
        # Time between two readings of the status by `wait`, in seconds
        WAIT_INTERVAL_SEC = 1.0
        private_constant :CONTACT_FIELDS, :WAIT_INTERVAL_SEC

        # Situation of a package for an event, read once (see Packages#status)
        class Status
          # `waiting`: not yet.
          # `reached`: the event happened.
          # `in_error`: a transfer session failed, and Faspex does not say whether the server tries again: a failure only if it lasts (`MAX_UPLOAD_ERROR_SEC`).
          # `failed`: the event will not happen.
          STATES = %i[waiting reached in_error failed].freeze

          # @return [Symbol] One of `STATES`
          attr_reader :state
          # @return [Hash] Answer of the API: package, or details of its upload for event `uploaded`
          attr_reader :data
          # @return [String, nil] Status given by Faspex that is an error (`in_error`, `failed`)
          attr_reader :error

          # @param state [Symbol]      One of `STATES`
          # @param data  [Hash]        Answer of the API
          # @param error [String, nil] Status that is an error
          def initialize(state, data, error: nil)
            Aspera.assert_values(state, STATES) { 'state of package' }
            @state = state
            @data = data
            @error = error
          end

          STATES.each { |state| define_method(:"#{state}?") { @state.eql?(state) } }

          # @return [Boolean] `true` if a transfer session failed: the server may try again
          def upload_error? = Api::TRANSIENT_UPLOAD_ERRORS.include?(@data['upload_status'])
        end

        # @return [Api] Faspex 5 API
        attr_reader :api

        # @param api [Api] Faspex 5 API
        def initialize(api)
          @api = api
        end

        # Create a package, without its files
        # @param parameters [Hash{String => Object}] Fields of the package, not modified. In a list of recipients, a `String` is the exact name or email
        #   of a contact, without regard to case, looked up in the contacts of all types, or only those of `recipient_types` (`String` or `Array`, not sent to the API).
        #   With a public link to a recipient, `recipients` is optional.
        # @return [Hash{String => Object}] Package, with its `id`
        def create(parameters)
          @api.create('packages', package_with_recipients(parameters))
        end

        # @param id    [String]        Package identifier
        # @param paths [Array<Object>] Files to send: paths, or `Hash` with `source` and `destination`
        # @return [Hash{String => Object}] Transfer spec to send the files of the package
        def upload_spec(id, paths)
          generic_spec(@api.create("packages/#{id}/transfer_spec/upload", {paths: paths}, query: {transfer_type: Api::TRANSFER_CONNECT}))
        end

        # @param id         [String]             Package identifier
        # @param paths      [Array<Hash>, nil]   Files to receive (`path`), `nil`: all
        # @param type       [Symbol]             `:received` or `:sent` package
        # @param group_name [String, nil]        Name of a shared inbox or workgroup, see Api#recipient_query
        # @return [Hash{String => Object}] Transfer spec to receive the files of the package
        def download_spec(id, paths: nil, type: :received, group_name: nil)
          generic_spec(
            @api.call(
              operation:    'POST',
              subpath:      "packages/#{id}/transfer_spec/download",
              query:        {type: type, transfer_type: Api::TRANSFER_CONNECT}.merge(@api.recipient_query(id, group_name: group_name)),
              content_type: Mime::JSON,
              body:         paths.nil? ? {} : {'paths' => paths},
              headers:      {'Accept' => Mime::JSON}
            )
          )
        end

        # Create a package with files of a shared folder, sent by the server: its end is given by `status` or `wait` with event `uploaded`.
        # Everything is checked before the package is created.
        # @param parameters       [Hash{String => Object}] See `create`
        # @param shared_folder_id [String]        Identifier of the shared folder
        # @param paths            [Array<String>] Files in the shared folder
        # @param passphrase       [String, nil]   Password of the encryption at rest: mandatory if `ear_enabled` is `true` in the package
        # @yieldparam package [Hash{String => Object}] Package created, before its transfer is requested: it exists also if this request fails
        # @return [Hash{String => Object}] First status of the transfer, with the `id` of the package
        # @raise [ParameterError] Encryption requested without password, or refused with a password
        def send_from_shared_folder(parameters, shared_folder_id:, paths:, passphrase: nil)
          parameters = {'ear_enabled' => true}.merge(parameters) if passphrase
          # Faspex accepts both cases: the files would be stored in clear, also in a package declared as encrypted
          Aspera.assert(parameters['ear_enabled'].eql?(true) == !passphrase.nil?, type: ParameterError) do
            if passphrase then 'ear_enabled must be true when a content protection password is given'
            else 'encryption at rest of files of a shared folder requires transfer spec parameter content_protection_password'
            end
          end
          package = create(parameters)
          yield package if block_given?
          request = {shared_folder_id: shared_folder_id, paths: paths}
          request[:content_protection_passphrase] = passphrase if passphrase
          @api.create("packages/#{package['id']}/remote_transfer", request).merge('id' => package['id'])
        end

        # Faspex accepts files of a shared folder that do not exist: the package is then `completed`, without them.
        # To be used before `send_from_shared_folder`, with one request per path.
        # @param shared_folder [Hash]          Shared folder, as in the list `shared_folders` of the API
        # @param paths         [Array<String>] Paths in the shared folder
        # @return [Array<String>] Those that do not exist; a path that the user may not browse is not one of them
        def missing_files(shared_folder, paths)
          paths.select do |path|
            @api.create("nodes/#{shared_folder['node_id']}/shared_folders/#{shared_folder['id']}/browse", {path: path})
            false
          rescue Rest::CallError => e
            # The error is that of the node of the folder: Faspex gives it with HTTP code 200
            case e.error_code.to_s
            when '404' then true
            when '403' then false
            else e.response&.code.to_s.eql?('403') ? false : raise
            end
          end
        end

        # Read once the situation of a package for an event, e.g. for a program that has its own scheduler
        # @param id              [String]        Package identifier
        # @param event           [Symbol]        One of `EVENTS`
        # @param upload_statuses [Array<String>] Event `uploaded`: values of `upload_status` that are expected
        # @return [Status]
        # @raise [Rest::CallError, StandardError] The status cannot be read
        def status(id, event = :completed, upload_statuses: %w[completed])
          Aspera.assert_values(event, EVENTS, type: ParameterError) { 'event' }
          if event.eql?(:uploaded)
            data = @api.read("packages/#{id}/upload_details").merge('id' => id)
            reached = upload_statuses.include?(data['upload_status'])
            failures = Api::UPLOAD_TERMINATED
          else
            data = @api.read("packages/#{id}")
            reached = package_reached?(data, event)
            failures = Api::PACKAGE_FAILED
          end
          return Status.new(:reached, data) if reached
          # `status` hides some ends of the upload, e.g. `paused` for `stopped`
          error = data.values_at('status', 'upload_status').find { |value| failures.include?(value) }
          return Status.new(:waiting, data) if error.nil?
          Status.new(Api::TRANSIENT_UPLOAD_ERRORS.include?(data['upload_status']) ? :in_error : :failed, data, error: error)
        end

        # Read the status of a package until an event happens. A short interruption of the server does not stop the wait.
        # @param id              [String]        See `status`
        # @param event           [Symbol]        See `status`
        # @param upload_statuses [Array<String>] See `status`
        # @param started         [Boolean]       `true`: the package is known to the server (see `Rest::PollReader`)
        # @yieldparam status [Status] Each status read, e.g. to show the progress
        # @return [Status] Last status, `reached`
        # @raise [Transfer::Error] The event will not happen
        def wait(id, event = :completed, upload_statuses: %w[completed], started: false)
          reader = Rest::PollReader.new("package #{id}", started: started, max_refused_sec: 0)
          error_since = nil
          loop do
            current = reader.read { status(id, event, upload_statuses: upload_statuses) }
            unless current.nil?
              yield current if block_given?
              return current if current.reached?
              now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
              error_since = current.upload_error? ? error_since || now : nil
              lasts = current.in_error? && now - error_since >= MAX_UPLOAD_ERROR_SEC
              raise Aspera::Transfer::Error, "Package #{id}: #{current.error}" if current.failed? || lasts
            end
            sleep(WAIT_INTERVAL_SEC)
          end
        end

        # @param box        [String]         One of `Api::API_LIST_MAILBOX_TYPES`, `ALL_BOXES`, or name of a shared inbox or workgroup
        # @param group_type [String, Symbol] Type of the group that `box` names: `shared_inboxes` or `workgroups`
        # @param query      [Hash]           Query of the API; not sent: `max` and `pmax`, see `Rest::List`
        # @return [Array(Array<Hash>, Integer)] Packages, and total number given by the server
        def list(box: 'inbox_all', group_type: :shared_inboxes, query: {})
          entity =
            case box
            when ALL_BOXES then 'packages'
            when *Api::API_LIST_MAILBOX_TYPES then "#{box}/packages"
            else "#{group_type}/#{@api.lookup_entity_by_field(entity: group_type, value: box)['id']}/packages"
            end
          @api.list_entities_limit_offset_total_count(entity: entity, query: query)
        end

        # @param ids [Array<String>] Package identifiers
        # @return [nil]
        def delete(ids)
          # API returns 204, empty on success
          @api.call(
            operation:    'DELETE',
            subpath:      'packages',
            content_type: Mime::JSON,
            body:         {ids: ids},
            headers:      {'Accept' => Mime::JSON}
          )
          nil
        end

        private

        # A transfer spec for Connect is requested, for any agent
        # @return [Hash] Transfer spec without the field that only Connect uses
        def generic_spec(transfer_spec) = transfer_spec.except('authentication')

        # @return [Boolean] `true` if the event happened
        def package_reached?(package, event)
          case event
          when :completed         then package['status'].eql?('completed')
          when :downloaded        then @api.package_downloaded?(package)
          when :downloaded_by_all then @api.package_downloaded?(package, by_all: true)
          else Aspera.error_unexpected_value(event) { 'event' }
          end
        end

        # @param parameters [Hash] See `create`
        # @return [Hash] Copy of parameters, with the recipients as expected by the API
        def package_with_recipients(parameters)
          package = parameters.except('recipient_types')
          link = @api.pub_link_context
          package['recipients'] = [{name: link['name'], recipient_type: link['recipient_type']}] if link&.key?('recipient_type') && !package.key?('recipients')
          types = Array(parameters['recipient_types'] || Api::RECIPIENT_TYPES)
          Aspera.assert_array_all(types, String, type: ParameterError) { 'recipient_types' }
          RECIPIENT_LISTS.each do |list|
            next unless package.key?(list)
            Aspera.assert_type(package[list], Array, type: ParameterError) { list }
            package[list] = package[list].map { |recipient| recipient.is_a?(String) ? contact(recipient, types) : recipient }
          end
          package
        end

        # @param name  [String]        Name or email of a contact, exact, without regard to case
        # @param types [Array<String>] Types of contacts
        # @return [Hash] Recipient, as expected by the API
        def contact(name, types)
          found = @api.lookup_with_q('contacts', value: name, field: CONTACT_FIELDS, query: Rest.php_style({context: 'packages', type: types}))
          {name: found['name'], recipient_type: found['type']}
        end
      end
    end
  end
end
