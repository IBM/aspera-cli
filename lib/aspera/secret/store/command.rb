# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../environment'
require_relative '../hider'
require_relative 'base'
require 'json'

module Aspera
  module Secret
    module Store
      # Read secrets with the command line tool of a vault that has no type of its own (e.g. `gcloud`, `bw`, `pass`), on its standard output.
      # Read only: secrets are managed with the tool.
      #
      # It executes a program: an application that takes its configuration from others shall refuse this type (`ascli`: `Cli::VaultManager`).
      # The path and the field of a reference may come from others: they are checked before they are given to the tool (`command_line`).
      class Command < Base
        # `text`: whole output without the last end of line, `line`: first line, `json`: object with fields
        FORMATS = %w[text line json].freeze
        DEFAULT_TIMEOUT = 30
        PLACEHOLDERS = %w[path field].freeze
        # Other braces are kept as is, e.g. JSON
        PLACEHOLDER_REGEX = /\{([A-Za-z_][A-Za-z0-9_]*)\}/
        # The value would be the name of an option of the tool
        OPTION_NAME_REGEX = /\A-+\{/
        # Hyphen, and the characters that some tools take for a hyphen (e.g. PowerShell: en dash)
        DASH_REGEX = /\A[\p{Pd}\u2212]/
        # Extensions of programs on Windows, in the order that Ruby uses
        WINDOWS_EXTENSIONS = %w[.exe .com .cmd .bat].freeze
        # Programs that Windows executes itself, others (`.cmd`, `.bat`) are executed by `cmd.exe`
        WINDOWS_NATIVE_EXTENSIONS = %w[.exe .com].freeze
        # `cmd.exe` interprets the arguments of a batch file, also when they are given as an array: Ruby adds quotes only for a space, a tab or a quote.
        # Only the characters that are safe with or without quotes, for `cmd.exe` and for a batch file that uses its arguments.
        BATCH_UNSAFE_REGEX = %r{[^A-Za-z0-9_.:/\\@+ -]}
        # Ruby puts an argument with one of them between quotes on Windows, without escape of a `\` at the end: the quote that follows is then part of the argument, with what comes next
        SPACE_QUOTE_REGEX = /[[:space:]"]/
        # Maximum length of the messages of the tool in errors
        MESSAGE_LENGTH = 300
        # Maximum time, in seconds, to wait for the end of a tool that was killed
        KILL_DELAY = 5
        private_constant :FORMATS, :DEFAULT_TIMEOUT, :PLACEHOLDERS, :PLACEHOLDER_REGEX, :OPTION_NAME_REGEX, :DASH_REGEX, :WINDOWS_EXTENSIONS,
          :WINDOWS_NATIVE_EXTENSIONS, :BATCH_UNSAFE_REGEX, :SPACE_QUOTE_REGEX, :MESSAGE_LENGTH, :KILL_DELAY
        PARAMETERS = %i[get format timeout].freeze

        # @param get     [Array<String>] Program and its arguments, with placeholders `{path}` (required) and `{field}`
        # @param format  [String]        Format of the output of the tool: `text`, `line` or `json`
        # @param timeout [Numeric]       Maximum time of execution, in seconds
        def initialize(get: nil, format: 'text', timeout: DEFAULT_TIMEOUT)
          super()
          raise Error, "format: unknown #{format}, use one of: #{FORMATS.join(', ')}" unless FORMATS.include?(format)
          raise Error, 'timeout: expecting a number of seconds > 0' unless timeout.is_a?(Numeric) && timeout.positive? && timeout.finite?
          @format = format
          @timeout = timeout
          check_template(get)
          @program, *@arguments = get.map { |item| item.dup.freeze }
          @field_in_command = placeholders(@arguments).include?('field')
          raise Error, 'get: {field} cannot be used with format json: the field is read in the output' if @field_in_command && @format.eql?('json')
        end

        def info
          {program: @program, format: @format, timeout: @timeout}
        end

        def read_only? = true

        def all = raise_read_only('list')

        def ids = raise_read_only('list')

        def set(_options) = raise_read_only('create')

        def delete(**) = raise_read_only('delete')

        def list_folder(_path, _options = {}) = raise_read_only('list')

        # @param label [String] Path of the secret
        # @return [Hash] `label`, and `password`, or the fields of the JSON object.
        #   Never `nil`: the tool does not tell if the secret is missing, or if it failed.
        def get(label:, **)
          fields = @format.eql?('json') ? output_object(run(label)).transform_keys(&:to_sym) : {password: read_text(label, DEFAULT_FIELD)}
          {label: label}.merge(fields.except(:label))
        end

        # The field can be an argument of the tool
        def get_field(label:, field:)
          read_reference(Reference.new(text: label, store: '', path: label, options: {}, field: field))[:value]
        end

        # Same checks as before the execution of the tool
        def check_reference(ref)
          super
          command_line(ref.path, ref.field || DEFAULT_FIELD)
          nil
        end

        def read_reference(ref)
          value =
            if @format.eql?('json')
              field_value(output_object(run(ref.path)), ref, default: DEFAULT_FIELD)
            else
              read_text(ref.path, ref.field || DEFAULT_FIELD)
            end
          raise Error, "field #{ref.field || DEFAULT_FIELD} is empty" if value.empty?
          {value: value, version: nil, updated_time: nil}
        end

        def read_fields(ref)
          raise Error, 'type command: the field is given to the tool, its names are not known' if @field_in_command
          fields =
            if @format.eql?('json')
              field_names(output_object(run(ref.path)))
            else
              read_text(ref.path, DEFAULT_FIELD)
              [DEFAULT_FIELD]
            end
          {fields: fields, version: nil, updated_time: nil}
        end

        private

        def raise_read_only(operation)
          raise Error, "type command: read only, #{operation} is not supported: use the tool of the vault"
        end

        # @param template [Object] Parameter `get`
        # @raise [Error] Invalid value
        def check_template(template)
          valid = template.is_a?(Array) && !template.empty? && template.all? { |item| item.is_a?(String) && !item.include?("\0") } && !template.first.empty?
          raise Error, 'get: expecting an array of strings: program and its arguments' unless valid
          raise Error, 'get: no placeholder in the program' unless placeholders(template.take(1)).empty?
          names = placeholders(template)
          unknown = names - PLACEHOLDERS
          raise Error, "get: unknown placeholder: #{unknown.map { |name| "{#{name}}" }.join(', ')}, use: {path}, {field}" unless unknown.empty?
          raise Error, 'get: {path} is required in the arguments' unless names.include?('path')
          return unless template.any? { |item| item.match?(OPTION_NAME_REGEX) }
          raise Error, 'get: a placeholder cannot be the name of an option'
        end

        # @param items [Array<String>] Arguments
        # @return [Array<String>] Names of placeholders
        def placeholders(items) = items.flat_map { |item| item.scan(PLACEHOLDER_REGEX).flatten }.uniq

        # @param path  [String] Path of secret
        # @param field [String] Field of secret
        # @return [String] Value, never empty
        def read_text(path, field)
          raise NotFound, "no field: #{field}, only #{DEFAULT_FIELD}" unless @field_in_command || field.eql?(DEFAULT_FIELD)
          output = run(path, field)
          value =
            case @format
            when 'text' then output.chomp
            when 'line' then output.lines.first.to_s.chomp
            else Aspera.error_unexpected_value(@format) { 'format' }
            end
          raise Error, "#{program_name}: the value is empty" if value.empty?
          value
        end

        # @param output [String] Output of the tool
        # @return [Hash] Fields
        def output_object(output)
          data = JSON.parse(output)
          raise Error, "#{program_name}: the output is not a JSON object" unless data.is_a?(Hash)
          data
        rescue JSON::ParserError
          # The error of the parser has a part of the output: not in the message, nor in the cause
          raise Error, "#{program_name}: the output is not JSON", cause: nil
        end

        # @return [String] Name of the tool, for errors
        def program_name = File.basename(@program)

        # @param path  [String] Path of secret
        # @param field [String] Field of secret, only if it is given to the tool
        # @return [Array<String>] Program and arguments, placeholders replaced
        # @raise [Error] The program is not found (Windows), or a value is refused
        def command_line(path, field)
          program = @program
          batch = false
          if windows?
            program = find_windows_program
            batch = !WINDOWS_NATIVE_EXTENSIONS.include?(File.extname(program).downcase)
          end
          values = {'path' => checked_value('path', path, batch)}
          values['field'] = checked_value('field', field, batch) if @field_in_command
          arguments = @arguments.map do |template|
            # All at once: a placeholder in a value is not replaced
            argument = template.gsub(PLACEHOLDER_REGEX) { values.fetch(Regexp.last_match(1)) }
            raise Error, "the argument would be an option of #{program_name}: #{argument}" if argument.match?(DASH_REGEX) && !template.start_with?('-')
            raise Error, "the argument cannot have a space or a quote, and end with \\, on Windows: #{argument}" if windows? && argument.end_with?('\\') && argument.match?(SPACE_QUOTE_REGEX)
            argument
          end
          [program, *arguments]
        end

        # @param name  [String]  Name of placeholder
        # @param value [String]  Value from the reference
        # @param batch [Boolean] `true` if the value is given to `cmd.exe`
        # @return [String] Value in UTF-8
        # @raise [Error] Value refused
        def checked_value(name, value, batch)
          raise Error, "#{name}: empty" if value.empty?
          # Not declared as UTF-8 when the locale is not set
          text = [Encoding::US_ASCII, Encoding::BINARY].include?(value.encoding) ? value.dup.force_encoding(Encoding::UTF_8) : value.encode(Encoding::UTF_8)
          raise Error, "#{name}: not valid UTF-8" unless text.valid_encoding?
          raise Error, "#{name}: control characters are refused" if text.match?(/[[:cntrl:]]/)
          return text unless batch
          unsafe = text.scan(BATCH_UNSAFE_REGEX).uniq
          raise Error, "#{name}: characters refused, as #{program_name} is a batch file on Windows: #{unsafe.join(' ')}" unless unsafe.empty?
          text
        rescue EncodingError
          raise Error, "#{name}: not valid UTF-8"
        end

        def windows? = Environment.instance.os.eql?(Environment::OS_WINDOWS)

        # Windows: the full path is given to Ruby, so that the program executed is the one whose extension is checked.
        # The current folder is not searched, unlike `cmd.exe`.
        # @return [String] Full path of the program
        # @raise [Error] Not found
        def find_windows_program
          names = WINDOWS_EXTENSIONS.include?(File.extname(@program).downcase) ? [@program] : WINDOWS_EXTENSIONS.map { |extension| "#{@program}#{extension}" }
          folders = @program.match?(%r{[/\\:]}) ? [Dir.pwd] : ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).map { |folder| folder.delete('"') }.reject(&:empty?)
          found = folders.lazy.flat_map { |folder| names.map { |name| File.expand_path(name, folder) } }.find { |file| File.file?(file) }
          raise Error, "program not found: #{@program}" if found.nil?
          found
        end

        # Execute the tool
        # @param path  [String] Path of secret
        # @param field [String] Field of secret
        # @return [String] Standard output, never empty
        # @raise [Error] Program not found, failed, too long, or no output. The message never has the standard output.
        def run(path, field = DEFAULT_FIELD)
          stdout, stderr, status = capture(command_line(path, field))
          if !status.success?
            reason = status.exitstatus.nil? ? "signal #{status.termsig}" : "exit status #{status.exitstatus}"
            raise Error, "#{program_name} failed: #{reason}#{tool_message(stderr)}"
          end
          raise Error, "#{program_name}: no output#{tool_message(stderr)}" if stdout.empty?
          stdout.force_encoding(Encoding::UTF_8)
          raise Error, "#{program_name}: the output is not UTF-8 text" unless stdout.valid_encoding?
          stdout
        end

        # @param stderr [String] Standard error of the tool
        # @return [String] Its beginning on one line, without known secrets, to add to an error
        def tool_message(stderr)
          text = Secret::Hider.instance.hide_secrets_in_string(Environment.to_utf8(stderr), all: true).gsub(/[[:cntrl:][:space:]]+/, ' ').strip
          return '' if text.empty?
          text.length > MESSAGE_LENGTH ? ": #{text[0, MESSAGE_LENGTH]}..." : ": #{text}"
        end

        # Not mode `:capture` of `secure_execute`: no maximum time, and it logs the output.
        # Standard input is empty, and the tool is in its own process group: it cannot read the terminal.
        # @param command [Array<String>] Program and arguments
        # @return [Array(String, String, Process::Status)] stdout and stderr (bytes), status
        def capture(command)
          deadline = monotonic_time + @timeout
          pipes = Array.new(2) { IO.pipe(binmode: true) }
          pid = start(command, pipes.map(&:last))
          waiter = ::Process.detach(pid)
          pipes.map(&:last).each(&:close)
          readers = pipes.map { |reader, _| Thread.new { reader.read }.tap { |thread| thread.report_on_exception = false } }
          # The output ends when all the processes that write it have ended
          finished = [waiter, *readers].all? { |thread| thread.join([deadline - monotonic_time, 0].max) }
          raise Error, "#{program_name}: stopped, not finished in #{@timeout} seconds" unless finished
          [*readers.map(&:value), waiter.value]
        ensure
          kill_tree(pid, [waiter, *readers]) unless waiter.nil? || finished
          readers&.each(&:kill)
          pipes&.flatten&.each(&:close)
        end

        # @param command [Array<String>] Program and arguments
        # @param outputs [Array<IO>]     stdout and stderr of the tool
        # @return [Integer] Process identifier
        def start(command, outputs)
          group = windows? ? {} : {pgroup: true}
          Environment.secure_execute(*command, mode: :background, in: File::NULL, out: outputs.first, err: outputs.last, **group)
        rescue Errno::ENOENT
          raise Error, "program not found: #{@program}"
        rescue SystemCallError => e
          raise Error, "program not executed: #{e.message}"
        end

        # Kill the tool and the processes that it started, also if only these still run
        # @param pid     [Integer]       Process of the tool
        # @param threads [Array<Thread>] Threads that end with these processes
        def kill_tree(pid, threads)
          if windows?
            taskkill = File.join(ENV.fetch('SystemRoot', 'C:/Windows'), 'System32', 'taskkill.exe')
            Environment.secure_execute(taskkill, '/PID', pid, '/T', '/F', mode: :capture, exception: false)
          else
            ::Process.kill(:KILL, -pid)
          end
        rescue SystemCallError => e
          # Ended meanwhile (macOS: `EPERM` if ended but not waited yet)
          Log.log.debug { "kill #{program_name}: #{e.message}" }
        ensure
          deadline = monotonic_time + KILL_DELAY
          threads.compact.each { |thread| thread.join([deadline - monotonic_time, 0].max) }
        end

        def monotonic_time = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
      end
    end
  end
end
