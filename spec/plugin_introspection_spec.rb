# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Introspection of plugins: `config plugins list` (column `status`) and `config plugins show`.

require_relative 'spec_helper'
require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/bundle_registry'
require_relative '../lib/aspera/cli/context'
require_relative '../lib/aspera/cli/plugins/config'
require_relative '../lib/aspera/cli/plugins/factory'
require_relative '../lib/aspera/cli/formatter'
require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/log'
require 'tmpdir'
require 'fileutils'
require 'json'
require 'stringio'

module Aspera
  module Cli
    module Plugins
      RSpec.describe(Factory) do
        include BundleRegistrySpecHelper

        let(:folder) { Dir.mktmpdir }
        let(:registry) { BundleRegistry.send(:new) }
        let(:factory) { described_class.send(:new, registry: registry) }

        before do
          allow(Log.log).to(receive(:warn))
          write_single(folder, 'spec_bundle_single')
          write_bundle(folder, 'spec_bundle_ok', manifest: {'depends' => %w[node], 'gems' => %w[rake]})
          write_bundle(folder, 'spec_bundle_broken', manifest: {'depends' => %w[spec_bundle_nowhere]})
          write_bundle(folder, 'spec_bundle_missing_gem', manifest: {'gems' => %w[spec-bundle-no-such-gem]})
          factory.add_lookup_folder(folder, security: :low)
          factory.add_plugins_from_lookup_folders
        end

        after { FileUtils.rm_rf(folder) }

        it 'gives a CLI error for a plugin whose code cannot be loaded: no commands.rb, wrong constant, syntax error' do
          write_bundle(folder, 'spec_bundle_no_code', code: nil)
          bundle = write_bundle(folder, 'spec_bundle_wrong', code: nil)
          File.write(File.join(bundle, 'commands.rb'), "module Aspera; module Plugins; module SpecBundleOther; end; end; end\n")
          bundle = write_bundle(folder, 'spec_bundle_syntax', code: nil)
          File.write(File.join(bundle, 'commands.rb'), "def (\n")
          factory.add_plugins_from_lookup_folders
          expect { factory.plugin_class(:spec_bundle_no_code) }.to(raise_error(Cli::Error, /\Aplugin spec_bundle_no_code cannot be loaded: LoadError/))
          expect { factory.plugin_class(:spec_bundle_wrong) }.to(raise_error(Cli::Error, /\Aplugin spec_bundle_wrong cannot be loaded: NameError/))
          expect { factory.plugin_class(:spec_bundle_syntax) }.to(raise_error(Cli::Error, /\Aplugin spec_bundle_syntax cannot be loaded: SyntaxError/))
        ensure
          remove_spec_constants
        end

        it 'gives to config the plugins whose code can be loaded, for the options that its commands may declare' do
          write_single(folder, 'spec_bundle_with_option', body: "option :spec_single_opt, description: 'Option of the plugin'")
          write_bundle(folder, 'spec_bundle_no_code', code: nil)
          factory.add_plugins_from_lookup_folders
          allow(described_class).to(receive(:instance).and_return(factory))
          classes = Config.used_plugin_classes
          expect(classes).to(include(SpecBundleWithOption, Aspera::Plugins::Node::Commands))
          expect(classes.map(&:plugin_name)).not_to(include('spec_bundle_no_code'))
          expect(Config.declarable_option_names).to(include(:spec_single_opt, :root_id))
        ensure
          remove_spec_constants
        end

        it 'does not convert the error of a broken plugin of the gem: it is a bug of ascli, reported with its location' do
          allow(registry).to(receive(:load_constant).and_raise(NameError, 'uninitialized constant Broken'))
          expect(factory.source_of(registry[:node])).to(eq('builtin'))
          expect { factory.plugin_class(:node) }.to(raise_error(NameError, /Broken/))
          allow(registry).to(receive(:load_constant).and_raise(LoadError, 'cannot load such file'))
          expect { factory.plugin_class(:node) }.to(raise_error(LoadError))
        end

        it 'does not convert a NameError of the gem code called by the class body of an external plugin: it is a bug of ascli' do
          bundle = write_bundle(folder, 'spec_bundle_dsl', code: nil)
          File.write(File.join(bundle, 'commands.rb'), "module Aspera; module Plugins; module SpecBundleDsl; class Commands; end; end; end; end\n")
          bundle = write_bundle(folder, 'spec_bundle_own', code: nil)
          File.write(File.join(bundle, 'commands.rb'), "module Aspera; module Plugins; module SpecBundleOwn; class Commands; Missing.call; end; end; end; end\n")
          factory.add_plugins_from_lookup_folders
          # Error raised in the code of the gem
          allow(registry).to(receive(:load_constant).and_wrap_original do |_original, *|
            Aspera::Cli::Plugins::Base.no_such_dsl_method
          end)
          expect { factory.plugin_class(:spec_bundle_dsl) }.to(raise_error(NoMethodError, /no_such_dsl_method/))
          # Error raised in a file of the plugin
          allow(registry).to(receive(:load_constant).and_call_original)
          expect { factory.plugin_class(:spec_bundle_own) }.to(raise_error(Cli::Error, /\Aplugin spec_bundle_own cannot be loaded: NameError/))
        ensure
          remove_spec_constants
        end

        it 'gives the reason of a bundle whose manifest is invalid, with the plugins that cannot be loaded' do
          write_bundle(folder, 'spec_bundle_invalid', manifest: "name: [\n")
          factory.add_plugins_from_lookup_folders
          expect(factory.unavailable_plugins[:spec_bundle_invalid]).to(match(/\Aplugin spec_bundle_invalid is unavailable: invalid manifest/))
          expect(factory.unavailable_plugins.keys).to(include(:spec_bundle_broken, :spec_bundle_missing_gem))
          expect(factory.unavailable_plugins).not_to(include(:spec_bundle_ok, :spec_bundle_single))
          expect(factory.plugin_list).not_to(include(:spec_bundle_invalid))
        end

        it 'looks for the gems of each plugin once' do
          allow(Gem::Specification).to(receive(:find_all_by_name).and_call_original)
          factory.plugin_list
          factory.unavailable_plugins
          factory.listed_plugins.each { |name| factory.status(name) }
          expect(Gem::Specification).to(have_received(:find_all_by_name).with('spec-bundle-no-such-gem').once)
        end

        it 'describes a built-in bundle' do
          description = factory.describe(:node)
          expect(description).to(include(plugin: :node, source: 'builtin', form: :bundle, security: 'any', status: 'available', commands: true, agents: %w[node], depends: %i[xfer],
            version: nil, engine: nil, families: []))
          expect(description[:schemas]).to(include(:node))
          expect(description[:path]).to(eq(File.join(BundleRegistry::GEM_FOLDER, 'node')))
        end

        it 'describes a built-in single file' do
          factory.add_lookup_folder(File.join(File.dirname(__dir__), 'lib/aspera/cli/plugins'))
          factory.add_plugins_from_lookup_folders
          expect(factory.describe(:config)).to(eq(plugin: :config, title: nil, source: 'builtin', market: nil, form: :single, path: File.join(File.dirname(__dir__), 'lib/aspera/cli/plugins/config.rb'),
            security: 'any', status: 'available', commands: true))
        end

        it 'describes a single file of a user folder' do
          expect(factory.describe(:spec_bundle_single)).to(include(source: 'local', market: nil, path: File.join(folder, 'spec_bundle_single.rb'), form: :single, security: :low, status: 'available'))
        end

        it 'describes a bundle with its gems' do
          expect(factory.describe(:spec_bundle_ok)).to(include(source: 'local', depends: %i[node], gems: %w[rake], missing_gems: [], status: 'available'))
        end

        it 'describes a bundle with its version, requirement on the engine, description and families' do
          write_bundle(folder, 'spec_bundle_versioned', manifest: {'version' => '1.4.0', 'engine' => '>= 1.0', 'description' => 'Versioned', 'families' => %w[sales]})
          factory.add_plugins_from_lookup_folders
          expect(factory.describe(:spec_bundle_versioned)).to(include(version: '1.4.0', engine: '>= 1.0', description: 'Versioned', families: %i[sales], status: 'available'))
        end

        it 'lists a bundle of a plugin folder without commands (e.g. a dependency), not a bundle of the gem without commands' do
          write_bundle(folder, 'spec_bundle_lib', manifest: {'commands' => false}, code: nil)
          factory.add_plugins_from_lookup_folders
          expect(factory.listed_plugins).to(include(:spec_bundle_lib, :node))
          expect(factory.listed_plugins).not_to(include(:xfer))
        end

        it 'describes an unavailable bundle with the reason' do
          description = factory.describe(:spec_bundle_broken)
          expect(description[:status]).to(match(/spec_bundle_nowhere/))
          expect(description).to(include(depends: %i[spec_bundle_nowhere]))
        end

        it 'reports missing gems as status' do
          expect(factory.describe(:spec_bundle_missing_gem)).to(include(missing_gems: %w[spec-bundle-no-such-gem], status: 'missing gem spec-bundle-no-such-gem'))
        end

        it 'raises for an unknown plugin' do
          expect { factory.describe(:spec_bundle_unknown) }.to(raise_error(NoSuchElement, /plugin not found/))
        end

        it 'lists the plugins with commands and those that cannot be loaded' do
          expect(factory.listed_plugins).to(include(:spec_bundle_single, :spec_bundle_ok, :spec_bundle_broken, :spec_bundle_missing_gem))
        end
      end

      RSpec.describe(Config) do
        include BundleRegistrySpecHelper

        # Options of a run (`config plugins list` checks the options of each plugin against them)
        subject(:config) do
          context = Context.new
          context.options = Parser.new('test', [])
          described_class.allocate.tap { |instance| instance.instance_variable_set(:@context, context) }
        end

        let(:folder) { Dir.mktmpdir }
        let(:factory) { Factory.send(:new, registry: BundleRegistry.send(:new, builtin: false)) }

        before do
          allow(Log.log).to(receive(:warn))
          write_single(folder, 'spec_bundle_single')
          write_bundle(folder, 'spec_bundle_broken', manifest: {'depends' => %w[spec_bundle_nowhere]}, code: nil)
          factory.add_lookup_folder(folder, security: :low)
          factory.add_plugins_from_lookup_folders
          allow(Factory).to(receive(:instance).and_return(factory))
        end

        after { FileUtils.rm_rf(folder) }

        it 'lists an available plugin with its status' do
          row = config.action_plugins_list.data.find { |item| item[:plugin].eql?(:spec_bundle_single) }
          expect(row).to(include(status: 'available', path: File.join(folder, 'spec_bundle_single.rb')))
        end

        it 'lists an unavailable plugin with the reason and without loading it' do
          row = config.action_plugins_list.data.find { |item| item[:plugin].eql?(:spec_bundle_broken) }
          expect(row[:status]).to(match(/spec_bundle_nowhere/))
          expect(row).to(include(detect: nil, wizard: nil))
        end

        it 'lists a plugin whose code cannot be loaded with the reason, the others are listed' do
          write_bundle(folder, 'spec_bundle_no_code', code: nil)
          factory.add_plugins_from_lookup_folders
          rows = config.action_plugins_list.data
          expect(rows.find { |item| item[:plugin].eql?(:spec_bundle_no_code) }).to(include(detect: nil, wizard: nil, status: match(/cannot be loaded: LoadError/)))
          expect(rows.find { |item| item[:plugin].eql?(:spec_bundle_single) }).to(include(status: 'available'))
        end

        it 'shows a plugin' do
          expect(config.action_plugins_show(name: 'spec_bundle_broken').data).to(include(plugin: :spec_bundle_broken, form: :bundle))
        end

        context 'with built-in plugins' do
          # Folder of the bundles of the gem, for the examples
          let(:gem_folder) { Dir.mktmpdir }

          # @param result [Result::ObjectList] Result of a command
          # @param argv   [Array<String>]      Options of the formatter
          # @return [String] Output of the result
          def output_of(result, *argv)
            parser = Parser.new('test', argv)
            formatter = Formatter.new
            formatter.declare_options(parser)
            parser.parse_options!
            saved = $stdout
            $stdout = StringIO.new
            formatter.display_results(result)
            $stdout.string
          ensure
            $stdout = saved
          end

          before do
            stub_const('Aspera::BundleRegistry::GEM_FOLDER', gem_folder)
            write_bundle(gem_folder, 'spec_bundle_one', manifest: {'title' => 'Built-in'})
            write_bundle(gem_folder, 'spec_bundle_gem_lib', manifest: {'commands' => false}, code: nil)
            write_bundle(folder, 'spec_bundle_one', manifest: {'title' => 'Local', 'version' => '2.0.0'})
            write_bundle(folder, 'spec_bundle_dep', manifest: {'commands' => false, 'version' => '1.0.0'}, code: nil)
            factory.registry.add_source(gem_folder, last: true)
            factory.add_plugins_from_lookup_folders
          end

          after do
            FileUtils.rm_rf(gem_folder)
            remove_spec_constants
          end

          it 'lists the version and the source of each plugin, and a built-in plugin replaced by a local one, with the folder of the one used' do
            rows = config.action_plugins_list.data
            expect(rows.select { |row| row[:plugin].eql?(:spec_bundle_one) }.map { |row| row.slice(:version, :source, :status, :path) }).to(eq([
              {version: '2.0.0', source: 'local', status: 'available', path: File.join(folder, 'spec_bundle_one')},
              {version: nil, source: 'builtin', status: "replaced by #{folder}", path: File.join(gem_folder, 'spec_bundle_one')}
            ]))
            expect(rows.find { |row| row[:plugin].eql?(:spec_bundle_dep) }).to(include(version: '1.0.0', source: 'local', status: 'available'))
            expect(rows.map { |row| row[:plugin] }).not_to(include(:spec_bundle_gem_lib))
          end

          it 'shows the columns plugin, version, source, market, status, detect and wizard by default, the path on request' do
            result = config.action_plugins_list
            expect(result.fields).to(eq(%w[plugin version source market status detect wizard]))
            expect(output_of(result, '--format=csv', '--out.table.headers=yes').lines.first.chomp).to(eq('plugin,version,source,market,status,detect,wizard'))
            expect(output_of(result, '--format=csv', '--out.table.headers=yes', '--fields=DEF,path').lines.first.chomp).to(eq('plugin,version,source,market,status,detect,wizard,path'))
          end

          it 'gives the market of a local plugin from the index of its folder (clone of a market), none for a built-in plugin' do
            File.write(File.join(folder, 'market.yaml'), {'name' => 'spec_market', 'title' => 'Spec'}.to_yaml)
            rows = config.action_plugins_list.data.select { |row| row[:plugin].eql?(:spec_bundle_one) }
            expect(rows.map { |row| row.slice(:source, :market) }).to(eq([{source: 'local', market: 'spec_market'}, {source: 'builtin', market: nil}]))
            expect(config.action_plugins_show(name: 'spec_bundle_one').data).to(include(source: 'local', market: 'spec_market'))
          end

          it 'gives no market for a local plugin when the index of its folder is invalid, and still lists' do
            File.write(File.join(folder, 'market.yaml'), "- not\n- a mapping\n")
            expect(config.action_plugins_list.data.find { |row| row[:plugin].eql?(:spec_bundle_dep) }).to(include(source: 'local', market: nil, status: 'available'))
            File.write(File.join(folder, 'market.yaml'), "name: [unclosed\n")
            expect(config.action_plugins_list.data.find { |row| row[:plugin].eql?(:spec_bundle_dep) }).to(include(source: 'local', market: nil))
          end

          it 'selects the built-in plugins with --select.source=builtin' do
            output = JSON.parse(output_of(config.action_plugins_list, '--format=json', '--select.source=builtin'))
            expect(output.map { |row| row.values_at('plugin', 'source', 'status') }).to(eq([['spec_bundle_one', 'builtin', "replaced by #{folder}"]]))
          end

          it 'shows the plugin used for a name: the local one' do
            expect(config.action_plugins_show(name: 'spec_bundle_one').data).to(include(source: 'local', version: '2.0.0', title: 'Local'))
          end
        end
      end
    end
  end
end
