# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/runner'
require 'open3'
require 'rbconfig'

module Aspera
  module Cli
    RSpec.describe(Runner) do
      describe '#schema_help_lines' do
        # Fixed rendering, whatever the terminal running the tests: no colors, ASCII borders, no wrapping
        around do |example|
          colors = Rainbow.enabled
          Rainbow.enabled = false
          example.run
        ensure
          Rainbow.enabled = colors
        end

        before do
          allow(Environment).to(receive_messages(terminal_supports_unicode?: false, terminal_columns: nil))
        end

        it 'renders the properties of a Hash argument schema' do
          argument = Argument.new(
            name: :mcp_options,
            type: [Hash],
            schema: 'opts:components.schemas.McpServerOptions'
          )

          lines = Runner.new([]).send(:schema_help_lines, argument)

          output = lines.join("\n")
          expect(output).to(include('| transport '))
          expect(output).to(include('Allowed values: '))
          expect(output).to(include('stdio'))
        end

        it 'renders the title of variants, prefixed by the discriminant value' do
          argument = Argument.new(
            name: :action,
            type: [Hash],
            schema: Schema::Registry.req_body('automation', 'actions.post')
          )

          output = Runner.new([]).send(:schema_help_lines, argument).join("\n")
          expect(output).to(include('| transfer: Creates a new action to send a file or folder '))
          expect(output).to(include('| api: Creates a new action that calls an API '))
          expect(output).not_to(include('&nbsp;'))
        end
      end

      describe '#schema_documentation' do
        it 'documents required fields, agents and ascp options of the transfer spec' do
          rows = Runner.new([]).send(:schema_documentation, Schema::Registry::TRANSFER_SPEC).rows
          direction = rows.find { |row| row['name'].eql?('direction') }
          expect(direction['description']).to(include('Required.'))
          expect(direction['description'].last).to(include('--mode'))
          expect(rows.map { |row| row['name'] }).not_to(include('fasp_url'))
        end
      end

      describe '#plugin_location' do
        before do
          allow(Plugins::Factory.instance).to(receive(:lookup_folders).and_return(['/plugins', '/gem/lib/aspera/cli/plugins']))
        end

        def error_at(*backtrace) = StandardError.new('boom').tap { |e| e.set_backtrace(backtrace) }

        it 'gives the first line of the backtrace in a plugin folder' do
          error = error_at('/gem/lib/aspera/rest/client.rb:10:in call', '/plugins/my_plugin.rb:12:in action_list', '/gem/lib/aspera/cli/plugins/base.rb:500:in invoke_action')
          expect(Runner.new([]).send(:plugin_location, error)).to(eq('/plugins/my_plugin.rb:12:in action_list'))
        end

        it 'gives nil if no line in a plugin folder, or no backtrace' do
          expect(Runner.new([]).send(:plugin_location, error_at('/gem/lib/aspera/rest/client.rb:10:in call', '/plugins_other/x.rb:1:in y'))).to(be_nil)
          expect(Runner.new([]).send(:plugin_location, StandardError.new('boom'))).to(be_nil)
        end
      end

      describe '#option_ui=' do
        let(:runner) { Runner.new([]) }
        let(:environment) { Environment.instance }

        around do |example|
          saved = [environment.url_method, environment.browser_command, environment.web_auth, environment.hidden_silent]
          example.run
        ensure
          environment.url_method, environment.browser_command, environment.web_auth, environment.hidden_silent = saved
        end

        it 'sets web_auth' do
          runner.send(:option_ui=, {web_auth: 'paste'})
          expect(environment.web_auth).to(eq(:paste))
          runner.send(:option_ui=, {web_auth: 'port'})
          expect(environment.web_auth).to(eq(:port))
        end

        it 'rejects an unknown web_auth' do
          expect { runner.send(:option_ui=, {web_auth: 'bad'}) }.to(raise_error(BadArgument))
        end

        it 'sets hidden_silent' do
          runner.send(:option_ui=, {hidden_silent: true})
          expect(environment.hidden_silent).to(be(true))
          runner.send(:option_ui=, {hidden_silent: 'no'})
          expect(environment.hidden_silent).to(be(false))
          runner.send(:option_ui=, {hidden_silent: 'yes'})
          expect(environment.hidden_silent).to(be(true))
          expect { runner.send(:option_ui=, {hidden_silent: 'bad'}) }.to(raise_error(BadArgument))
        end

        {
          'text'      => :text,
          'terminal'  => :text,
          'graphical' => :graphical,
          'browser'   => :graphical
        }.each do |mode, method|
          it "maps mode #{mode} to #{method}" do
            runner.send(:option_ui=, {mode: mode})
            expect(environment.url_method).to(eq(method))
          end
        end

        it 'maps mode auto to the default mode' do
          runner.send(:option_ui=, {mode: 'auto'})
          expect(environment.url_method).to(eq(environment.default_gui_mode))
        end

        it 'sets the browser command' do
          runner.send(:option_ui=, {command: ['my_browser', '--flag']})
          expect(environment.browser_command).to(eq(['my_browser', '--flag']))
        end

        it 'clears the browser command with an empty array' do
          runner.send(:option_ui=, {command: ['x']})
          runner.send(:option_ui=, {command: []})
          expect(environment.browser_command).to(be_nil)
        end

        it 'rejects an unknown mode' do
          expect { runner.send(:option_ui=, {mode: 'bad'}) }.to(raise_error(BadArgument))
        end

        it 'rejects an unknown sub-option' do
          expect { runner.send(:option_ui=, {other: 'x'}) }.to(raise_error(BadArgument))
        end
      end

      describe '#option_temp=' do
        let(:runner) { Runner.new([]) }
        let(:manager) { TempFileManager.instance }

        around do |example|
          saved = [manager.global_temp, manager.cleanup_on_exit, manager.expiry_sec]
          example.run
        ensure
          manager.global_temp, manager.cleanup_on_exit, manager.expiry_sec = saved
        end

        it 'sets the folder' do
          runner.send(:option_temp=, {'folder' => '/tmp/x'})
          expect(manager.global_temp).to(eq('/tmp/x'))
        end

        it 'sets clean' do
          runner.send(:option_temp=, {'clean' => false})
          expect(manager.cleanup_on_exit).to(be(false))
        end

        {
          '30d'    => 2_592_000,
          '1h 30m' => 5_400,
          3600     => 3600,
          0        => 0,
          false    => nil,
          nil      => nil
        }.each do |expiry, seconds|
          it "maps expiry #{expiry.inspect} to #{seconds.inspect}" do
            runner.send(:option_temp=, {'expiry' => expiry})
            expect(manager.expiry_sec).to(eq(seconds))
          end
        end

        it 'rejects an invalid expiry' do
          expect { runner.send(:option_temp=, {'expiry' => '5x'}) }.to(raise_error(BadArgument, /Invalid duration/))
        end

        it 'rejects an unknown sub-option: refused before by the schema of the option' do
          expect { runner.send(:option_temp=, {other: 'x'}) }.to(raise_error(InternalError, /temp sub-option/))
          expect(Schema::Validator.instance.errors({'other' => 'x'}, Schema::Registry::TEMP_OPTIONS, partial: true)).not_to(be_empty)
        end
      end

      describe '#display_schema' do
        let(:runner) { Runner.new([]) }
        let(:formatter) { instance_double(Formatter, display_results: nil) }

        before { runner.context.formatter = formatter }

        it 'displays the documentation of the schema in 3 columns' do
          runner.send(:display_schema, 'opts:components.schemas.McpServerOptions')
          expect(formatter).to(have_received(:display_results).with(
            an_object_satisfying { |result| result.is_a?(Result::ObjectList) && result.fields.eql?(%w[name type description]) }
          ))
        end

        it 'warns and displays nothing without schema' do
          allow(Log.log).to(receive(:warn))
          runner.send(:display_schema, nil)
          expect(Log.log).to(have_received(:warn))
          expect(formatter).not_to(have_received(:display_results))
        end
      end

      describe 'configuration file and default presets' do
        around do |example|
          Dir.mktmpdir do |home|
            @home = home
            File.write(File.join(home, 'config.yaml'), {
              'config'  => {'version' => VERSION},
              'default' => {'config' => 'glob'},
              'glob'    => {'notify' => {'to' => 'glob@example.com'}}
            }.to_yaml)
            example.run
          end
        end

        # @return [Hash] Options of the command, with `--show-config`
        def options_of(*argv) = Runner.new([*argv, '--show-config'], main_folder: @home).run_with_result.data

        it 'loads the global default preset' do
          expect(options_of['notify']['to']).to(eq('glob@example.com'))
        end

        it 'does not load the global default preset with -N, unless loaded by its name' do
          expect(options_of('-N')['notify']).not_to(have_key('to'))
          expect(options_of('--no-default')['notify']).not_to(have_key('to'))
          expect(options_of('-N', '-P@preset:default.config')['notify']['to']).to(eq('glob@example.com'))
        end

        it 'uses the configuration file of option home by default' do
          expect(Runner.new(%w[config file], main_folder: @home).run_with_result.data).to(eq(File.join(@home, 'config.yaml')))
        end

        it 'has no configuration file with @none:, also when set by the program' do
          expect(options_of('--config-file=@none:')['notify']).not_to(have_key('to'))
          expect(Runner.new(%w[config file --config-file=@none:], main_folder: @home).run_with_result).to(be_a(Result::Null))
          expect(Runner.new(%w[config file], main_folder: @home, config_file: nil).run_with_result).to(be_a(Result::Null))
          expect { Runner.new(%w[config preset set p1 key val], main_folder: @home, config_file: nil).run_with_result }
            .to(raise_error(BadArgument, /No configuration file \(option config_file\): the configuration cannot be saved/))
        end
      end

      describe '#run: unprocessed values after an error' do
        # Error messages logged by a complete execution of the command line
        def logged_errors(*argv)
          messages = []
          allow(Log.log).to(receive(:error)) { |*args, &block| messages.push(block ? block.call : args.first) }
          Dir.mktmpdir do |home|
            # Home folder by env var: an option on command line may not be consumed yet when the error occurs
            stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
            expect { Runner.new(argv).run }.to(raise_error(SystemExit))
          end
          messages
        end

        %w[ascp-logs temp ui].each do |name|
          it "reports only the schema error for an unknown key of --#{name}" do
            messages = logged_errors('config', 'ascp', 'logs', 'summary', "--#{name}.foo=1")
            expect(messages.size).to(eq(1))
            expect(messages.first).to(include('is a disallowed additional property'))
          end
        end

        it 'does not change the message of an error on a normal option' do
          messages = logged_errors('config', 'ascp', 'logs', 'summary', '--format=foo')
          expect(messages.first).to(start_with('Argument: unknown value for format: foo'))
          expect(messages.size).to(eq(1))
        end

        it 'still reports unprocessed values without error' do
          expect(logged_errors('config', 'echo', '1', '2')).to(eq(['Argument: unprocessed values: ["2"]']))
        end

        it 'does not report the arguments of the command not executed with --show-config' do
          messages = []
          allow(Log.log).to(receive(:error)) { |*args, &block| messages.push(block ? block.call : args.first) }
          Dir.mktmpdir do |home|
            stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
            expect { Runner.new(%w[config echo 1 2 --show-config]).run }.to(output(/log_level/).to_stdout)
          end
          expect(messages).to(be_empty)
        end

        it 'still reports unknown options with --show-config' do
          expect(logged_errors('config', 'echo', '1', '--show-config', '--unknown-option=1')).to(eq(['Argument: unprocessed options: ["--unknown-option=1"]']))
        end
      end

      describe '#option_log=' do
        it 'sets the logger type and format' do
          allow(Log.instance).to(receive(:logger_type=))
          allow(Log.instance).to(receive(:formatter=))
          Runner.new([]).send(:option_log=, {'type' => 'stdout', 'format' => 'standard'})
          expect(Log.instance).to(have_received(:logger_type=).with(:stdout))
          expect(Log.instance).to(have_received(:formatter=).with('standard'))
        end
      end

      context 'with a temporary home folder' do
        let(:home) { Dir.mktmpdir }

        before do
          stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
          allow(Log.log).to(receive_messages(warn: nil, info: nil))
        end

        after { FileUtils.rm_rf(home) }

        describe '#run_with_result: help of a leaf command' do
          def help(*argv) = Runner.new(argv + ['-h']).run_with_result.data

          it 'shows the arguments with their description' do
            text = help('config', 'preset', 'get')
            expect(text).to(include('COMMAND: config preset get <name> <param_name>'))
            expect(text).to(match(/ARGUMENTS:\n +name +Preset name.*\n +param_name +Option name/))
          end

          it 'shows the schema of a Hash argument' do
            text = help('config', 'preset', 'lookup')
            expect(text).to(include('(schema shown below)'))
            expect(text).to(include('SCHEMA: criteria'))
          end

          it 'shows the file list of upload and download commands' do
            expect(help('node', 'upload', '--url=https://localhost')).to(include('[source_file]...  Source file(s) to upload'))
            expect(help('node', 'download', '--url=https://localhost')).to(include('[source_file]...  Remote path(s) to download'))
          end

          it 'lists plugins without command' do
            expect(Runner.new(['-h']).run_with_result.data).to(match(/PLUGINS\n.* node +/m))
            expect(Runner.new(['help']).run_with_result.data).to(match(/PLUGINS\n.* node +/m))
          end

          it 'shows an argument with several types' do
            expect(help('node', 'access_keys', 'do', 'self', 'find', '--url=https://localhost')).to(include('[filter]  File name filter'))
          end

          it 'gives a tip for list commands with a query schema' do
            expect(help('faspex5', 'admin', 'workgroups', 'list', '--url=https://localhost')).to(include('TIP: use --query=help'))
          end
        end

        describe '#run_with_result: @preset: and @vault: in options evaluated before the configuration is loaded' do
          before { File.write(File.join(home, 'config.yaml'), {'config' => {'version' => Cli::VERSION}, 'mine' => {'field' => 'a'}}.to_yaml) }

          def echo(*argv) = Runner.new(['config', 'echo', '@json:{"a":1}'] + argv).run_with_result

          ['--out.fields=@preset:mine.field', "--out.query=@extend:'@preset:mine.field@'", '--out.fields=@vault:label.password'].each do |option|
            it "refuses #{option}, not kept as text" do
              expect { echo(option) }.to(raise_error(BadArgument, /not supported for this option: it is evaluated before the configuration/))
            end
          end

          it 'evaluates them in the other options and in arguments, also after a refused command' do
            expect { echo('--out.fields=@preset:mine.field') }.to(raise_error(BadArgument))
            expect(Runner.new(['config', 'echo', '@preset:mine.field', '--secret=@preset:mine.field']).run_with_result.data).to(eq('a'))
          end
        end

        describe '#run_with_result: option lock' do
          let(:warnings) { [] }
          let(:lock_file) { File.join(home, 'ascli.lock') }

          before do
            allow(Log.log).to(receive(:warn)) { |*args, &block| warnings.push(block ? block.call : args.first) }
          end

          # @return [Integer] a local TCP port free at the time of the call
          def free_port
            server = TCPServer.new('127.0.0.1', 0)
            server.addr[1]
          ensure
            server&.close
          end

          # @return [Result, nil] result of the command `config echo hello` with the given options
          def echo(*argv) = Runner.new(['config', 'echo', 'hello', *argv]).run_with_result

          it 'does not execute the command if another instance holds the port' do
            server = TCPServer.new('127.0.0.1', 0)
            port = server.addr[1]
            ["--lock.port=#{port}", "--lock=#{port}", "--lock-port=#{port}"].each do |option|
              warnings.clear
              expect(echo(option)).to(be_nil, option)
              expect(warnings).to(include(/Another instance is already running/), option)
            end
            expect(warnings).to(include(/lock_port is deprecated/))
          ensure
            server&.close
          end

          it 'takes a plain value as the port' do
            port = free_port
            runner = Runner.new(['config', 'echo', 'hello', "--lock=#{port}"])
            expect(runner.run_with_result.data).to(eq('hello'))
            expect(runner.context.options.get_option(:lock)).to(eq({'port' => port}))
          end

          it 'does not execute the command if another instance holds the file' do
            File.open(lock_file, File::RDWR | File::CREAT) do |held|
              expect(held.flock(File::LOCK_EX | File::LOCK_NB)).to(be_truthy)
              expect(echo("--lock.file=#{lock_file}")).to(be_nil)
              expect(warnings).to(include(/Another instance is already running \(lock file: /))
              # Both are needed: the port is released when the file is not available
              port = free_port
              expect(echo("--lock.port=#{port}", "--lock.file=#{lock_file}")).to(be_nil)
              expect { TCPServer.new('127.0.0.1', port).close }.not_to(raise_error)
            end
          end

          it 'releases the locks at the end of the command, and keeps the file' do
            port = free_port
            expect(echo("--lock.port=#{port}", "--lock.file=#{lock_file}").data).to(eq('hello'))
            expect(File.exist?(lock_file)).to(be(true))
            File.open(lock_file, File::RDWR) { |file| expect(file.flock(File::LOCK_EX | File::LOCK_NB)).to(be_truthy) }
            expect { TCPServer.new('127.0.0.1', port).close }.not_to(raise_error)
            # A second command in the same process (e.g. `mcp server`) takes them again
            expect(echo("--lock.port=#{port}", "--lock.file=#{lock_file}").data).to(eq('hello'))
          end

          describe 'with option poll' do
            # Events in order: state of the lock between two runs, and deletion of temporary files
            let(:events) { [] }

            # @return [Boolean] `true` if the lock file is held
            def locked? = File.open(lock_file, File::RDWR) { |file| !file.flock(File::LOCK_EX | File::LOCK_NB) }

            # Execute `config echo` two times, as on the command line
            # @yield Called between the runs
            def poll_echo
              allow(TempFileManager.instance).to(receive(:cleanup)) { events.push(:cleanup) }
              # Not on an instance: the result is copied when it is displayed
              allow_any_instance_of(Result::Poll).to(receive(:pause)) do
                events.push(locked? ? :locked : :unlocked)
                yield if block_given?
              end
              Runner.new(['config', 'echo', 'hello', '--poll.max=2', '--poll.show=each', "--lock.file=#{lock_file}"]).run
            end

            it 'keeps the lock and the temporary files until the last run' do
              expect { expect { poll_echo }.to(output("hello\nhello\n").to_stdout) }.to(output(%r{poll: run 2/2}).to_stderr)
              expect(events).to(eq(%i[locked cleanup]))
              expect(locked?).to(be(false))
            end

            it 'releases the lock when interrupted' do
              allow(Log.log).to(receive(:error))
              expect do
                expect do
                  expect { poll_echo { raise Interrupt } }.to(raise_error(SystemExit) { |e| expect(e.status).to(eq(ExitCode::INTERRUPTED)) })
                end.to(output("hello\n").to_stdout)
              end.to(output(/poll: run/).to_stderr)
              expect(events).to(eq(%i[locked cleanup]))
              expect(locked?).to(be(false))
            end
          end

          it 'refuses an invalid port, and a lock file that cannot be created' do
            expect { echo('--lock=abc') }.to(raise_error(BadArgument, /not an integer/))
            expect { echo('--lock.port=0') }.to(raise_error(BadArgument, /less than/))
            expect { echo("--lock.file=#{File.join(home, 'missing', 'ascli.lock')}") }.to(raise_error(Cli::Error, /Option lock.file: No such file/))
          end
        end

        describe '#run: unknown options' do
          # Complete execution of the command line
          # @return [Array(String, Array<String>, Integer)] standard output, error messages logged, exit status (`0` without exit)
          def run_command(*argv)
            messages = []
            allow(Log.log).to(receive(:error)) { |*args, &block| messages.push(block ? block.call : args.first) }
            status = 0
            stdout = capture_stdout do
              Runner.new(argv).run
            rescue SystemExit => e
              status = e.status
            end
            [stdout, messages, status]
          end

          # @return [String] what the block writes on standard output (standard error is discarded)
          def capture_stdout
            previous = [$stdout, $stderr]
            $stdout = StringIO.new
            $stderr = StringIO.new
            yield
            $stdout.string
          ensure
            $stdout, $stderr = previous
          end

          before do
            # No network access: `transferd list` reads the locations of the SDK
            allow(Ascp::Installation.instance).to(receive(:sdk_locations).and_return([{'platform' => 'test', 'version' => '1.0', 'url' => 'https://example.com/sdk'}]))
          end

          it 'is not an error when another instance holds the lock' do
            server = TCPServer.new('127.0.0.1', 0)
            stdout, messages, status = run_command('config', 'echo', 'hello', "--lock.port=#{server.addr[1]}")
            expect([stdout, messages, status]).to(eq(['', [], 0]))
          ensure
            server&.close
          end

          # In another process: the file is deleted at the end of the process
          it 'leaves the PID file of the instance that holds the lock, and deletes only its own' do
            pid_file = File.join(home, 'pid')
            server = TCPServer.new('127.0.0.1', 0)
            root = File.expand_path('..', __dir__)
            command = [RbConfig.ruby, "-I#{root}/lib", File.join(root, 'bin', Info::CMD_NAME), 'config', 'echo', '--version-check-days=0', "--pid-file=#{pid_file}"]
            File.write(pid_file, '1')
            _, error, status = Open3.capture3({'ASCLI_HOME' => home}, *command, 'hello', "--lock.port=#{server.addr[1]}")
            expect([status.exitstatus, File.read(pid_file)]).to(eq([0, '1']), error)
            # During the command, its own PID; then the file is written by another process, or deleted
            {%q(@ruby:File.read(ENV['PID_FILE']).to_i.eql?(Process.pid).to_s) => false, %q(@ruby:File.write(ENV['PID_FILE'], '1').to_s) => true, %q(@ruby:File.delete(ENV['PID_FILE']).to_s) => false}.each do |value, left|
              output, error, status = Open3.capture3({'ASCLI_HOME' => home, 'PID_FILE' => pid_file}, *command, value)
              expect([status.exitstatus, File.exist?(pid_file)]).to(eq([0, left]), error)
              expect(output).to(eq("true\n")) if value.include?('eql?')
            end
          ensure
            server&.close
          end

          it 'refuses a mistyped option before the command is executed' do
            pid_file = File.join(home, 'pid')
            stdout, messages, status = run_command('config', 'echo', 'hello', "--pid-file=#{pid_file}", '--foo=bar')
            expect(stdout).to(be_empty)
            expect(messages).to(eq(['Argument: unprocessed options: ["--foo=bar"]']))
            expect(status).to(eq(ExitCode::USAGE))
            expect(File.exist?(pid_file)).to(be(false))
          end

          it 'refuses an option of a plugin that the command does not use before it is executed' do
            expect { Runner.new(%w[transferd list --to-foldr=/x]).run_with_result }.to(raise_error(UnknownOptions, 'unprocessed options: ["--to-foldr=/x"]'))
            expect { Runner.new(%w[transferd list --workspace=x]).run_with_result }.to(raise_error(UnknownOptions, 'unprocessed options: ["--workspace=x"]'))
            expect(Ascp::Installation.instance).not_to(have_received(:sdk_locations))
          end

          it 'accepts an option of the service transfer, and its abbreviation' do
            expect(run_command('config', 'echo', 'hello', '--to-folder=/x', '--src-ty=list')).to(eq(["hello\n", [], 0]))
          end

          it 'accepts an option declared during the command by a mounted plugin' do
            # `config transferd`: mount of plugin `transferd`, which declares option `url` when the command creates it
            expect(Runner.new(%w[config transferd list --url=127.0.0.1:1]).run_with_result).to(be_a(Result::ObjectList))
            expect(Ascp::Installation.instance).to(have_received(:sdk_locations))
          end

          it 'still reports after the command an option that the command could declare, but did not' do
            # Option of plugin aoc: a command of config creates any plugin (wizard)
            expect(run_command('config', 'echo', 'hello', '--workspace=x')).to(eq(["hello\n", ['Argument: unprocessed options: ["--workspace=x"]'], ExitCode::USAGE]))
          end

          it 'derives the options that a plugin may declare from its declarations: option sources, mounts and, for config, all plugins' do
            factory = Plugins::Factory.instance
            shares = factory.plugin_class(:shares)
            # Options of plugin node: declared when shares creates it, for the commands that it mounts (`shares files`)
            expect(shares.option_sources.each_key.flat_map { |source| source.option_specs.keys }).not_to(include(:root_id))
            expect(shares.declarable_option_names).to(include(:root_id))
            expect(factory.plugin_class(:server).declarable_option_names).not_to(include(:workspace))
            # `config wizard` creates the plugin detected
            expect(Plugins::Config.declarable_option_names).to(include(:workspace, :api_key))
          end

          it 'does not refuse an unknown option with help' do
            _, messages, status = run_command('transferd', 'list', '--foo=bar', '-h')
            expect(messages).to(be_empty)
            expect(status).to(eq(0))
          end
        end

        describe '#run' do
          it 'exits with code interrupted on Ctrl-C' do
            runner = Runner.new(%w[config echo hello])
            runner.context.formatter = instance_double(Formatter, display_message: nil, format_type: :table)
            allow(runner).to(receive(:run_with_result).and_raise(Interrupt))
            allow(Log.log).to(receive(:error))
            expect { runner.run }.to(raise_error(SystemExit) { |e| expect(e.status).to(eq(ExitCode::INTERRUPTED)) })
          end

          it 'displays the full exception in debug mode' do
            runner = Runner.new(%w[config echo hello])
            runner.context.formatter = instance_double(Formatter, display_message: nil, format_type: :table)
            allow(runner).to(receive(:run_with_result).and_raise(Cli::Error, 'failure'))
            allow(Log.log).to(receive_messages(error: nil, debug?: true))
            expect { expect { runner.run }.to(raise_error(SystemExit)) }.to(output(/failure/).to_stderr)
          end

          it 'hides the secrets of the full exception, also of its cause' do
            secret = SecureRandom.alphanumeric(16)
            Secret::Hider.instance.add_secret_values(secret)
            runner = Runner.new(%w[config echo hello])
            runner.context.formatter = instance_double(Formatter, display_message: nil, format_type: :table)
            allow(runner).to(receive(:run_with_result)) do
              raise "cause #{secret}"
            rescue RuntimeError
              raise Cli::Error, "failure #{secret}"
            end
            allow(Log.log).to(receive_messages(error: nil, debug?: true))
            expect { expect { runner.run }.to(raise_error(SystemExit)) }.to(output(satisfy { |text| text.include?('failure') && text.include?('cause') && !text.include?(secret) }).to_stderr)
          end
        end
      end

      describe 'free-form schema' do
        let(:schema) { 'orchestrator_opts:components.schemas.OrchestratorInitiateParameters' }

        it 'is displayed as its description' do
          runner = Runner.new([])
          formatter = instance_double(Formatter, display_message: nil)
          runner.context.formatter = formatter
          runner.send(:display_schema, schema)
          expect(formatter).to(have_received(:display_message).with(:data, String))
        end

        it 'is shown as its description in the help of an argument' do
          lines = Runner.new([]).send(:schema_help_lines, Argument.new(name: :params, type: [Hash], schema: schema))
          expect(lines.first).to(include('SCHEMA: params'))
        end
      end
    end
  end
end
