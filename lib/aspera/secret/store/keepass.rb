# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../environment'
require_relative '../../log'
require_relative '../hider'
require_relative '../reference'
require_relative 'base'
require 'open3'
require 'rexml/parseexception'
require 'rexml/parsers/streamparser'
require 'rexml/streamlistener'
require 'time'
require 'tmpdir'

module Aspera
  module Secret
    module Store
      # Read secrets in a KeePass database (`.kdbx`), with the tool `keepassxc-cli` of KeePassXC. Read only.
      # https://keepassxc.org/docs/KeePassXC_UserGuide#_command_line_tool
      #
      # The whole database is read with command `export` (XML on standard output), when used, and again when a file is modified:
      # - values are exact: in the text of command `show`, one cannot know where a value with several lines ends
      # - labels of references, maybe given by a client, are never arguments of the tool
      # - the key is derived (slow by design) once, not once per secret
      #
      # The label of an entry is its path: `<group>/<entry>`, without the root group. An entry is found by its label, its id (UUID), or its title if unique.
      # Reference: `secret://<store>/<group>/<entry>[#<field>]`, field `password` by default.
      # Fields: `username`, `password`, `url`, `notes` (or `description`), and custom attributes by name.
      class Keepass < Base
        TOOL = 'keepassxc-cli'
        # Folder of the tool, when it is not in `PATH`
        MACOS_FOLDER = '/Applications/KeePassXC.app/Contents/MacOS'
        WINDOWS_VARIABLES = %w[ProgramW6432 ProgramFiles].freeze
        WINDOWS_FOLDER = 'KeePassXC'
        # Max time to read the database, in seconds: the derivation of the key takes usually about one second
        TIMEOUT = 120
        # Default configuration, but messages in English, whatever the language of the user: see `failure`
        TOOL_CONFIG = "[GUI]\nLanguage=en\n"
        # Standard attributes of an entry: name in database → field
        STANDARD_FIELDS = {
          'UserName' => 'username',
          'Password' => 'password',
          'URL'      => 'url',
          'Notes'    => 'notes'
        }.freeze
        TITLE = 'Title'
        # Reference to a field of another entry: `{REF:<field>@<search in>:<text>}`, https://keepass.info/help/base/fieldrefs.html
        # KeePass and KeePassXC create them with the id of the entry (`I`)
        FIELD_REFERENCE = /\{REF:([A-Z])@([A-Z]):([^{}]*)\}/i
        REFERENCE_FIELDS = {'T' => TITLE, 'U' => 'UserName', 'P' => 'Password', 'A' => 'URL', 'N' => 'Notes'}.freeze
        MAX_REFERENCES = 10
        # Id of no group
        NULL_ID = '00000000-0000-0000-0000-000000000000'
        # Origin of times in KDBX 4: 0001-01-01
        TIME_ORIGIN = Time.utc(1, 1, 1).to_i
        READ_ONLY = 'type keepass is read only: change the database with KeePassXC or KeePass'
        private_constant :TOOL, :MACOS_FOLDER, :WINDOWS_VARIABLES, :WINDOWS_FOLDER, :TIMEOUT, :TOOL_CONFIG, :STANDARD_FIELDS, :TITLE,
          :FIELD_REFERENCE, :REFERENCE_FIELDS, :MAX_REFERENCES, :NULL_ID, :TIME_ORIGIN, :READ_ONLY

        PARAMETERS = %i[file password key_file].freeze

        # Entry of the database
        # @!attribute id           [String]              UUID
        # @!attribute label        [String]              Path, followed by `/<id>` if several entries have this path
        # @!attribute path         [String]              Groups, and title (id if it is empty), separated with `/`
        # @!attribute folder       [String]              Path of group, empty for the root group
        # @!attribute attributes   [Hash<String,String>] Attributes as in the database: `Title`, `UserName`..., and custom ones
        # @!attribute protected    [Array<String>]       Names of attributes protected in the database
        # @!attribute updated_time [Time, nil]           Time of last modification
        Entry = Data.define(:id, :label, :path, :folder, :attributes, :protected, :updated_time)
        private_constant :Entry

        # Element of the XML export
        Node = Struct.new(:name, :attributes, :children, :text) do
          def all(name) = children.select { |child| child.name.eql?(name) }
          def child(name) = children.find { |child| child.name.eql?(name) }
          def value(name) = child(name)&.text.to_s
        end
        private_constant :Node

        # Builds the tree of elements of the XML export
        class XmlListener
          include REXML::StreamListener

          # Elements not used, maybe large: former versions of entries, attachments, icons...
          IGNORED = %w[History Binaries CustomIcons CustomData AutoType DeletedObjects].freeze
          private_constant :IGNORED

          # @return [Node] Parent of the root element
          attr_reader :document

          def initialize
            @document = new_node(nil, {})
            @stack = [@document]
            # Number of open elements that are ignored
            @ignored = 0
          end

          def tag_start(name, attributes)
            return @ignored += 1 if @ignored.positive? || IGNORED.include?(name)
            node = new_node(name, attributes)
            @stack.last.children.push(node)
            @stack.push(node)
          end

          def tag_end(_name)
            @ignored.positive? ? @ignored -= 1 : @stack.pop
          end

          def text(text)
            @stack.last.text << text unless @ignored.positive?
          end

          private

          def new_node(name, attributes) = Node.new(name, attributes, [], +'')
        end
        private_constant :XmlListener

        class << self
          # `password` is the value, or `@file:<path>`
          def arguments(params)
            params[:password].nil? ? params : params.merge(password: Bootstrap.new('password', params[:password]))
          end

          # Only absolute folders of `PATH`: not the current folder
          # @return [String, nil] Path of `keepassxc-cli`: in `PATH`, or in the usual folder of KeePassXC on macOS and Windows
          def find_tool
            name = Environment.instance.exe_file(TOOL)
            folders = ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).select { |folder| File.absolute_path?(folder) } + usual_folders
            folders.map { |folder| File.join(folder, name) }.find { |path| File.file?(path) && File.executable?(path) }
          end

          private

          # @return [Array<String>] Folders where KeePassXC is installed, not in `PATH`
          def usual_folders
            case Environment.instance.os
            when Environment::OS_MACOS then [MACOS_FOLDER]
            when Environment::OS_WINDOWS then ENV.values_at(*WINDOWS_VARIABLES).compact.uniq.map { |folder| File.join(folder, WINDOWS_FOLDER) }
            when Environment::OS_LINUX, Environment::OS_AIX then []
            else Aspera.error_unexpected_value(Environment.instance.os) { 'OS' }
            end
          end
        end

        # At least one of `password` and `key_file` is required.
        # @param file     [String]                 Path of database
        # @param password [String, Bootstrap, nil] Password of database: the value, or `@file:<path>`, `nil` for a database without password
        # @param key_file [String, nil]            Path of key file
        def initialize(file: nil, password: nil, key_file: nil)
          super()
          {file: file, key_file: key_file}.compact.each do |name, path|
            raise Error, "keepass store: #{name}: expecting a path" unless path.is_a?(String) && !path.empty?
          end
          raise Error, 'keepass store: file is required: path of the database' if file.nil?
          raise Error, 'keepass store: password or key_file is required' if password.nil? && key_file.nil?
          password = Bootstrap.new('password', password) unless password.nil? || password.is_a?(Bootstrap)
          # Absolute paths: cannot be an option of the tool
          @file = File.expand_path(file)
          @key_file = File.expand_path(key_file) unless key_file.nil?
          @password = password
          # State of files when the database was read, `nil` before
          @state = nil
          @lock = Mutex.new
        end

        def info
          {
            file:     @file,
            key_file: @key_file,
            tool:     self.class.find_tool || "#{TOOL} not found"
          }.compact
        end

        def ids
          entries.map { |entry| {id: entry.id, label: entry.label} }
        end

        # Only the fields that other stores accept, e.g. to copy the entries to another store: no id nor custom attribute
        def all
          entries.map do |entry|
            values = resolved_fields(entry)
            {label: entry.label, username: values['username'], password: values['password'], url: values['url'], description: values['notes']}.compact
          end
        end

        # @param label     [String]      Label or title of the entry
        # @param id        [String, nil] UUID of the entry, instead of the label
        # @param exception [Boolean]     Raise if not found
        # @return [Hash, nil] `label`, `id`, and the fields that are not empty, `nil` if not found and `exception` is `false`
        def get(label:, id: nil, exception: true)
          entry = find(id || label, exception: exception)
          return if entry.nil?
          values = resolved_fields(entry)
          # Custom attributes may have any name
          Hider.instance.add_secret_values(*entry.protected.filter_map { |name| values[STANDARD_FIELDS.fetch(name, name)] })
          {label: entry.label, id: entry.id}.merge(values.transform_keys(&:to_sym).except(:label, :id))
        end

        def read_only? = true

        def set(_options)
          raise Error, READ_ONLY
        end

        def delete(label:, id: nil)
          raise Error, READ_ONLY
        end

        def read_reference(ref)
          entry = find(ref.path)
          {value: resolve(field_value(fields(entry), ref, default: DEFAULT_FIELD)), version: nil, updated_time: entry.updated_time}
        end

        def read_fields(ref)
          entry = find(ref.path)
          {fields: field_names(fields(entry)), version: nil, updated_time: entry.updated_time}
        end

        def write_reference(_ref, _fields)
          raise Error, READ_ONLY
        end

        # Entries and groups of a group
        # @param path    [String]              Path of group, `/` at the end optional, empty for the root group
        # @param options [Hash<String,String>] None supported
        # @return [Array<Hash>] `name`, `folder` (`true` for a group), by name
        # @raise [NotFound] No such group
        def list_folder(path, options = {})
          check_list_options(options)
          check_name(path)
          folder = path.delete_suffix('/')
          groups = database[:groups]
          raise NotFound, "no group: #{path}" unless folder.empty? || groups.key?(folder)
          prefix = folder.empty? ? '' : "#{folder}/"
          items = groups.filter_map { |group, parent| {name: group.delete_prefix(prefix), folder: true} if parent.eql?(folder) }
          items.concat(entries.filter_map { |entry| {name: entry.label.delete_prefix(prefix), folder: false} if entry.folder.eql?(folder) })
          items.sort_by { |item| [item[:name], item[:folder] ? 0 : 1] }
        end

        private

        # Entries that are not in the recycle bin
        # @return [Array<Entry>]
        def entries = database[:entries]

        # @param identifier [String] Label, id or title given by the user or a client
        # @raise [Error] Not a name: it would also change the messages that contain it
        def check_name(identifier)
          Aspera.assert_type(identifier, String, type: Error) { 'keepass entry' }
          raise Error, 'invalid name: not UTF-8, or with a control character (e.g. end of line)' if !identifier.valid_encoding? || identifier.match?(/[[:cntrl:]]/)
        end

        # @param identifier [String]  Label, id or title of entry
        # @param exception  [Boolean] Raise if not found
        # @return [Entry, nil] Entry, `nil` if not found and `exception` is `false`
        # @raise [NotFound] Not found, or several entries
        def find(identifier, exception: true)
          check_name(identifier)
          id = identifier.delete('{}-').downcase
          found = entries.find { |entry| entry.label.eql?(identifier) } || entries.find { |entry| entry.id.delete('-').eql?(id) }
          return found unless found.nil?
          raise NotFound, "several entries with path #{identifier}: use #{identifier}/<id>, or the id" if entries.any? { |entry| entry.path.eql?(identifier) }
          # An entry without title is found by its id
          same_title = identifier.empty? ? [] : entries.select { |entry| entry.attributes[TITLE].eql?(identifier) }
          raise NotFound, "several entries with title #{identifier}: use the path <group>/<entry>" if same_title.size > 1
          raise NotFound, "no entry: #{identifier}" if same_title.empty? && exception
          same_title.first
        end

        # @param entry [Entry]
        # @return [Hash<String,String>] Name of field → value, as in the database, only if not empty
        def fields(entry)
          standard = STANDARD_FIELDS.to_h { |name, field| [field, entry.attributes[name].to_s] }
          custom = entry.attributes.except(TITLE, *STANDARD_FIELDS.keys)
          # A custom attribute does not hide a standard field, but it hides the alias of `notes`
          {**standard, 'description' => standard['notes'], **custom, **standard}.reject { |_, value| value.empty? }
        end

        # @param entry [Entry]
        # @return [Hash<String,String>] Fields, with references to other entries replaced
        def resolved_fields(entry)
          fields(entry).transform_values { |value| resolve(value) }
        end

        # Replace the references to fields of other entries, e.g. an entry that uses the password of another one.
        # Other placeholders (e.g. `{USERNAME}`) are not replaced.
        # @param value [String]  Value of a field
        # @param count [Integer] Number of references followed
        # @return [String] Value
        # @raise [Error] Reference not supported, or to an entry that does not exist: else a wrong value would be used as secret
        def resolve(value, count = 0)
          value.gsub(FIELD_REFERENCE) do
            field, search_in, id = Regexp.last_match.captures
            name = REFERENCE_FIELDS[field.upcase]
            # The searched text may be a secret: not in message
            raise Error, "unsupported reference to another entry: {REF:#{field}@#{search_in}:...}" if name.nil? || !search_in.casecmp?('I')
            raise Error, 'too many references between entries' if count >= MAX_REFERENCES
            target = entries.find { |entry| entry.id.delete('-').casecmp?(id) }
            raise NotFound, "reference to another entry that does not exist: {REF:#{field}@#{search_in}:#{id}}" if target.nil?
            resolve(target.attributes[name].to_s, count + 1)
          end
        end

        # Content of the database, read when used and again when a file (database, key, password) is modified
        # @return [Hash] `entries` (`Array<Entry>`) and `groups` (`Hash`: path of group → path of its parent), without the recycle bin
        def database
          @lock.synchronize do
            # Before reading: a file modified meanwhile is read again next time
            state = [file_state('database', @file), (file_state('key file', @key_file) unless @key_file.nil?), @password&.mtime]
            next @database if state.eql?(@state)
            @database = parse(export)
            @state = state
            @database
          end
        end

        # @param what [String] Description of file
        # @param path [String] Path of file
        # @return [Array] Values that change when the file is modified
        # @raise [Error] Not a file, or not readable
        def file_state(what, path)
          raise Error, "keepass store: no #{what}: #{path}" unless File.file?(path)
          raise Error, "keepass store: #{what} not readable: #{path}" unless File.readable?(path)
          stat = File.stat(path)
          [stat.mtime, stat.size]
        end

        # @return [String] The database in XML, with secrets
        # @raise [AuthenticationError] Wrong password or key file
        # @raise [Error] Database not read
        def export
          tool = self.class.find_tool
          raise Error, "#{TOOL} not found: install KeePassXC (https://keepassxc.org), or add the folder of #{TOOL} to PATH" if tool.nil?
          options = ['--format', 'xml']
          options.push('--key-file', @key_file) unless @key_file.nil?
          options.push('--no-password') if @password.nil?
          output, errors, status = run([tool], 'export', *options, '--', @file, input: password_line)
          raise failure(errors) unless status.success?
          # Characters refused in XML, e.g. in a protected attribute
          Log.log.warn { "#{TOOL}: control characters are removed from values of #{@file}" } if errors.match?(/Stripping invalid XML/i)
          output
        end

        # @return [String] Line read by the tool on standard input, empty for a database without password
        # @raise [Error] Password with several lines: the tool reads only the first one
        def password_line
          return '' if @password.nil?
          password = @password.value
          raise Error, 'keepass store: the password shall be one line' if password.match?(/[\r\n]/)
          "#{password}\n"
        end

        # Reason given by the tool, without the prompt of password (first line)
        # @param errors [String] Standard error of the tool
        # @return [Error]
        def failure(errors)
          message = errors.sub(/^Enter password to unlock .*$/, '').strip
          return AuthenticationError.new("keepass store: #{@file}: wrong password#{' or key file' unless @key_file.nil?}") if message.match?(/Invalid credentials/i)
          Error.new("#{TOOL}: #{message.empty? ? 'failed' : message}")
        end

        # Run the tool, without shell. Its output contains secrets: not logged.
        # @param command   [Array<String>] Program, and its first arguments
        # @param arguments [Array<String>] Arguments, without secret
        # @param input     [String]        Standard input
        # @return [Array(String, String, Process::Status)] Standard output, standard error, status
        # @raise [Error] Not executed, or too long
        def run(command, *arguments, input:)
          Log.log.debug { "command: #{[*command, *arguments].map { |a| Environment.shell_escape_pretty(a) }.join(' ')}" }
          # The tool updates its configuration files: not those of the user
          Dir.mktmpdir('keepass') do |folder|
            config = File.join(folder, 'keepassxc.ini')
            File.write(config, TOOL_CONFIG)
            Open3.popen3(tool_environment(config, File.join(folder, 'local.ini')), *command, *arguments) do |stdin, stdout, stderr, process|
              [stdin, stdout, stderr].each(&:binmode)
              # An error in a thread (e.g. stream closed after a timeout) is raised by `value`, not displayed
              readers = [stdout, stderr].map do |io|
                Thread.new { io.read.force_encoding(Encoding::UTF_8).scrub }.tap { |thread| thread.report_on_exception = false }
              end
              write_input(stdin, input)
              if process.join(TIMEOUT).nil?
                ::Process.kill(:KILL, process.pid)
                process.join
                raise Error, "#{TOOL}: stopped after #{TIMEOUT} seconds"
              end
              [*readers.map(&:value), process.value]
            end
          end
        rescue SystemCallError => e
          raise Error, "#{TOOL}: not executed: #{e.message}"
        end

        # @return [Hash<String,String>] Environment variables of the tool
        def tool_environment(config, local_config)
          variables = {'KPXC_CONFIG' => config, 'KPXC_CONFIG_LOCAL' => local_config, 'ENCODING_OVERRIDE' => 'UTF-8'}
          # Characters of password and paths, e.g. in a service where the locale is not set
          variables['LC_ALL'] = 'C.UTF-8' unless Environment.instance.os.eql?(Environment::OS_WINDOWS)
          variables
        end

        # The tool may stop before it reads its input, e.g. unsupported option
        def write_input(stdin, input)
          stdin.write(input)
          stdin.close
        rescue Errno::EPIPE, Errno::EINVAL
          nil
        end

        # @param xml [String] XML export
        # @return [Hash] See `database`
        # @raise [Error] Not the expected XML
        def parse(xml)
          # On Windows, each end of line is written as CR LF
          xml = xml.gsub("\r\n", "\n") if xml[/\A[^\n]*\n/]&.end_with?("\r\n")
          listener = XmlListener.new
          # An XML parser replaces CR by LF, but not its character reference: values are kept
          REXML::Parsers::StreamParser.new(xml.gsub("\r", '&#13;'), listener).parse
          file = listener.document.child('KeePassFile')
          root = file&.child('Root')&.child('Group')
          raise Error, "#{TOOL}: unexpected export" if root.nil?
          entries = []
          groups = {}
          read_group(root, '', recycle_bin(file), entries, groups)
          {entries: unique_labels(entries), groups: groups}
        rescue REXML::ParseException
          # The cause would give a part of the XML, with secrets
          raise Error, "#{TOOL}: unexpected export", cause: nil
        end

        # @param file [Node] Root element
        # @return [String, nil] Id of the group of deleted entries, `nil` if none
        def recycle_bin(file)
          text = file.child('Meta')&.value('RecycleBinUUID').to_s
          return if text.empty?
          id = uuid(text)
          id unless id.eql?(NULL_ID)
        end

        # Add the entries and groups of a group, and of its groups
        # @param node    [Node]         Group
        # @param path    [String]       Path of group, empty for the root group
        # @param bin     [String, nil]  Id of recycle bin
        # @param entries [Array<Entry>] Entries found
        # @param groups  [Hash]         Path of groups found → path of parent
        def read_group(node, path, bin, entries, groups)
          prefix = path.empty? ? '' : "#{path}/"
          entries.concat(node.all('Entry').map { |entry| read_entry(entry, path, prefix) })
          node.all('Group').each do |group|
            next if uuid(group.value('UUID')).eql?(bin)
            sub = "#{prefix}#{group.value('Name')}"
            groups[sub] = path
            read_group(group, sub, bin, entries, groups)
          end
        end

        # @return [Entry] Entry, its label is its path
        def read_entry(node, folder, prefix)
          strings = node.all('String')
          attributes = strings.to_h { |string| [string.value('Key'), string.value('Value')] }
          protected_names = strings.filter_map { |string| string.value('Key') if string.child('Value')&.attributes&.[]('ProtectInMemory').eql?('True') }
          id = uuid(node.value('UUID'))
          path = "#{prefix}#{attributes[TITLE].to_s.empty? ? id : attributes[TITLE]}"
          Entry.new(
            id: id, label: path, path: path, folder: folder, attributes: attributes, protected: protected_names,
            updated_time: time(node.child('Times')&.value('LastModificationTime'))
          )
        end

        # Several entries of a group may have the same title
        # @return [Array<Entry>] Entries, with the id in the label when their path is not unique
        def unique_labels(entries)
          count = entries.map(&:path).tally
          entries.map { |entry| count[entry.path] > 1 ? entry.with(label: "#{entry.path}/#{entry.id}") : entry }
        end

        # @param text [String] UUID in base64
        # @return [String] UUID as shown by KeePassXC
        def uuid(text)
          text.unpack1('m').unpack1('H*').sub(/\A(.{8})(.{4})(.{4})(.{4})(.{12})\z/, '\1-\2-\3-\4-\5')
        end

        # @param text [String, nil] Time: ISO 8601, or number of seconds since year 1 in base64 (KDBX 4)
        # @return [Time, nil]
        def time(text)
          return if text.to_s.empty?
          return Time.iso8601(text) if text.include?(':')
          seconds = text.unpack1('m').unpack1('q<')
          Time.at(TIME_ORIGIN + seconds).utc unless seconds.nil?
        rescue ArgumentError
          nil
        end
      end
    end
  end
end
