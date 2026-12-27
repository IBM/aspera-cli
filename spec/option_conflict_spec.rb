# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Options declared twice on the parser of a run (by the engine and a plugin, or by a plugin and a plugin of its mounts):
# accepted with the same definition, else the plugin cannot be loaded (`Base.option_conflict`, `Option#declare_on`).
# Plugins of a plugin folder are run with `ascli` in another process (a plugin folder added in this process would stay in the registry of the other specs).

require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/string_ext'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
using Aspera::StringExt

module Aspera
  module Cli
    RSpec.describe('Options declared twice in a run') do
      let(:parser) { Parser.new('test', []).tap { |p| p.declare(:count, description: 'Count', allowed: Integer, default: 1) } }

      # @return [Class] Plugin class with option `count` of this definition
      def plugin_with_count(**definition)
        Class.new(Plugins::Base).tap { |klass| klass.option(:count, description: 'Number of items', **definition) }
      end

      describe 'Plugins::Base.option_conflict' do
        it 'accepts the same definition, with another description' do
          expect(plugin_with_count(allowed: Integer, default: 1).option_conflict(parser)).to(be_nil)
        end

        it 'gives the differences with the option of the parser' do
          expect(plugin_with_count(allowed: Option::Type::STRING).option_conflict(parser))
            .to(eq('option --count declared by ascli and by ascli with different definitions: types Integer / String, default 1 / none'))
          expect(plugin_with_count(allowed: Integer, default: 2).option_conflict(parser)).to(match(%r{: default 1 / 2\z}))
        end

        it 'checks the plugins of the mounts, and so on' do
          mounted = plugin_with_count(allowed: Integer, default: 1)
          deeper = Class.new(Plugins::Base).tap { |klass| klass.command(:inner, description: 'Inner', mount: {plugin: mounted, instance: :inner}) }
          host = plugin_with_count(allowed: Integer, default: 3)
          host.command(:outer, description: 'Outer', mount: {plugin: deeper, instance: :outer})
          expect(host.option_conflict(Parser.new('test', []))).to(match(%r{\Aoption --count declared by .* with different definitions: default 3 / 1\z}))
          expect(deeper.option_conflict(parser)).to(be_nil)
        end
      end

      it 'has no conflict in the plugins of the gem, with the options of the engine' do
        Dir.mktmpdir do |home|
          runner = Runner.new(%w[config echo x --plugin.folder=@json:[] --version-check-days=0], main_folder: home, config_file: nil)
          runner.run_with_result
          factory = Plugins::Factory.instance
          builtin = factory.plugin_list.select { |name| factory.source_of(factory.registry[name]).eql?(Plugins::Factory::SOURCE_BUILTIN) }
          expect(builtin).to(include(:aoc, :node, :shares, :faspio))
          expect(builtin.to_h { |name| [name, factory.plugin_class(name).option_conflict(runner.context.options)] }.compact).to(be_empty)
        end
      end

      describe 'plugins of a plugin folder' do
        around do |example|
          Dir.mktmpdir do |folder|
            @home = File.join(folder, 'home')
            @plugins = File.join(folder, 'plugins')
            example.run
          end
        end

        # Write a bundle in the plugin folder
        # @param name     [String] Name of the bundle
        # @param body     [String] Body of class `Commands`
        # @param depends  [Array<String>] Bundles required
        # @param preamble [String] Code before the module (e.g. `require_bundle`)
        def bundle(name, body, depends: [], preamble: '')
          folder = File.join(@plugins, name)
          FileUtils.mkdir_p(folder)
          File.write(File.join(folder, 'plugin.yaml'), {'name' => name, 'title' => name, 'commands' => true, 'depends' => depends}.to_yaml)
          File.write(File.join(folder, 'commands.rb'), <<~RUBY)
            require 'aspera/cli/plugins/base'
            require 'aspera/bundle_registry'
            #{preamble}
            module Aspera
              module Plugins
                module #{name.snake_to_capital}
                  class Commands < Cli::Plugins::Base
                    #{body}
                    command :run, description: 'Value of the option', read_only: true
                    def action_run(**) = Cli::Result::Text.new(options.get_option(:#{name.eql?('same_engine') ? 'interactive' : 'count'}).to_s)
                  end
                end
              end
            end
          RUBY
        end

        # @param args [Array<String>] Arguments of `ascli`, with the plugin folder
        # @return [Array(String, String, Integer)] Standard output, error output, exit status
        def ascli(*args)
          root = File.expand_path('..', __dir__)
          output, error, status = Open3.capture3({'ASCLI_HOME' => @home}, RbConfig.ruby, "-I#{root}/lib", File.join(root, 'bin', Info::CMD_NAME),
            *args, "--plugin.folder=#{@plugins}", '--version-check-days=0', '--format=json')
          [output, error, status.exitstatus]
        end

        it 'loads a plugin that declares an option of the engine with the same definition, refuses one with another definition' do
          bundle('same_engine', "option :interactive, description: 'Ask the missing values', allowed: Cli::Option::Type::BOOLEAN, default: false")
          bundle('other_engine', "option :interactive, description: 'Interactive', allowed: Integer\noption :count, description: 'Count', allowed: Integer")
          output, error, status = ascli('config', 'plugins', 'list', '--fields=plugin,status')
          expect(status).to(eq(ExitCode::SUCCESS), error)
          statuses = JSON.parse(output).to_h { |row| [row['plugin'], row['status']] }
          reason = 'plugin other_engine cannot be loaded: option --interactive declared by ascli and by other_engine with different definitions: ' \
            'types FalseClass|TrueClass / Integer, values yes|true|no|false / none, default false / none'
          expect(statuses).to(include('same_engine' => 'available', 'other_engine' => reason))
          output, error, status = ascli('same_engine', 'run')
          expect([JSON.parse(output), status]).to(eq(['false', ExitCode::SUCCESS]), error)
          _, error, status = ascli('other_engine', 'run')
          expect([error[/ERRR (.*)$/, 1], status]).to(eq(["Tool: #{reason}", ExitCode::ERROR]))
        end

        it 'refuses a plugin whose mounted plugin declares one of its options with another definition' do
          bundle('counter', "option :count, description: 'Count', allowed: Integer, default: 1")
          bundle('host', <<~RUBY.chomp, depends: ['counter'], preamble: "Aspera::BundleRegistry.require_bundle(:counter, 'commands.rb')")
            option :count, description: 'Count', allowed: Integer, default: 2
            command :counter, description: 'Commands of counter', mount: {plugin: Aspera::Plugins::Counter::Commands, instance: :counter_plugin}
            def counter_plugin(**) = [Aspera::Plugins::Counter::Commands.new(context: context), {}]
          RUBY
          output, error, status = ascli('config', 'plugins', 'list', '--fields=plugin,status')
          expect(status).to(eq(ExitCode::SUCCESS), error)
          statuses = JSON.parse(output).to_h { |row| [row['plugin'], row['status']] }
          expect(statuses).to(include('counter' => 'available',
            'host' => 'plugin host cannot be loaded: option --count declared by host and by counter with different definitions: default 2 / 1'))
          output, error, status = ascli('counter', 'run')
          expect([JSON.parse(output), status]).to(eq(['1', ExitCode::SUCCESS]), error)
          _, error, status = ascli('host', 'counter', 'run')
          expect(status).to(eq(ExitCode::ERROR), error)
        end
      end
    end
  end
end
