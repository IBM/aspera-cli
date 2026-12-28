# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../cli/plugins/basic_auth'
require_relative 'generator'
require_relative 'utils'
require_relative 'file_types'
require_relative 'vector_converter'
require_relative '../../transfer/spec'
require_relative '../../schema/registry'
require_relative '../../persistency_action_once'
require_relative '../../temp_file_manager'
require_relative '../node/api'
require_relative '../node/commands/api_settings'
require_relative '../../hash_ext'
require_relative '../../timer_limiter'
require_relative '../../id_generator'
require_relative '../../uri_reader'
require_relative '../../log'
require_relative '../../assert'
require_relative '../../cli/security'
require_relative '../../environment'
require_relative '../../rainbow'
require_relative '../xfer/transfer_agent'
require 'securerandom'
using Rainbow
using Aspera::HashExt

module Aspera
  module Plugins
    module Preview
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::BasicAuth
        describe_option :url, 'URL of the Node API of the server, e.g. https://localhost:9092'
        describe_option :username, 'Node API user, or access key identifier, that reads the files and writes the previews'
        describe_option :password, 'Password of the Node API user, or secret of the access key'

        # Reserved transfer tag used to identify preview-generation transfers.
        PREV_GEN_TAG = 'preview_generator'
        # Node API suffix for the per-file preview folder.
        PREVIEW_FOLDER_SUFFIX = '.asp-preview'
        # Default basename for generated preview files.
        PREVIEW_BASENAME = 'preview'
        # Prefix for the temporary working directory created under the system temp folder.
        TMP_DIR_PREFIX = 'prev_tmp'
        # Default preview root folder name, aligned with `aspera.conf`.
        DEFAULT_PREVIEWS_FOLDER = 'previews'
        # Marker file recording which access key owns a cached preview area.
        AK_MARKER_FILE = '.aspera_access_key'
        LOG_LIMITER_SEC = 30.0
        REMOTE_ACCESS = 'aspera:'
        # Schema of the parameters of command `server`
        SERVER_OPTIONS = 'preview_server'
        # Schema of option `skip`
        SKIP_OPTIONS = 'preview_skip'
        private_constant :PREV_GEN_TAG,
          :PREVIEW_FOLDER_SUFFIX,
          :PREVIEW_BASENAME,
          :TMP_DIR_PREFIX,
          :DEFAULT_PREVIEWS_FOLDER,
          :AK_MARKER_FILE,
          :LOG_LIMITER_SEC,
          :REMOTE_ACCESS,
          :SERVER_OPTIONS,
          :SKIP_OPTIONS

        # DSL option declarations
        option :skip,               schema: SKIP_OPTIONS
        # Deprecated options: read when the key of option `skip` is not set, see `skip_value`
        option :skip_format,        description: 'Skip this preview format',                                                                                                      allowed: Generator::PREVIEW_FORMATS,
          deprecation: {last: '4.30.0', message: 'use --skip.formats'}
        # TODO: use the same option as in `node` plugin
        option :folder_reset_cache, description: 'Force detection of generated preview by refresh cache',                                                                         allowed: %i[no header read], default: :no
        option :skip_types,         description: 'Skip generation for those types of files',                                                                                      allowed: Cli::Option::Type::SYMBOL_ARRAY + FileTypes::CONVERSION_TYPES,
          deprecation: {last: '4.30.0', message: 'use --skip.types'}
        option :previews_folder,    description: 'Preview folder in storage root',                                                                                                default: DEFAULT_PREVIEWS_FOLDER
        option :skip_folders,       description: 'List of folder to skip',                                                                                                        allowed: Cli::Option::Type::STRING_ARRAY,
          deprecation: {last: '4.30.0', message: 'use --skip.folders'}
        option :base,               description: 'Basename of output for for test'
        option :filter,             description: 'File name filter: String (glob), Regexp, or Proc', allowed: [String, Regexp, Proc, NilClass]
        option :detect_mime,        description: 'Detect Mime type by analyzing file', allowed: Cli::Option::Type::BOOLEAN, default: false
        option :overwrite,          description: 'When to overwrite result file', allowed: %i[always never mtime], default: :mtime
        option :root_url,           description: "How to read and write files on storage (#{REMOTE_ACCESS}, or #{UriReader.file_url('<folder>')})", default: REMOTE_ACCESS
        # Generator options, defined in schema: values set in @gen_options
        Schema::Registry.instance.reader(Generator::OPTIONS_SCHEMA).current['properties'].each do |name, property|
          key = name.to_sym
          # Semantics of JSON Schema (`\A`, `\z`): a Ruby `^`/`$` matches at any line, a line break would pass the pattern
          pattern = (require 'json_schemer'; Regexp.new(JSONSchemer::EcmaRegexp.ruby_equivalent(property['pattern']))) if property.key?('pattern') # rubocop:disable Style/Semicolon
          option(
            key,
            description: property['description'].lines.first.strip.delete_suffix('.'),
            allowed:     property.key?('enum') ? property['enum'].map(&:to_sym) : {'integer' => Cli::Option::Type::INTEGER, 'number' => Cli::Option::Type::FLOAT, 'boolean' => Cli::Option::Type::BOOLEAN}[property['type']],
            default:     property['default'],
            # `Hash` value: validated with schema
            schema:      ("#{Generator::OPTIONS_SCHEMA}:properties.#{name}" if property['type'].eql?('object')),
            # e.g. options given to `ffmpeg` as they are
            security:    property['x-security']&.to_sym,
            on_set:      ->(value) do
              # A string inserted in an argument of a tool (e.g. `ffmpeg` filter): only the characters of the schema
              Aspera.assert(value.nil? || pattern.nil? || pattern.match?(value.to_s), type: Cli::BadArgument) do
                "#{name}: invalid value: #{value} (pattern: #{property['pattern']})"
              end
              @gen_options[key] = value
            end
          )
        end

        def initialize(**_)
          # Generator options, see `schemas/options.yaml`
          # Created before `super`, which declares options: values are set through `on_set`.
          @gen_options = Generator::Options.new
          super
          # Used to rate-limit periodic progress logging and checkpoint persistence.
          @periodic = TimerLimiter.new(LOG_LIMITER_SEC)
          # Optional callback used to filter entries before generation.
          @filter_block = nil
          @access_remote = true
          # Values set through `on_set` callbacks are used below
          options.parse_options!
          @option_skip_types = skip_value('types', :skip_types).map(&:to_sym)
          @option_previews_folder = options.get_option(:previews_folder)
          @option_folder_reset_cache = options.get_option(:folder_reset_cache)
          # Modified during scan
          @option_skip_folders = skip_value('folders', :skip_folders).dup
          @option_overwrite = options.get_option(:overwrite)
          # Tell which tool we will use for office docs
          Utils.office_tool = @gen_options.office_conversion
          Node::Api.api_options[:cache] = !@option_folder_reset_cache.eql?(:header)
          # Start from the full supported format list, then remove any skipped format.
          @preview_formats_to_generate = Generator::PREVIEW_FORMATS.dup
          skip_value('formats', :skip_format).each { |format| @preview_formats_to_generate.delete(format.to_sym) }
          # Created by `tools_cleanup`, only for commands that use it
          @tmp_folder = File.join(TempFileManager.instance.global_temp, "#{TMP_DIR_PREFIX}.#{SecureRandom.uuid}")
          # What was done, for the result of the command, see `finished`
          @counts = {generated: 0, error_images: 0, failed: 0}
        end

        # Value of a key of option `skip`, else of the deprecated option that it replaces.
        # @param key        [String] Key of option `skip`: `folders`, `formats` or `types`
        # @param deprecated [Symbol] Deprecated option
        # @return [Array] List of values, empty if not set
        def skip_value(key, deprecated)
          value = options.get_option(:skip).transform_keys(&:to_s)[key]
          value = options.get_option(deprecated) if value.nil?
          Array(value)
        end

        # Process legacy transfer events and trigger preview generation for completed downloads.
        #
        # @param iteration_persistency [PersistencyActionOnce, nil] stores the last processed event id
        # @return [nil]
        def process_trevents(iteration_persistency)
          events_filter = {
            'access_key' => @access_key_self['id'],
            'type'       => 'download.ended'
          }
          # Resume from the last persisted event id when available.
          events_filter['iteration_token'] = iteration_persistency.data.first unless iteration_persistency.nil?
          begin
            events = @api_node.read('events', events_filter)
          rescue Rest::CallError => e
            if e.message.include?('Invalid iteration_token')
              Log.log.warn { "Retrying without iteration token: #{e}" }
              events_filter.delete('iteration_token')
              retry
            end
            raise e
          end
          return if events.empty?
          events.each do |event|
            if event['data']['direction'].eql?(Aspera::Transfer::Spec::DIRECTION_RECEIVE) &&
                event['data']['status'].eql?('completed') &&
                event['data']['error_code'].eql?(0) &&
                event['data'].dig('tags', Aspera::Transfer::Spec::TAG_RESERVED, PREV_GEN_TAG).nil?
              folder_id = event.dig('data', 'tags', Aspera::Transfer::Spec::TAG_RESERVED, 'node', 'file_id')
              folder_id ||= event.dig('data', 'file_id')
              if !folder_id.nil?
                folder_entry = read_entry(folder_id)
                scan_folder_files(folder_entry) unless folder_entry.nil?
              end
            end
            # Periodically log progress and persist the latest processed event.
            next unless @periodic.trigger? || event.equal?(events.last)
            Log.log.debug { "Processed event #{event['id']}" }
            # Save a checkpoint to avoid replaying the full batch after a failure.
            if !iteration_persistency.nil?
              iteration_persistency.data[0] = event['id'].to_s
              iteration_persistency.save
            end
          end
          nil
        end

        # Process recent Node API file events since the last persisted checkpoint.
        #
        # @param iteration_persistency [PersistencyActionOnce, nil] stores the last processed event id
        # @return [nil]
        def process_events(iteration_persistency)
          # Restrict the event stream to file-related changes for the current access key.
          events_filter = {
            'access_key' => @access_key_self['id'],
            'type'       => 'file.*'
          }
          # Resume from the last persisted event id when available.
          events_filter['iteration_token'] = iteration_persistency.data.first unless iteration_persistency.nil?
          events = @api_node.read('events', events_filter)
          return if events.empty?
          events.each do |event|
            # Ignore non-file events such as folder notifications.
            if !event.dig('data', 'type').eql?('file')
              nil
            elsif Array(event['types']).include?('file.deleted')
              delete_preview(event['data'])
            else
              file_entry = read_entry(event['data']['id'])
              if !file_entry.nil? &&
                  @option_skip_folders.none? { |d| file_entry['path'].start_with?(d) } &&
                  @filter_block.call(file_entry)
                file_entry['parent_file_id'] = event['data']['parent_file_id']
                generate_preview(file_entry)
              end
            end
            # Periodically log progress and persist the latest processed event.
            next unless @periodic.trigger? || event.equal?(events.last)
            Log.log.debug { "Processing event #{event['id']}" }
            # Save a checkpoint to avoid replaying the full batch after a failure.
            if !iteration_persistency.nil?
              iteration_persistency.data[0] = event['id'].to_s
              iteration_persistency.save
            end
          end
          nil
        end

        # Read a file or folder entry of the Node API.
        # Only "not found" is expected (deleted since the event): other errors are raised.
        # @param id [String] file id
        # @return [Hash, nil] entry, or `nil` if it no longer exists
        def read_entry(id)
          @api_node.read("files/#{id}")
        rescue Rest::CallError => e
          raise unless e.response&.code.to_s.eql?('404')
          Log.log.debug { "Entry #{id} not found, skipping: #{e.message}" }
          nil
        end

        # Delete the preview folder of a deleted file, if it exists.
        # Errors are logged: a failure shall not stop the processing of events.
        # @param entry [Hash] file entry of the event, with at least `id`
        # @return [nil]
        def delete_preview(entry)
          folder_name = entry_preview_folder_name(entry)
          if @access_remote
            preview_folder = @api_node.read_folder_content(@previews_folder_entry['id'], {name: folder_name}).find { |item| item['name'].eql?(folder_name) }
            return if preview_folder.nil?
            @api_node.delete("files/#{preview_folder['id']}")
          else
            local_entry_preview_dir = File.join(@local_preview_folder, folder_name)
            return unless File.directory?(local_entry_preview_dir)
            FileUtils.rm_rf(local_entry_preview_dir)
          end
          Log.log.info { "Deleted preview of #{entry['id']}" }
          nil
        rescue StandardError => e
          Log.log.error { "Cannot delete preview of #{entry['id']}: #{e.message}" }
          nil
        end

        # Delete the previews of files that no longer exist, e.g. deleted while no event was processed.
        # The preview of a file not found by the scan (e.g. in a skipped folder) is kept if the file exists.
        # @param found_file_ids [Set<String>] identifiers of the files found by the scan of the storage root
        # @return [nil]
        def delete_orphan_previews(found_file_ids)
          preview_folder_names =
            if @access_remote
              @api_node.read_folder_content(@previews_folder_entry['id']).map { |item| item['name'] }
            else
              Dir.children(@local_preview_folder)
            end
          preview_folder_names.each do |folder_name|
            file_id = folder_name.delete_suffix(PREVIEW_FOLDER_SUFFIX)
            # Not a preview folder (e.g. the access key marker), or preview of a file found
            next if file_id.eql?(folder_name) || file_id.empty? || found_file_ids.include?(file_id)
            next unless read_entry(file_id).nil?
            delete_preview({'id' => file_id})
          rescue StandardError => e
            Log.log.warn { "Cannot check preview #{folder_name}: #{e.message}" }
          end
          nil
        end

        # Transfer a file to or from the configured Node storage using a tagged transfer spec.
        #
        # @param direction [String] transfer direction, typically from [`Aspera::Transfer::Spec`](lib/aspera/transfer/spec.rb)
        # @param folder_id [String] Node API identifier of the reference folder
        # @param source_filename [String] relative source path inside the transfer root
        # @param destination [String, nil] local destination root for receive operations
        # @return [Object] transfer result returned by `Xfer::TransferAgent.result_transfer`
        def do_transfer(direction, folder_id, source_filename, destination = '/')
          Aspera.assert(!(destination.nil? && direction.eql?(Aspera::Transfer::Spec::DIRECTION_RECEIVE)), 'destination must be set for receive direction')
          # Previews are generated from downloaded files, and uploaded
          transfer.assert_no_dry_run
          t_spec = @api_node.transfer_spec_gen4(folder_id, direction, {
            'tags' => {Aspera::Transfer::Spec::TAG_RESERVED => {PREV_GEN_TAG => true}}
          })
          # Force the destination on the transfer agent object.
          # Setting `t_spec['destination_root']` directly would later be overwritten.
          transfer.user_transfer_spec['destination_root'] = destination
          # The original file is converted, and the previews are deleted from the temporary folder, once transferred (e.g. `mcp server`: asynchronous by default)
          Xfer::TransferAgent.result_transfer(transfer.start(t_spec, direction: direction, paths: [{'source' => source_filename}], wait: true))
        end

        # Populate generation metadata for a source file available on the local filesystem.
        #
        # @param gen_infos [Array<Hash>] preview generation descriptors to enrich
        # @param entry [Hash] file entry containing at least the relative path
        # @return [String] local directory where previews for this entry are stored
        def get_infos_local(gen_infos, entry)
          # Ensure it stays within the storage root (prevents path traversal via API response)
          local_original_filepath = File.expand_path(File.join(@local_storage_root, entry['path']))
          Aspera.assert(Environment.inside_folder?(local_original_filepath, @local_storage_root)) { 'Preview entry path traversal attempt detected' }
          original_mtime = File.mtime(local_original_filepath)
          # Output directory for previews generated from the local source file.
          local_entry_preview_dir = File.join(@local_preview_folder, entry_preview_folder_name(entry))
          gen_infos.each do |gen_info|
            gen_info[:src] = local_original_filepath
            gen_info[:dst] = File.join(local_entry_preview_dir, gen_info[:base_dest])
            gen_info[:preview_exist] = File.exist?(gen_info[:dst])
            gen_info[:preview_newer_than_original] = (gen_info[:preview_exist] && (File.mtime(gen_info[:dst]) > original_mtime))
          end
          return local_entry_preview_dir
        end

        # Local path in the temporary folder of the original file of a remote entry.
        # The name comes from the Node API: it must be a plain file name (prevents path traversal).
        #
        # @param entry [Hash] remote file entry returned by Node API
        # @return [String] path of the downloaded original file
        def remote_original_filepath(entry)
          return File.join(@tmp_folder, Environment.plain_filename(entry['name']))
        end

        # Populate generation metadata for a source file stored remotely on Node.
        #
        # @param gen_infos [Array<Hash>] preview generation descriptors to enrich
        # @param entry [Hash] remote file entry returned by Node API
        # @return [String] temporary local directory where previews are generated
        def get_infos_remote(gen_infos, entry)
          # Download the source file into the temporary workspace before generating previews.
          local_original_filepath = remote_original_filepath(entry)
          # require 'date'
          # original_mtime=DateTime.parse(entry['modified_time'])
          # Local directory where previews are generated before being uploaded back.
          local_entry_preview_dir = File.join(@tmp_folder, entry_preview_folder_name(entry))
          file_info = @api_node.read("files/#{entry['id']}", headers: Node::Api.add_cache_control)
          # Check if preview exists either from file_info or by checking preview endpoint
          preview_exist = file_info.key?('preview')
          unless preview_exist
            begin
              @api_node.read("files/#{entry['id']}/preview", headers: {'Accept' => 'image/png'})
              preview_exist = true
            rescue StandardError
              preview_exist = false
            end
          end
          gen_infos.each do |gen_info|
            gen_info[:src] = local_original_filepath
            gen_info[:dst] = File.join(local_entry_preview_dir, gen_info[:base_dest])
            gen_info[:preview_exist] = preview_exist
            gen_info[:preview_newer_than_original] = gen_info[:preview_exist]
          end
          return local_entry_preview_dir
        end

        # Build the preview folder name for a file entry using the Node API convention.
        # The identifier comes from the Node API: it must not designate another folder (prevents path traversal).
        #
        # @param entry [Hash] file entry containing an `id`
        # @return [String] preview folder name for the entry
        def entry_preview_folder_name(entry)
          "#{Environment.plain_filename(entry['id'])}#{PREVIEW_FOLDER_SUFFIX}"
        end

        # Build a preview filename from a basename and target format.
        #
        # @param preview_format [String, Symbol] preview format used as filename extension
        # @param base_name [String, nil] basename to use before the extension
        # @return [String] preview filename
        def preview_filename(preview_format, base_name = nil)
          base_name ||= PREVIEW_BASENAME
          return "#{base_name}.#{preview_format}"
        end

        # Set the generator of a preview, according to the type of the source file.
        # Errors other than a type not supported are raised.
        #
        # @param gen_info [Hash] preview generation descriptor, `:generator` is set
        # @param entry [Hash] file entry to preview
        # @return [Boolean] `false` if the type of the file is not supported, or skipped
        def assign_generator(gen_info, entry)
          gen_info[:generator] = Generator.new(gen_info[:src], gen_info[:dst], @gen_options, @tmp_folder, mime: entry['content_type'])
          !@option_skip_types.include?(gen_info[:generator].conversion_type)
        rescue AssertError => e
          Log.log.debug { "No #{gen_info[:preview_format]} preview: #{e.message}" }
          false
        end

        # Generate all required previews for a single file entry when regeneration is needed.
        #
        # Remote entries must include `parent_file_id`.
        #
        # @param entry [Hash] local or remote file entry to preview
        # @return [nil]
        def generate_preview(entry)
          # prepare generic information
          gen_infos = @preview_formats_to_generate.map do |preview_format|
            {
              preview_format: preview_format,
              base_dest:      preview_filename(preview_format)
            }
          end
          # lets gather some infos on possibly existing previews
          # it depends if files access locally or remotely
          # folder where previews will be generated for this particular entry
          local_entry_preview_dir = @access_remote ? get_infos_remote(gen_infos, entry) : get_infos_local(gen_infos, entry)
          # here we have the status on preview files
          # let's find if they need generation
          gen_infos.select! do |gen_info|
            # if it exists, what about overwrite policy ?
            if gen_info[:preview_exist]
              case @option_overwrite
              when :always
                # continue: generate
              when :never
                # never overwrite
                next false
              when :mtime
                # skip if preview is newer than original
                next false if gen_info[:preview_newer_than_original]
              end
            end
            assign_generator(gen_info, entry)
          end
          return if gen_infos.empty?
          # create folder if needed
          FileUtils.mkdir_p(local_entry_preview_dir)
          if @access_remote
            Aspera.assert(!entry['parent_file_id'].nil?, 'missing parent_file_id in entry')
            #  download original file to temp folder
            do_transfer(Aspera::Transfer::Spec::DIRECTION_RECEIVE, entry['parent_file_id'], entry['name'], @tmp_folder)
            # The type is now known by the content, as for a local file
            gen_infos.select! { |gen_info| assign_generator(gen_info, entry) }
          end
          Log.log.debug { "source: #{entry['id']}: #{entry['path']}" }
          error_images = 0
          gen_infos.each do |gen_info|
            gen_info[:generator].generate
          rescue => e
            Log.log.error { "Ignoring: #{entry['path']}: #{e.class} #{e.message}" }
            Log.log.debug(e.backtrace.join("\n").red)
            # in case of any error, place a standard error image
            FileUtils.cp(gen_info[:generator].error_asset, gen_info[:dst])
            error_images += 1
          end
          if @access_remote
            # upload
            do_transfer(Aspera::Transfer::Spec::DIRECTION_SEND, @previews_folder_entry['id'], local_entry_preview_dir) unless gen_infos.empty?
            # cleanup after upload
            FileUtils.rm_rf(local_entry_preview_dir)
            File.delete(remote_original_filepath(entry))
          end
          @counts[:error_images] += error_images
          @counts[:generated] += gen_infos.length - error_images
          # force read file updated previews
          @api_node.read("files/#{entry['id']}") if @option_folder_reset_cache.eql?(:read)
        rescue StandardError => e
          @counts[:failed] += 1
          Log.log.error { "Ignore: #{entry['path']}: #{e.message}" }
          Log.log.debug(e.backtrace.join("\n").red)
        end

        # Result of a command that generates previews: files that failed have no preview, they do not stop the command (errors are logged)
        # @param command [Symbol] Name of the command
        # @return [Cli::Result::Status] Status, with what was done, if any
        def finished(command)
          labels = {generated: 'previews generated', error_images: 'error images', failed: 'files failed'}
          details = @counts.reject { |_, count| count.zero? }.map { |key, count| "#{labels.fetch(key)}: #{count}" }
          Cli::Result::Status.new("#{command} finished#{" (#{details.join(', ')})" unless details.empty?}")
        end

        # Scan all files in provided folder entry
        # @param top_entry [Hash] the top entry to scan
        # @return [Set<String>] identifiers of the files found, including those skipped by the filter
        def scan_folder_files(top_entry)
          Log.log.debug { "scan: #{top_entry}".green }
          found_file_ids = Set.new
          # don't use recursive call, use list instead
          entries_to_process = [top_entry]
          until entries_to_process.empty?
            entry = entries_to_process.shift
            entry_path_with_slash = entry['path']
            Log.log.debug { "processing entry #{entry_path_with_slash}" } if @periodic.trigger?
            entry_path_with_slash = "#{entry_path_with_slash}/" unless entry_path_with_slash.end_with?('/')
            Log.log.debug { "item:#{entry}" }
            begin
              case entry['type']
              when 'file'
                found_file_ids.add(entry['id'].to_s)
                if @filter_block.call(entry)
                  generate_preview(entry)
                else
                  Log.log.debug('skip by filter')
                end
              when 'link'
                Log.log.debug('Ignoring link.')
              when 'folder'
                if @option_skip_folders.include?(entry['path'])
                  Log.log.debug { "#{entry['path']} folder (skip list)".bg(:red) }
                else
                  Log.log.debug { "#{entry['path']} folder".green }
                  # get folder content
                  folder_entries = @api_node.read_folder_content(entry['id'])
                  # process all items in current folder
                  folder_entries.each do |folder_entry|
                    # add path for older versions of ES
                    folder_entry['path'] = entry_path_with_slash + folder_entry['name'] if !folder_entry.key?('path')
                    folder_entry['parent_file_id'] = entry['id']
                    entries_to_process.push(folder_entry)
                  end
                end
              else
                Log.log.warn { "unknown entry type: #{entry['type']}" }
              end
            rescue StandardError => e
              Log.log.warn { "An error occurred: #{e}, ignoring" }
            end
          end
          found_file_ids
        end

        # --- DSL ---

        # scan, events and trevents connect to the Node API (setup: :setup_node_api).
        # `check`, `test` and `show` work without Node API authentication.
        # They run local programs (`ffmpeg`, ImageMagick...) on files of the server, and write local files (temporary files, local storage):
        # refused at level high (no local process), as local transfer agents (see `Cli::Security`)
        command :scan,     description: 'Scan a file or folder and generate previews', setup: :setup_node_api, security: :medium,
          arguments: [{name: :path, description: 'File or folder from which to start scanning', mandatory: false, default: '/'}]
        command :events,   description: 'Process file events and generate previews',        setup: :setup_node_api, security: :medium, action: ->(**) { run_event_loop(:events) }
        command :trevents, description: 'Process transfer events and generate previews',    setup: :setup_node_api, security: :medium, action: ->(**) { run_event_loop(:trevents) }
        command :check,    description: 'Check required tools are installed', security: :medium, action: ->(**) { tools_cleanup { Cli::Result::Status.new('Tools validated') } }
        command :show,     read_only: false, description: 'Generate and display preview of a source file', security: :medium,
          arguments: [{name: :source_file, description: 'Local file to preview', complete: :file, access: :read}]
        command :test,     description: 'Test preview generation for a source file', security: :medium,
          arguments: [
            {name: :source_file, description: 'Local file to preview', complete: :file, access: :read},
            {name: :format, description: 'Preview output format', allowed: Generator::PREVIEW_FORMATS, mandatory: false, default: :png}
          ]
        # Server that listens on the network, reads a local folder, and runs local programs
        command :server, description: 'Start a web server that plays videos in a browser, transcoded on demand, and converts images', security: :low,
          arguments: [{name: :parameters, description: 'Settings of the preview server', type: Hash, mandatory: false, default: {}, schema: SERVER_OPTIONS}]

        # --- setup ---

        # Build the Node API and set up storage references for scan/events/trevents.
        # @return [Hash] empty ctx (state stored in instance variables)
        def setup_node_api(**)
          @api_node = Node::Api.new(**basic_auth_params)
          @transfer_server_address = URI.parse(@api_node.base_url).host
          # Get current access key information
          @access_key_self = @api_node.read('access_keys/self')
          # TODO: check events is activated here:
          # note that docroot is good to look at as well
          node_info = @api_node.read('info')
          Log.log.debug { "root: #{node_info['docroot']}" }
          # Default storage url to local file if not provided
          option_root_url = options.get_option(:root_url, mandatory: true)
          option_root_url = UriReader.file_url(@access_key_self['storage']['path']) if option_root_url.eql?(REMOTE_ACCESS) && @access_key_self['storage']&.fetch('type').eql?('local')
          @access_remote = !UriReader.file?(option_root_url)
          Log.log.debug { "remote: #{@access_remote}" }
          # TODO: can the `previews` folder parameter be read from Node API ?
          @option_skip_folders.push("/#{@option_previews_folder}")
          if @access_remote
            # NOTE: the filter "name", it's why we take the first one
            @previews_folder_entry = @api_node.read_folder_content(@access_key_self['root_file_id'], {name: @option_previews_folder}).first
            raise Cli::Error, "Folder #{@option_previews_folder} does not exist on node. " \
              'Please create it in the storage root, or specify an alternate name.' if @previews_folder_entry.nil?
          else
            @local_storage_root = UriReader.file_path(option_root_url)
            # On Windows, an absolute path has a drive, e.g. `D:/storage`
            Aspera.assert(@local_storage_root.start_with?('/') || File.absolute_path?(@local_storage_root), type: Cli::BadArgument) { "not local storage: #{@local_storage_root}" }
            Aspera.assert(File.directory?(@local_storage_root), type: Cli::Error) { "Local storage root folder #{@local_storage_root} does not exist." }
            # The root (option `root_url`) and the previews folder (option `previews_folder`) can be chosen by the client:
            # files are read in the root, and written (previews, marker) or deleted (previews of deleted files) in the previews folder, see Security
            # Real path: the root can be, or be in, a symbolic link (e.g. a mount, `/tmp` on macOS)
            @local_storage_root = File.realpath(Cli::Security.instance.readable_path(@local_storage_root))
            @local_preview_folder = Cli::Security.instance.writable_path(File.join(@local_storage_root, @option_previews_folder))
            Aspera.assert(File.directory?(@local_preview_folder), type: Cli::Error) { "Folder #{@local_preview_folder} does not exist locally. Please create it, or specify an alternate name." }
            # Protection to avoid clash of file id for two different access keys
            marker_file = File.join(@local_preview_folder, AK_MARKER_FILE)
            Log.log.debug { "marker file: #{marker_file}" }
            if File.exist?(marker_file)
              ak = File.read(marker_file).chomp
              Aspera.assert(@access_key_self['id'].eql?(ak)) { "mismatch access key in #{marker_file}: contains #{ak}, using #{@access_key_self['id']}" }
            else
              File.write(marker_file, @access_key_self['id'])
            end
          end
          {}
        end

        # --- handlers ---

        def action_scan(path:, **)
          tools_cleanup do
            apifid =
              if (selector = Cli::Parser.percent_selector(path))
                Aspera.assert_values(selector[:field], ['id'], type: Cli::BadArgument) { 'file id' }
                Node::NodeFileId.new(@api_node, selector[:value].to_s.empty? ? @access_key_self['root_file_id'] : selector[:value])
              else
                @api_node.resolve_api_fid(@access_key_self['root_file_id'], path)
              end
            @filter_block = Cli::Plugins::Base.file_matcher(options.get_option(:filter))
            found_file_ids = scan_folder_files(@api_node.read("files/#{apifid.file_id}"))
            # Only a scan of the storage root finds all the files
            delete_orphan_previews(found_file_ids) if apifid.file_id.eql?(@access_key_self['root_file_id'])
            finished(:scan)
          end
        end

        # Status message for generation
        MSG_GEN_TITLE = 'Generated: '

        def action_test(source_file:, format:, **)
          tools_cleanup do
            # Written where the caller chooses: in `writable_paths` at level `medium`
            generated_file_path = Cli::Security.instance.writable_path(preview_filename(format, options.get_option(:base)))
            Generator.new(source_file, generated_file_path, @gen_options, @tmp_folder).generate
            Cli::Result::Status.new("#{MSG_GEN_TITLE}#{generated_file_path}")
          end
        end

        def action_show(source_file:, **)
          status = action_test(source_file: source_file, format: :png)
          formatter.display_status(status.data)
          generated_file_path = status.data.delete_prefix(MSG_GEN_TITLE)
          Cli::Result::Image.new(UriReader.file_url(generated_file_path))
        end

        def action_server(parameters: {}, **)
          require_relative '../../secret/strength'
          require_relative '../../web_server_simple'
          require_relative 'stream_servlet'
          # missing parameters take the default of the schema
          defaults = Schema::Registry.instance.reader(SERVER_OPTIONS).current['properties'].filter_map { |name, property| [name.to_sym, property['default']] if property.key?('default') }.to_h
          parameters = defaults.merge(parameters.symbolize_keys)
          api_key = parameters[:api_key]
          Secret::Strength.assert_strong(api_key, name: 'api_key', min_bits: parameters[:api_key_min_bits], type: Cli::BadArgument) unless api_key.nil?
          Aspera.assert(parameters[:docroot].nil? || File.directory?(parameters[:docroot]), type: Cli::BadArgument) { "docroot: no such folder: #{parameters[:docroot]}" }
          # Fail now, not when a video is opened
          %i[ffmpeg ffprobe].each { |tool| Utils.silent_execute(tool, '-version') }
          Utils.available_h264_encoder
          engine = nil
          WebServerSimple.serve(parameters, StreamServlet, protected: !api_key.nil?, what: 'api_key', type: Cli::BadArgument) do
            Log.log.warn('No api_key: the server opens videos without authentication') if api_key.nil?
            engine = StreamEngine.new(**parameters.slice(:docroot, :max_sessions, :max_images, :threads, :idle_sec), agent_options: parameters[:agent].symbolize_keys)
            [engine, parameters.slice(:api_key, :allowed_origin)]
          end
          Cli::Result::Status.new('Preview server terminated')
        ensure
          engine&.close
        end

        private

        # Check tools and set option flag.
        # Create the temporary folder for the command, and clean it up after.
        def tools_cleanup(&)
          FileTypes.instance.detect_mime = options.get_option(:detect_mime, mandatory: true)
          Utils.check_tools(@option_skip_types, font: @gen_options.thumb_text_font)
          VectorConverter.check unless @option_skip_types.include?(:image)
          FileUtils.mkdir_p(@tmp_folder)
          Log.log.debug { "tmpdir: #{@tmp_folder}" }
          # The original files are downloaded there: this folder is not chosen by the client
          Cli::Security.instance.with_own_folder(@tmp_folder, &)
        ensure
          Log.log.debug { "cleaning up temp folder #{@tmp_folder}" }
          FileUtils.rm_rf(@tmp_folder)
        end

        # Shared event-loop body for :events and :trevents.
        # @param command [:events, :trevents]
        # @param filter  [String, Regexp, Proc, nil] optional filter expression
        def run_event_loop(command)
          tools_cleanup do
            filter = options.get_option(:filter)
            @filter_block = Cli::Plugins::Base.file_matcher(filter)
            iteration_persistency = nil
            if options.get_option(:once_only, mandatory: true)
              iteration_persistency = PersistencyActionOnce.new(
                manager: persistency,
                data:    [],
                id:      IdGenerator.from_list(
                  'preview_iteration',
                  command.to_s,
                  options.get_option(:url, mandatory: true),
                  options.get_option(:username, mandatory: true)
                )
              )
            end
            send(:"process_#{command}", iteration_persistency)
            finished(command)
          end
        end
      end
    end
  end
end
