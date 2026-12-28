# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative '../../secret/hider'
require_relative '../runner'
require_relative '../process_settings'
require_relative '../error'
require_relative 'secrets'
require_relative '../../schema/reader'
require_relative '../../schema/registry'
require_relative '../../rainbow'
require_relative '../plugins/mcp'
require 'json'
require 'monitor'
require 'stringio'
unless defined?(MCP::Tool)
  begin
    require 'mcp'
  rescue LoadError => e
    raise Aspera::Cli::Error, "The 'mcp' gem is required (and 'rack' for transport http). Install with: gem install mcp rack (#{e.message})"
  end
end

module Aspera
  module Cli
    module Mcp
      # MCP Tool: executes an ascli command in-process.
      class Tool < MCP::Tool
        # Default maximum byte size of the JSON text content returned for list results.
        # Items are appended whole until the limit is reached; the full list is always
        # available in structuredContent.
        DEFAULT_MAX_TEXT_BYTES = 100_000
        # Default extra arguments automatically prepended to every ascli call.
        # Keeps the AI from having to remember mandatory flags on every invocation.
        DEFAULT_EXTRA_ARGS = ['--ui.interactive=no', '--transfer.asynchronous=true'].freeze
        # Commands run one at a time, as they share the settings of the process, which each command sets back when it ends (see ProcessSettings).
        # Reentrant: a command that reaches `execute` in the same thread does not wait for itself.
        # A command waiting for the user to enter a secret (`@secret:`, up to `WebSecret::TTL`) keeps the others waiting: the page of the secret is served by another thread, not by a command.
        EXECUTE_LOCK = Monitor.new
        private_constant :EXECUTE_LOCK

        # Standard streams of a command, as it is executed in the process of the server: the ones of the server are not for the command
        # (with transport `stdio`, they are the stream of the protocol).
        module Streams
          # Standard output of a command: what it prints is in its response.
          # It is also displayed at once on the standard error, for the operator: e.g. the URL to open for a login, while the command waits for it.
          class Output < StringIO
            # @param values [Array<Object>] Values to write
            # @return [Integer] Number of bytes written
            def write(*values)
              $stderr.write(Secret::Hider.instance.hide_secrets_in_string(values.join.scrub, all: true))
              super
            end
          end
          private_constant :Output

          class << self
            # Execute the block with its own standard streams: the output is kept, there is no input (nobody to answer, e.g. option `ui.interactive`)
            # @return [Array(Object, String)] Value of the block, and the text printed, without colors
            def capture
              server_input = $stdin
              server_output = $stdout
              $stdin = StringIO.new
              $stdout = output = Output.new(+'')
              value = yield
              [value, Rainbow.uncolor(output.string.scrub).chomp]
            ensure
              $stdin = server_input
              $stdout = server_output
            end
          end
        end

        # Errors that are not a `StandardError`: they end the command, not the server.
        # E.g. `LoadError` of an optional gem, `NotImplementedError` of a method of a plugin
        FATAL_ERRORS = [ScriptError, NoMemoryError, SecurityError, SystemStackError].freeze
        private_constant :Streams, :FATAL_ERRORS

        tool_name 'execute_ascli_command'

        description <<~DESC.strip
          Execute any ascli (Aspera CLI) command in-process and return its result.

          #{Plugins::Mcp::COMMAND_DISPLAY_INSTRUCTIONS}

          SYNTAX
            args is a JSON array of strings mirroring the CLI command line.
            Element 0 : plugin name (aoc, faspex5, node, server, config, …).
            Elements 1+: sub-commands, positional arguments, and --option=value flags in any order.
            Structured values use an extended-value prefix on the relevant element:
              "@json:{...}"   — inline JSON object or array (preferred: no shell quoting)
              "@preset:name"  — expand a saved preset
              "@base64:..."   — base64-encoded value
              "@val:..."      — literal string (no further decoding)
              "@secret:name"  — secret entered by the user on a web page, never visible to you:
                                use it for a secret the user did not give, e.g. "--password=@secret:password"
            Note: @stdin: is disabled; @ruby:, @file:, @uri:, @env:, @zlib: depend on the security level of the server.
            A secret (from @secret:, @vault:, @preset:) must be the whole value: no other prefix before it, not in @extend:.

          AUTOMATIC FLAGS
            The server prepends extra_args to every call (default: #{DEFAULT_EXTRA_ARGS.join(' ')}).
            Do NOT repeat them. To override one, include it in args: later values take precedence.
            Commands never prompt: if credentials are missing, an error is returned; report it and stop.

          DISCOVERY — never guess command or field names from training data
            Step 1 — commands of a plugin, with syntax:
              ["config", "commands", "<plugin>"]
              Returns { syntax, description } for every command of that plugin.
              Notation: <arg> mandatory, [<arg>] optional, <a|b> enum, <arg...> variadic, <arg:Hash> typed.
              A line ending with <command...> and "(see: <plugin> <path>)" provides the commands of that path:
              list them with ["config", "commands", "<plugin>", "<command>", ...] (command words only).
              Omit <plugin> to list the commands of all plugins (large).
            Step 2 — schema of a Hash argument (shown <name:Hash>), MANDATORY before calling such a command:
              ["<plugin>", "<cmd>", ..., "help"]
              Put the literal "help" in place of the Hash argument. Returns field names, types,
              required flags and descriptions. Never infer fields from server error messages.
            Step 2b — filter parameters of a list command:
              ["<plugin>", "<cmd>", ..., "--query=help"]
            Step 3 — all --flags of a plugin, with allowed values:
              ["config", "options", "<plugin>"]
            Documentation:
              ["config", "documentation", "toc"]              → { level, title, anchor } per heading
              ["config", "documentation", "local", "<anchor>"] → one README section
            Presets (saved credentials):
              ["config", "preset", "overview"]

          RESULT FORMAT
            Structured data is always in structuredContent (a JSON object; lists are under "items").
            For lists, text content is limited to #{DEFAULT_MAX_TEXT_BYTES} bytes (whole items only);
            when truncated, a WARNING line gives the real total. Read structuredContent.items for
            the full dataset — never report counts or search results from a truncated text block.

          FILE LIST FOR TRANSFERS
            For all transfers (upload, download, package send, …), append source paths at the
            end of args — no --sources flag needed.

          EXAMPLES
            ["config", "commands", "aoc"]
            ["aoc", "admin", "user", "create", "help"]
            ["config", "options", "aoc"]
            ["config", "documentation", "local", "leveraging-ai-assistance"]
            ["aoc", "--preset=myaoc", "packages", "list"]
            ["aoc", "--preset=myaoc", "admin", "user", "create", '@json:{"email":"a@b.com","name":"Alice"}']
            ["aoc", "--preset=myaoc", "packages", "send",
             '@json:{"name":"pkg","recipients":["user@example.com"]}', "/local/a.txt", "/local/b.txt"]
            ["server", "--preset=myserver", "upload", "--to-folder=/uploads", "/local/a.txt"]
            ["server", "browse", "/", "--url=ssh://host:33001", "--username=user", "--password=<PASSWORD>"]
        DESC

        input_schema(
          properties: {
            args: {
              type:        'array',
              items:       {type: 'string'},
              minItems:    1,
              description: 'ascli arguments: first element is the plugin name, followed by action and --option=value flags'
            }
          },
          required: ['args']
        )

        class << self
          attr_accessor :max_text_bytes, :extra_args
          # @return [WebSecret, nil] Secret pages for extended value `@secret:`
          attr_accessor :web_secret
          # @return [String, nil] Main folder of the server: the commands of the client run in it, whatever the client gives
          attr_accessor :main_folder
          # @return [String, nil] Configuration file (presets) of the server, `nil`: none: the commands of the client use it, whatever the client gives
          attr_accessor :config_file
          # @return [Hash, nil] Option `vault` of the server (stores of `@vault:`): the commands of the client use it, whatever the client gives
          attr_accessor :vault
          # @return [String, nil] Option `vault_password` of the server: the commands of the client use it, whatever the client gives
          attr_accessor :vault_password

          # Executes the command.
          # If it needs a secret (`@secret:`), returns an `input_required` result: the client opens the page where the user
          # enters the secret, then calls the tool again, and the command is executed again with the secret.
          def call(args:, server_context: nil)
            secret_call = Secrets::Call.new(web_secret, server_context)
            prompt = catch(Secrets::THROW_TAG) do
              response = Secrets.with_call(secret_call) { execute(args) }
              secret_call.finish
              return response
            end
            return secret_call.input_required(prompt) if secret_call.url_elicitation?
            secret_call.finish
            MCP::Tool::Response.new([{type: 'text', text: "Extended value @secret:#{prompt} requires an MCP client supporting URL mode elicitation"}], error: true)
          end

          # Executes the command in-process, in the process of the server that executes the commands of all its clients, one at a time (see EXECUTE_LOCK):
          # the options of the command apply to this command only, the settings of the process are the ones of the server after it, also if it fails (see ProcessSettings).
          # @param args [Array<String>] Arguments of the command
          # @return [MCP::Tool::Response]
          def execute(args)
            EXECUTE_LOCK.synchronize do
              ProcessSettings.preserve do
                response, printed = Streams.capture { run_command(args) }
                response = with_printed(response, printed) unless printed.empty?
                # Before the settings are set back: the secret values declared by the command are for its response
                without_secrets(response)
              end
            end
          end

          # Secret values (e.g. entered by the user, tokens) never reach the client, even if displayed by the command,
          # also short ones in a text (e.g. a short password in an error message)
          # @param response [MCP::Tool::Response] Response of a command
          # @return [MCP::Tool::Response] The response with secrets hidden
          def without_secrets(response)
            hider = Secret::Hider.instance
            MCP::Tool::Response.new(
              hider.hidden_copy(response.content, short_in_text: true),
              structured_content: hider.hidden_copy(response.structured_content, short_in_text: true),
              error:              response.error?
            )
          end

          # @param response [MCP::Tool::Response] Response of a command
          # @param printed  [String]              What the command printed
          # @return [MCP::Tool::Response] The response with this text, after its own content
          def with_printed(response, printed)
            text = Secret::Hider.instance.hide_secrets_in_string(printed, all: true)
            content = response.content.reject { |block| block[:text].eql?('') }
            MCP::Tool::Response.new([*content, {type: 'text', text: text}], structured_content: response.structured_content, error: response.error?)
          end

          # Executes the command in-process
          # Unsafe extended values are restricted when evaluated, see Security
          # @param args [Array<String>] Arguments of the command
          # @return [MCP::Tool::Response]
          def run_command(args)
            effective_args = Array(extra_args || DEFAULT_EXTRA_ARGS) + args
            Log.dump(:mcp_execute, effective_args)
            runner_response(Runner.new(effective_args, main_folder: main_folder, config_file: config_file, vault: vault, vault_password: vault_password))
          rescue Cli::SchemaRequest => e
            schema_path = e.path
            if schema_path.nil?
              MCP::Tool::Response.new([{type: 'text', text: "#{e.class}: #{e.message} (no schema available)"}], error: true)
            else
              rows = schema_to_rows(Schema::Registry.instance.reader(schema_path))
              structured = {items: rows}
              MCP::Tool::Response.new([{type: 'text', text: JSON.generate(rows)}], structured_content: structured)
            end
          rescue SystemExit => e
            # Status 0: the result is what the command printed, e.g. option `version`
            MCP::Tool::Response.new([{type: 'text', text: e.status.zero? ? '' : "exited with status #{e.status}"}], error: !e.status.zero?)
          rescue StandardError, *FATAL_ERRORS => e
            MCP::Tool::Response.new([{type: 'text', text: Secret::Hider.instance.hide_secrets_in_string("#{e.class}: #{dedupe_lines(e.message)}", all: true)}], error: true)
          end

          # @param runner [Runner] Runner of the command
          # @return [MCP::Tool::Response] Result of the command
          def runner_response(runner)
            result = runner.run_with_result
            # The command of a poll is executed when the result is displayed, on the command line only
            raise Cli::BadArgument, 'Option poll: not available in MCP server mode, call the tool again instead' if result.is_a?(Result::Poll)
            # Secrets never reach the AI client, whatever the output format requested in args.
            # As on the command line, `--out.query` applies to the data of an object or list, after secrets are removed
            result = runner.context.formatter.prepare(result) unless result.nil?
            response =
              case result
              when Result::Nothing, Result::Empty, NilClass
                MCP::Tool::Response.new([{type: 'text', text: ''}])
              when Result::SingleObject, Result::ObjectList, Result::ValueList
                # Options `--out.select` and `--out.fields`, as on the command line with format `json` (both text and structuredContent)
                data_response(runner.context.formatter.filter_on_fields(result.data))
              else
                text_response(result.data)
              end
            # As on the command line: an error, though the command was executed
            unused = runner.unused_errors
            unused.empty? ? response : unused_response(response, unused)
          ensure
            # The server goes on: the file of `--out.file` is not left open. If it cannot be written (e.g. disk full), it is an error of the command.
            runner.context.formatter&.close_output_file
          end

          # @param response [MCP::Tool::Response] Response of a command that was executed
          # @param unused   [Array<String>]       Errors: arguments and options that it did not use
          # @return [MCP::Tool::Response] Error with the result: the client knows what was done, and that a part of its request was not
          def unused_response(response, unused)
            text = "#{BadArgument}: #{unused.join(', ')}. The command was executed without them, its result:"
            text = Secret::Hider.instance.hide_secrets_in_string(text, all: true)
            MCP::Tool::Response.new([{type: 'text', text: text}, *response.content], structured_content: response.structured_content, error: true)
          end

          # @param data [Object] Data of a result, filtered: a scalar if a single field of an object is selected
          # @return [MCP::Tool::Response] Data in text and structuredContent. Text is truncated for a list
          def data_response(data)
            case data
            when Hash
              MCP::Tool::Response.new([{type: 'text', text: JSON.generate(data)}], structured_content: data)
            when Array
              truncated_items = truncate_items_by_bytes(data, max_text_bytes || DEFAULT_MAX_TEXT_BYTES)
              content = [{type: 'text', text: JSON.generate(truncated_items.size < data.size ? truncated_items : data)}]
              content.push({type: 'text', text: "WARNING: result truncated to #{truncated_items.size} of #{data.size} items. Full dataset available in structuredContent."}) if truncated_items.size < data.size
              # MCP spec requires structuredContent to be a JSON object (not an array).
              MCP::Tool::Response.new(content, structured_content: {items: data})
            else
              text_response(data)
            end
          end

          # @param data [Object] Data of a result, displayed as text
          # @return [MCP::Tool::Response]
          def text_response(data)
            MCP::Tool::Response.new([{type: 'text', text: Secret::Hider.instance.hide_secrets_in_string(data.to_s, all: true)}])
          end

          # Delegate to Schema::Reader#to_rows — semantic fields, no ANSI, MCP/JSON-ready.
          def schema_to_rows(reader)
            reader.to_rows
          end

          # Collapse consecutive duplicate lines in a multi-line message.
          # Each run of identical lines is replaced by one line + "(×N)" suffix when N > 1.
          def dedupe_lines(msg)
            return msg unless msg.include?("\n")
            msg.split("\n").chunk_while { |a, b| a == b }.map do |group|
              group.size > 1 ? "#{group.first} (x#{group.size})" : group.first
            end.join("\n")
          end

          # Returns the largest prefix of `items` whose JSON serialization fits within `max_bytes`.
          # Items are appended whole — no item is ever split mid-JSON.
          def truncate_items_by_bytes(items, max_bytes)
            buf = +''
            items.each_with_index do |item, i|
              fragment = (i.zero? ? '[' : ',') + JSON.generate(item)
              break if buf.bytesize + fragment.bytesize + 1 > max_bytes # +1 for closing ']'
              buf << fragment
            end
            buf.empty? ? [] : JSON.parse("#{buf}]")
          end
        end
      end
    end
  end
end
