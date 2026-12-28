# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/cli/process_settings'
require_relative 'process_settings_rows'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(ProcessSettings) do
      # An example that changes a setting does not leave it to the next one
      around do |example|
        saved = described_class.capture
        example.run
      ensure
        described_class.restore(saved)
      end

      # Options of the example run: no configuration file, no plugin folder
      def run_command(argv)
        Dir.mktmpdir { |home| Runner.new(argv, main_folder: home, config_file: nil).run_with_result }
      end

      # @return [Array<String>] Names of the settings that changed since `before`
      def changed_since(before) = described_class.capture.reject { |name, value| before[name] == value }.keys

      describe '.preserve' do
        it 'sets back what the block changed, and returns its value' do
          before = described_class.capture
          log = Log.instance
          level = (Log::LEVELS - [log.level]).last
          result = described_class.preserve do
            log.level = level
            Rest::Parameters.instance.retry_max += 1
            :value
          end
          expect(result).to(eq(:value))
          expect(described_class.capture).to(eq(before))
        end

        it 'sets back what the block changed when it fails' do
          before = described_class.capture
          expect do
            described_class.preserve do
              Rest::Parameters.instance.retry_max += 1
              raise(Cli::Error, 'failure')
            end
          end.to(raise_error(Cli::Error, 'failure'))
          expect(described_class.capture).to(eq(before))
        end

        it 'does not create a logger when its type did not change, nor wraps its formatter again' do
          logger = Log.log
          formatter = logger.formatter
          described_class.preserve { Log.instance.level = (Log::LEVELS - [Log.instance.level]).last }
          described_class.preserve { Log.instance.formatter = 'caller' }
          described_class.preserve { nil }
          expect(Log.log).to(equal(logger))
          expect(Log.log.formatter).to(equal(formatter))
        end

        it 'puts back the type, the level and the formatter of the logger' do
          log = Log.instance
          logger = Log.log
          type = log.logger_type
          level = log.level
          formatter = logger.formatter
          described_class.preserve do
            log.logger_type = :stdout
            log.level = :trace2
            log.formatter = 'caller'
          end
          expect([log.logger_type, log.level]).to(eq([type, level]))
          expect(Log.log.formatter).to(equal(formatter))
        end

        it 'keeps the secret values declared hidden in logs, not in results' do
          hider = Secret::Hider.instance
          server, client, short = Array.new(3) { SecureRandom.alphanumeric(12) }
          short = short[0, 5]
          hider.add_secret_values(server)
          described_class.preserve do
            hider.add_secret_values(client, short)
            expect(hider.hidden_copy([server, client, short])).to(all(eq(hider.hidden_marker)))
          end
          expect(hider.hidden_copy([server, client, short])).to(eq([hider.hidden_marker, client, short]))
          expect(hider.hide_secrets_in_string("a #{client} b")).to(eq("a #{client} b"))
          expect(hider.hidden_copy([server, client, short], log: true)).to(all(eq(hider.hidden_marker)))
          expect(hider.log_formatter(->(*, message) { message }).call('INFO', nil, nil, "a #{client} b")).to(eq("a #{hider.hidden_marker} b"))
        end

        it 'hides again a value declared again' do
          hider = Secret::Hider.instance
          secret = SecureRandom.alphanumeric(12)
          2.times do
            described_class.preserve do
              hider.add_secret_values(secret)
              expect(hider.hidden_copy(secret)).to(eq(hider.hidden_marker))
            end
            expect(hider.hidden_copy(secret)).to(eq(secret))
          end
        end

        it 'keeps the temporary files created, which are deleted by their manager' do
          Dir.mktmpdir do |folder|
            path = described_class.preserve { TempFileManager.instance.new_file_path_in_folder(folder) }
            expect(File.file?(path)).to(be(true))
            TempFileManager.instance.cleanup
            expect(File.file?(path)).to(be(false))
          end
        end

        it 'keeps the extended values disabled' do
          handler = :spec_process_settings
          ExtendedValue.instance.on(handler) { |value| value }
          described_class.preserve { ExtendedValue.instance.disable(handler, 'in the spec') }
          expect { ExtendedValue.instance.evaluate("@#{handler}:x", context: 'spec') }.to(raise_error(BadArgument, /disabled in the spec/))
        ensure
          ExtendedValue.instance.instance_variable_get(:@handlers).delete(handler)
          ExtendedValue.instance.send(:update_regex)
        end
      end

      describe '.add' do
        # Settings of a bundle loaded during the execution of a command: its own registry, the one of the gem is not changed
        let(:registry) { Class.new(described_class) }
        let(:holder) { Struct.new(:value).new('server') }

        before { registry.add('Spec.value', read: -> { holder.value }, write: ->(value) { holder.value = value }) }

        it 'restores a setting added after the capture to its value when it was added' do
          other = Class.new(described_class)
          saved = other.capture
          other.add('Spec.value', read: -> { holder.value }, write: ->(value) { holder.value = value })
          holder.value = 'client'
          other.restore(saved)
          expect(holder.value).to(eq('server'))
        end

        it 'restores a setting present at the capture to the value captured' do
          holder.value = 'operator'
          registry.preserve { holder.value = 'client' }
          expect(holder.value).to(eq('operator'))
        end

        it 'ignores a name added twice' do
          registry.add('Spec.value', read: -> { 'other' }, write: ->(_) {})
          expect(registry.settings.count { |setting| setting.name.eql?('Spec.value') }).to(eq(1))
          expect(registry.capture['Spec.value']).to(eq('server'))
        end

        it 'has settings of the bundle node, with the names used by the specs' do
          expect(described_class.settings.map(&:name)).to(include('Node::Api.api_options', 'Node::Api.dynamic_key'))
        end
      end

      describe 'options that change a setting of the process' do
        rows = ProcessSettingsRows.rows
        rows.each_index do |index|
          row = rows[index]
          it "#{row.setting} is changed by option #{row.option} (#{index})" do
            current = ProcessSettingsRows.rows[index]
            before = described_class.capture
            run_command(ProcessSettingsRows.argv(current))
            expect(changed_since(before)).to(include(current.setting))
          end
        end

        it 'has a row for each setting, and only restored options' do
          rows = ProcessSettingsRows.rows
          expect(described_class.settings.map(&:name) - rows.map(&:setting)).to(be_empty, 'a setting that no option changes: remove it, or add the row of its option')
          expect(rows.map(&:setting) - described_class.settings.map(&:name)).to(be_empty)
          expect(rows.map(&:option).uniq.sort).to(eq(ProcessSettingsRows::RESTORED_OPTIONS.sort))
        end
      end

      # An option with an `on_set` callback that writes a setting of the process that is not restored: the next commands of the process (MCP server) get it
      describe 'options with an on_set callback' do
        # @return [Hash{Symbol => Option::Value, Option}] Options with an `on_set` callback: declared by the engine and the plugins of a run (the parser), and options of the plugins
        #   that are bound to an object (not to the plugin instance, i.e. not a `Symbol` nor a `Proc`: e.g. a method of a singleton, declared by a plugin not loaded in the run)
        def options_with_on_set
          Dir.mktmpdir do |home|
            runner = Runner.new(%w[config echo x --plugin.folder=@json:[] --version-check-days=0], main_folder: home, config_file: nil)
            runner.run_with_result
            all = runner.context.options.declared_options.select { |_, option| option.on_set }
            factory = Plugins::Factory.instance
            builtin = factory.plugin_list.select { |name| factory.source_of(factory.registry[name]).eql?(Plugins::Factory::SOURCE_BUILTIN) }
            builtin.each do |name|
              factory.plugin_class(name).option_sources.each_key do |source|
                source.option_specs.each_value do |spec|
                  next if spec.on_set.nil? || spec.on_set.is_a?(Symbol) || spec.on_set.is_a?(Proc)
                  all[spec.name] ||= spec
                end
              end
            end
            all
          end
        end

        let(:classified) { ProcessSettingsRows::RESTORED_OPTIONS + ProcessSettingsRows::NOT_RESTORED_OPTIONS.values.flatten }

        it 'are all classified: restored (with a row of the setting it changes), or not restored for a reason' do
          names = options_with_on_set.keys
          expect(names - classified).to(be_empty, <<~MESSAGE)
            option(s) with an on_set callback not classified: #{(names - classified).join(', ')}
            If it writes a setting of the process (singleton, class, global variable): add the setting to ProcessSettings (framework_settings, or add from the code of the bundle)
            and a row to spec/process_settings_rows.rb (RESTORED_OPTIONS, ROWS); else add it to NOT_RESTORED_OPTIONS with its reason.
          MESSAGE
          expect(classified - names).to(be_empty, 'option(s) classified that have no on_set callback any more')
        end

        it 'bound to a singleton or a module are never classified as object of the run' do
          options = options_with_on_set
          ProcessSettingsRows::NOT_RESTORED_OPTIONS[:run].each do |name|
            callback = options[name].on_set
            next unless callback.is_a?(Method)
            receiver = callback.receiver
            expect(receiver.is_a?(Module) || receiver.class.include?(Singleton)).to(be(false), "#{name}: on_set is a method of #{receiver.class}, a state of the process")
          end
        end

        it 'not restored at levels medium and high are available at level low only' do
          options = options_with_on_set
          ProcessSettingsRows::NOT_RESTORED_OPTIONS[:low].each do |name|
            expect(options[name].security).to(eq(:low), "option #{name} writes a state of the process: it shall be security: :low")
          end
        end

        it 'of the security level are set again by the server only (the level is locked)' do
          options = options_with_on_set
          ProcessSettingsRows::NOT_RESTORED_OPTIONS[:locked].each do |name|
            expect(options[name].on_set.receiver).to(be(Security.instance))
          end
        end
      end
    end
  end
end
