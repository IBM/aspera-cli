# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Registry of plugins: single files and bundles of the plugin folders, manifests read without loading code,
# dependencies, gems checked when the code is loaded, and the plugins with commands given by `Cli::Plugins::Factory`.

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/bundle_registry'
require_relative '../lib/aspera/cli/plugins/base'
require_relative '../lib/aspera/cli/plugins/config'
require_relative '../lib/aspera/cli/plugins/factory'
require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/log'
require 'tmpdir'
require 'fileutils'

module Aspera
  RSpec.describe(BundleRegistry) do
    include BundleRegistrySpecHelper

    subject(:registry) { described_class.send(:new, builtin: false) }

    let(:folder) { Dir.mktmpdir }
    let(:other) { Dir.mktmpdir }

    before { allow(Log.log).to(receive(:warn)) }

    after do
      FileUtils.rm_rf(folder)
      FileUtils.rm_rf(other)
      remove_spec_constants
    end

    # @return [Array<String>] Messages logged at level warn
    def warnings
      messages = []
      expect(Log.log).to(have_received(:warn).at_least(:once)) { |&block| messages.push(block.call) }
      messages
    end

    def scan(*folders)
      folders.each { |f| registry.add_source(f) }
      registry.scan
    end

    describe 'sources' do
      it 'has the folder of the bundles of the gem by default' do
        expect(described_class.send(:new).folders).to(eq([described_class::GEM_FOLDER]))
      end

      it 'puts the last folder added first, or last with last: true' do
        registry.add_source(folder)
        registry.add_source(other, last: true)
        registry.add_source(File.join(other, 'top'))
        expect(registry.folders).to(eq([File.join(other, 'top'), folder, other]))
      end

      it 'keeps the place of a folder added again, with the new security level' do
        write_single(folder, 'spec_bundle_one')
        registry.add_source(folder)
        registry.add_source(other)
        registry.add_source(folder, security: :low)
        registry.scan
        expect(registry.folders).to(eq([other, folder]))
        expect(registry[:spec_bundle_one].security).to(eq(:low))
      end

      it 'gives the new security level to the plugins already registered from a folder added again' do
        write_single(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_two')
        scan(folder)
        expect(registry[:spec_bundle_two].security).to(be_nil)
        registry.add_source(folder, security: :low)
        expect(registry.names.map { |name| registry[name].security }).to(eq(%i[low low]))
      end

      it 'replaces a plugin registered from a source of less priority by the one of a source added later' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'title' => 'Gem'})
        write_bundle(other, 'spec_bundle_two', manifest: {'title' => 'User'})
        scan(folder)
        expect(registry[:spec_bundle_two].title).to(eq('Gem'))
        registry.add_source(other, security: :low)
        registry.scan
        expect(registry[:spec_bundle_two]).to(have_attributes(title: 'User', security: :low))
        expect(registry.replaced.map(&:title)).to(eq(%w[Gem]))
        registry.add_source(folder)
        registry.scan
        expect(registry[:spec_bundle_two].title).to(eq('User'))
        expect(registry.replaced.map(&:title)).to(eq(%w[Gem]))
      end

      it 'computes the schemas once until the plugins, the sources or the security checks change' do
        write_bundle(folder, 'spec_bundle_two')
        registry.add_source(folder)
        allow(registry).to(receive(:available_plugins).and_call_original)
        first = registry.schemas
        3.times { registry.schemas }
        registry.schema(:spec_none)
        expect(registry.schemas).to(be(first))
        expect(registry).to(have_received(:available_plugins).once)
        registry.add_source(other)
        registry.schemas
        expect(registry).to(have_received(:available_plugins).twice)
      end

      it 'looks for the gems of a plugin once until the plugins change' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'gems' => %w[spec-bundle-no-such-gem]})
        registry.add_source(folder)
        registry.scan
        allow(Gem::Specification).to(receive(:find_all_by_name).and_call_original)
        3.times { expect(registry.missing_gems(:spec_bundle_two)).to(eq(%w[spec-bundle-no-such-gem])) }
        expect(Gem::Specification).to(have_received(:find_all_by_name).once)
        write_bundle(other, 'spec_bundle_two', manifest: {'gems' => %w[spec-bundle-other-gem]})
        registry.add_source(other)
        registry.scan
        expect(registry.missing_gems(:spec_bundle_two)).to(eq(%w[spec-bundle-other-gem]))
      end

      it 'scans the sources once for the schemas' do
        write_bundle(folder, 'spec_bundle_two')
        registry.add_source(folder)
        allow(registry).to(receive(:children).and_call_original)
        3.times { registry.schemas }
        expect(registry).to(have_received(:children).once)
        registry.add_source(other)
        registry.schemas
        expect(registry).to(have_received(:children).exactly(3).times)
      end
    end

    describe 'lookup' do
      it 'registers a single file: commands only' do
        path = write_single(folder, 'spec_bundle_one')
        scan(folder)
        expect(registry.names).to(eq([:spec_bundle_one]))
        expect(registry[:spec_bundle_one]).to(have_attributes(form: :single, path: path, commands?: true, depends: [], gems: []))
      end

      it 'registers a bundle from its manifest, without loading its code' do
        bundle = write_bundle(folder, 'spec_bundle_two', code: "raise 'code of the bundle loaded'")
        expect { scan(folder) }.not_to(raise_error)
        expect(registry[:spec_bundle_two]).to(have_attributes(form: :bundle, path: bundle, title: 'Product spec_bundle_two', commands?: true))
        expect(registry.unavailable_reason(:spec_bundle_two)).to(be_nil)
      end

      it 'registers single files and bundles of the same folder' do
        write_single(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_two')
        scan(folder)
        expect(registry.names).to(eq(%i[spec_bundle_one spec_bundle_two]))
      end

      it 'uses the bundle when a folder has both forms of a name, with a warning' do
        write_single(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_one')
        scan(folder)
        expect(registry[:spec_bundle_one].form).to(eq(:bundle))
        expect(warnings).to(include(/Plugin spec_bundle_one: bundle .+ is used, not .+spec_bundle_one\.rb/))
      end

      it 'uses the plugin of the first source for a name' do
        write_bundle(folder, 'spec_bundle_one')
        write_single(other, 'spec_bundle_one')
        registry.add_source(folder)
        registry.add_source(other)
        registry.scan
        expect(registry[:spec_bundle_one].form).to(eq(:single))
      end

      it 'keeps a registered plugin when a source of less priority gets the same name later' do
        write_single(folder, 'spec_bundle_one')
        scan(folder)
        write_bundle(other, 'spec_bundle_one')
        registry.add_source(other, last: true)
        registry.scan
        expect(registry[:spec_bundle_one].form).to(eq(:single))
        expect(registry.replaced.map { |plugin| [plugin.name, plugin.form, plugin.path] }).to(eq([[:spec_bundle_one, :bundle, File.join(other, 'spec_bundle_one')]]))
      end

      it 'gives the plugins replaced by a plugin of the same name of a source with more priority, once, by name, then by priority, without loading their code' do
        third = Dir.mktmpdir
        write_single(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_two')
        write_bundle(other, 'spec_bundle_two', manifest: {'version' => '1.2.0'})
        write_single(other, 'spec_bundle_one')
        write_bundle(third, 'spec_bundle_one')
        write_bundle(third, 'spec_bundle_three')
        scan(third, other, folder)
        registry.scan
        expect(registry.replaced.map { |plugin| [plugin.name, File.dirname(plugin.path)] })
          .to(eq([[:spec_bundle_one, other], [:spec_bundle_one, third], [:spec_bundle_two, other]]))
        expect(registry.replaced.find { |plugin| plugin.name.eql?(:spec_bundle_two) }.version).to(eq('1.2.0'))
        expect(registry.names).to(eq(%i[spec_bundle_one spec_bundle_three spec_bundle_two]))
        expect(registry[:spec_bundle_one].path).to(eq(File.join(folder, 'spec_bundle_one.rb')))
        expect(defined?(Aspera::Plugins::SpecBundleTwo)).to(be_nil)
      ensure
        FileUtils.rm_rf(third)
      end

      it 'ignores ignored names, folders without manifest, other files and missing folders' do
        write_single(folder, 'base')
        FileUtils.mkdir_p(File.join(folder, 'spec_bundle_empty'))
        File.write(File.join(folder, 'notes.txt'), 'not a plugin')
        registry.add_source(folder, ignore: %i[base])
        registry.add_source(File.join(other, 'missing'))
        registry.scan
        expect(registry.names).to(be_empty)
      end

      it 'does not scan a source refused by the security check' do
        write_single(folder, 'spec_bundle_one')
        registry.security_checks(allowed: ->(level) { level.nil? }, check: ->(_level, _what) {})
        registry.add_source(folder, security: :low)
        registry.scan
        expect(registry.names).to(be_empty)
      end
    end

    describe 'manifest' do
      it 'makes a bundle with an invalid manifest unavailable, with the reason, the others work' do
        write_bundle(folder, 'spec_bundle_bad', manifest: {'unknown' => 1})
        write_bundle(folder, 'spec_bundle_two')
        write_single(folder, 'spec_bundle_one')
        scan(folder)
        expect(registry.names).to(eq(%i[spec_bundle_bad spec_bundle_one spec_bundle_two]))
        expect(registry.unavailable_reason(:spec_bundle_bad)).to(match(%r{invalid manifest .+/spec_bundle_bad/plugin.yaml: .*unknown}))
        expect(registry[:spec_bundle_bad].manifest).to(be_empty)
        expect(registry.unavailable_reason(:spec_bundle_two)).to(be_nil)
        expect(registry.unavailable_reason(:spec_bundle_one)).to(be_nil)
        expect(warnings).to(include(/Plugin spec_bundle_bad is unavailable: invalid manifest/))
      end

      it 'gives the reason of a manifest that is not YAML' do
        write_bundle(folder, 'spec_bundle_bad', manifest: "name: [unclosed\n")
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_bad)).to(match(/invalid manifest .+plugin.yaml: .+/))
      end

      it 'gives the reason of a manifest that is not a mapping' do
        write_bundle(folder, 'spec_bundle_bad', manifest: "- a list\n")
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_bad)).to(match(/not a mapping/))
      end

      it 'makes a bundle unavailable when the name of its manifest is not the name of its folder' do
        write_bundle(folder, 'spec_bundle_bad', manifest: {'name' => 'spec_bundle_other'})
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_bad)).to(match(/name spec_bundle_other is not the name of the folder spec_bundle_bad/))
      end

      it 'does not validate the manifests of the gem with the schema (a spec does)' do
        stub_const('Aspera::BundleRegistry::GEM_FOLDER', folder)
        write_bundle(folder, 'spec_bundle_two', manifest: {'unknown' => 1})
        allow(Schema::Validator.instance).to(receive(:errors).and_call_original)
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_two)).to(be_nil)
        expect(Schema::Validator.instance).not_to(have_received(:errors))
      end
    end

    describe 'depends' do
      it 'makes a bundle unavailable when a dependency is missing' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'depends' => %w[spec_bundle_none]})
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_two)).to(eq('dependency spec_bundle_none is missing'))
        expect(warnings).to(include('Plugin spec_bundle_two is unavailable: dependency spec_bundle_none is missing'))
      end

      it 'makes a bundle unavailable when a dependency is unavailable' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'depends' => %w[spec_bundle_bad]})
        write_bundle(folder, 'spec_bundle_bad', manifest: {'depends' => %w[spec_bundle_none]})
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_two)).to(eq('dependency spec_bundle_bad is unavailable: dependency spec_bundle_none is missing'))
      end

      it 'makes the bundles of a dependency cycle unavailable' do
        write_bundle(folder, 'spec_bundle_one', manifest: {'depends' => %w[spec_bundle_two]})
        write_bundle(folder, 'spec_bundle_two', manifest: {'depends' => %w[spec_bundle_one]})
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_one)).to(match(/dependency cycle: spec_bundle_one → spec_bundle_two → spec_bundle_one/))
        expect(registry.unavailable_reason(:spec_bundle_two)).not_to(be_nil)
      end

      it 'gives the mounts of a bundle after those of its dependencies, not by name' do
        mount = [{'target' => 'config', 'file' => 'mount.rb', 'module' => 'Mount'}]
        write_bundle(folder, 'spec_bundle_a', manifest: {'depends' => %w[spec_bundle_z], 'mounts' => mount})
        write_bundle(folder, 'spec_bundle_z', manifest: {'mounts' => mount})
        write_bundle(folder, 'spec_bundle_m', manifest: {'mounts' => mount})
        scan(folder)
        expect(registry.mounts(:config).map(&:bundle)).to(eq(%i[spec_bundle_z spec_bundle_a spec_bundle_m]))
      end

      it 'orders the bundles once, until the sources change' do
        write_bundle(folder, 'spec_bundle_a', manifest: {'mounts' => [{'target' => 'config', 'file' => 'mount.rb', 'module' => 'Mount'}]})
        scan(folder)
        allow(registry).to(receive(:dependencies_first).and_call_original)
        first = registry.mounts(:config)
        expect(registry.mounts(:config)).to(be(first))
        expect(registry).to(have_received(:dependencies_first).once)
        write_bundle(other, 'spec_bundle_b', manifest: {'mounts' => [{'target' => 'config', 'file' => 'mount.rb', 'module' => 'Mount'}]})
        registry.add_source(other)
        expect(registry.mounts(:config).map(&:bundle)).to(eq(%i[spec_bundle_a spec_bundle_b]))
      end

      it 'keeps available a bundle whose dependencies are available, in other sources' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'depends' => %w[spec_bundle_one]})
        write_bundle(other, 'spec_bundle_one')
        scan(folder, other)
        expect(registry.unavailable_reason(:spec_bundle_two)).to(be_nil)
      end

      it 'uses the name of a dependency of another market (<MARKET>/<NAME>)' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'depends' => %w[public/spec_bundle_one]})
        write_bundle(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_three', manifest: {'depends' => %w[public/spec_bundle_none]})
        scan(folder)
        expect(registry[:spec_bundle_two].depends).to(eq(%i[spec_bundle_one]))
        expect(registry.unavailable_reason(:spec_bundle_two)).to(be_nil)
        expect(registry.unavailable_reason(:spec_bundle_three)).to(eq('dependency spec_bundle_none is missing'))
      end

      it 'checks the version required of a dependency: met, not met, dependency without version; string forms without version' do
        write_bundle(folder, 'spec_bundle_lib', manifest: {'commands' => false, 'version' => '1.2.3'}, code: nil)
        write_bundle(folder, 'spec_bundle_plain', manifest: {'commands' => false}, code: nil)
        write_bundle(folder, 'spec_bundle_met', manifest: {'depends' => [{'name' => 'public/spec_bundle_lib', 'version' => '~> 1.2'}, 'spec_bundle_plain']})
        write_bundle(folder, 'spec_bundle_newer', manifest: {'depends' => [{'name' => 'spec_bundle_lib', 'version' => '>= 1.3, < 2'}]})
        write_bundle(folder, 'spec_bundle_unversioned', manifest: {'depends' => [{'name' => 'spec_bundle_plain', 'version' => '>= 0'}]})
        write_bundle(folder, 'spec_bundle_user', manifest: {'depends' => %w[spec_bundle_newer]})
        scan(folder)
        expect(registry[:spec_bundle_met].dependencies).to(eq({spec_bundle_lib: '~> 1.2', spec_bundle_plain: nil}))
        expect(registry[:spec_bundle_met].depends).to(eq(%i[spec_bundle_lib spec_bundle_plain]))
        expect(registry.unavailable_reason(:spec_bundle_met)).to(be_nil)
        expect(registry.unavailable_reason(:spec_bundle_newer)).to(eq('requires spec_bundle_lib >= 1.3, < 2, found 1.2.3'))
        expect(registry.unavailable_reason(:spec_bundle_unversioned)).to(eq('requires spec_bundle_plain >= 0, found no version'))
        expect(registry.unavailable_reason(:spec_bundle_user)).to(eq('dependency spec_bundle_newer is unavailable: requires spec_bundle_lib >= 1.3, < 2, found 1.2.3'))
      end
    end

    describe 'versions' do
      before { stub_const('Aspera::Cli::Info::PLUGIN_API_VERSION', '1.4') }

      it 'gives the version, description and families of a bundle' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'version' => '2.1.0', 'description' => 'Bundle two', 'families' => %w[sales support]})
        write_bundle(folder, 'spec_bundle_one')
        scan(folder)
        expect([registry[:spec_bundle_two].version, registry[:spec_bundle_two].description, registry[:spec_bundle_two].families])
          .to(eq(['2.1.0', 'Bundle two', %i[sales support]]))
        expect([registry[:spec_bundle_one].version, registry[:spec_bundle_one].engine, registry[:spec_bundle_one].families]).to(eq([nil, nil, []]))
      end

      it 'makes a bundle available when the engine meets its requirement' do
        ['>= 1.0', '~> 1.2', '>= 1.0, < 2', '1.4'].each_with_index do |engine, index|
          write_bundle(folder, "spec_bundle_#{index}", manifest: {'engine' => engine})
        end
        scan(folder)
        expect(registry.names.to_h { |name| [name, registry.unavailable_reason(name)] }.compact).to(be_empty)
      end

      it 'makes a bundle unavailable when the engine does not meet its requirement, with the reason, and the bundles that depend on it' do
        write_bundle(folder, 'spec_bundle_new', manifest: {'engine' => '~> 9.0'})
        write_bundle(folder, 'spec_bundle_old', manifest: {'engine' => '>= 1.0, < 1.3'})
        write_bundle(folder, 'spec_bundle_user', manifest: {'depends' => %w[spec_bundle_new]})
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_new)).to(eq('requires plugin API ~> 9.0, engine provides 1.4'))
        expect(registry.unavailable_reason(:spec_bundle_old)).to(eq('requires plugin API >= 1.0, < 1.3, engine provides 1.4'))
        expect(registry.unavailable_reason(:spec_bundle_user)).to(eq('dependency spec_bundle_new is unavailable: requires plugin API ~> 9.0, engine provides 1.4'))
        expect(warnings).to(include('Plugin spec_bundle_new is unavailable: requires plugin API ~> 9.0, engine provides 1.4'))
      end

      it 'makes a bundle with an invalid requirement or version unavailable: invalid manifest' do
        write_bundle(folder, 'spec_bundle_engine', manifest: {'engine' => 'latest'})
        write_bundle(folder, 'spec_bundle_version', manifest: {'version' => '1.0'})
        write_bundle(folder, 'spec_bundle_required', manifest: {'depends' => [{'name' => 'spec_bundle_engine', 'version' => 'latest'}]})
        scan(folder)
        expect(registry.unavailable_reason(:spec_bundle_engine)).to(match(/invalid manifest .+plugin.yaml: engine: Illformed requirement \["latest"\]/))
        expect(registry.unavailable_reason(:spec_bundle_version)).to(match(/invalid manifest .+plugin.yaml: .*version/))
        expect(registry.unavailable_reason(:spec_bundle_required)).to(match(/invalid manifest .+plugin.yaml: depends: spec_bundle_engine: Illformed requirement \["latest"\]/))
      end
    end

    describe '#plugin_of_file' do
      # @return [Array<String>] Paths given to `File.realpath` by the block
      def resolved
        paths = []
        allow(File).to(receive(:realpath).and_wrap_original) do |original, *args|
          paths.push(args.first)
          original.call(*args)
        end
        yield
        paths
      end

      it 'gives the bundle whose folder holds the file, the plugin of a single file, or none' do
        bundle = write_bundle(folder, 'spec_bundle_two')
        single = write_single(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_two_more')
        scan(folder)
        2.times do
          expect(registry.plugin_of_file(File.join(bundle, 'commands.rb'))).to(be(registry[:spec_bundle_two]))
          expect(registry.plugin_of_file(File.join(folder, 'spec_bundle_two_more', 'commands.rb'))).to(be(registry[:spec_bundle_two_more]))
          expect(registry.plugin_of_file(single)).to(be(registry[:spec_bundle_one]))
          # A file that does not exist, a folder of plugins, a file of the engine
          expect(registry.plugin_of_file(File.join(folder, 'missing', 'commands.rb'))).to(be_nil)
          expect(registry.plugin_of_file(folder)).to(be_nil)
          expect(registry.plugin_of_file(__FILE__)).to(be_nil)
        end
      end

      it 'resolves links: a plugin is found by the path of the link, and by the path of its target' do
        skip('links need a privilege on Windows') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        target = write_bundle(other, 'spec_bundle_two')
        single = write_single(other, 'spec_bundle_one')
        link = File.join(folder, 'spec_bundle_two')
        File.symlink(target, link)
        File.symlink(single, File.join(folder, 'spec_bundle_one.rb'))
        scan(folder)
        [link, target].each { |path| expect(registry.plugin_of_file(File.join(path, 'commands.rb'))).to(be(registry[:spec_bundle_two])) }
        [File.join(folder, 'spec_bundle_one.rb'), single].each { |path| expect(registry.plugin_of_file(path)).to(be(registry[:spec_bundle_one])) }
      end

      it 'finds the plugins of a folder added later, and gives a plugin with its current security level' do
        scan(folder)
        bundle = write_bundle(other, 'spec_bundle_two')
        file = File.join(bundle, 'commands.rb')
        expect(registry.plugin_of_file(file)).to(be_nil)
        scan(other)
        expect(registry.plugin_of_file(file)&.name).to(eq(:spec_bundle_two))
        registry.add_source(other, security: :low)
        expect(registry.plugin_of_file(file).security).to(eq(:low))
      end

      it 'finds a plugin installed in a folder already scanned, once it is registered' do
        write_bundle(folder, 'spec_bundle_two')
        scan(folder)
        file = File.join(folder, 'spec_bundle_new', 'commands.rb')
        expect(registry.plugin_of_file(file)).to(be_nil)
        write_bundle(folder, 'spec_bundle_new')
        registry.scan
        expect(registry.plugin_of_file(file)&.name).to(eq(:spec_bundle_new))
      end

      it 'resolves again the links after a source is added, as each command does' do
        skip('links need a privilege on Windows') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        targets = %w[before after].map { |name| write_bundle(File.join(other, name).tap { |path| FileUtils.mkdir_p(path) }, 'spec_bundle_two') }
        link = File.join(folder, 'spec_bundle_two')
        File.symlink(targets.first, link)
        scan(folder)
        expect(registry.plugin_of_file(File.join(targets.first, 'commands.rb'))&.name).to(eq(:spec_bundle_two))
        File.delete(link)
        File.symlink(targets.last, link)
        registry.add_source(folder)
        expect(registry.plugin_of_file(File.join(targets.last, 'commands.rb'))&.name).to(eq(:spec_bundle_two))
        expect(registry.plugin_of_file(File.join(targets.first, 'commands.rb'))).to(be_nil)
      end

      it 'resolves each path once until the plugins or the sources change' do
        bundles = %w[spec_bundle_two spec_bundle_three].map { |name| write_bundle(folder, name) }
        single = write_single(folder, 'spec_bundle_one')
        files = [*bundles.map { |bundle| File.join(bundle, 'commands.rb') }, __FILE__]
        scan(folder)
        expect(resolved { 5.times { files.each { |file| registry.plugin_of_file(file) } } }).to(match_array([*bundles, single, *files]))
        registry.add_source(other)
        expect(resolved { 2.times { registry.plugin_of_file(__FILE__) } }).to(match_array([*bundles, single, __FILE__]))
      end

      it 'resolves the folder of each bundle each time a command adds sources, not for each option declared' do
        # Not single files: `config.rb` is also resolved as the file of its options
        paths = BundleRegistry.instance.names.map { |name| BundleRegistry.instance[name] }.select(&:bundle?).map(&:path)
        Dir.mktmpdir do |home|
          2.times do
            calls = resolved { Cli::Runner.new(%w[config echo x --version-check-days=0], main_folder: home, config_file: nil).run_with_result }
            # Folder of the gem, folders of option `plugin.folder`
            expect(calls.tally.slice(*paths).values).to(all(be <= 3).and(have_attributes(size: paths.size)))
          end
        end
      end
    end

    describe 'permissions of a plugin folder' do
      # Real path: the messages give the path of the file found (macOS: temporary folders are links)
      let(:plugins) { File.join(File.realpath(folder), 'plugins') }

      before do
        FileUtils.mkdir_p(plugins)
        File.chmod(0o755, plugins)
        bundle = write_bundle(plugins, 'spec_bundle_safe')
        File.chmod(0o755, bundle)
        Dir.glob('*', base: bundle).each { |file| File.chmod(0o644, File.join(bundle, file)) }
        File.chmod(0o644, write_single(plugins, 'spec_bundle_single'))
      end

      # @param security [Symbol, nil] Security level of the plugin folder, `:low` for a folder of option `plugin.folder`
      def scan_plugins(security: :low)
        registry.add_source(plugins, security: security)
        registry.scan
      end

      it 'uses a folder and plugins that only the current user can write' do
        scan_plugins
        expect(registry.names.to_h { |name| [name, registry.unavailable_reason(name)] }).to(eq({spec_bundle_safe: nil, spec_bundle_single: nil}))
      end

      it 'does not use a folder that the group or others can write, with the command to fix it' do
        skip('no POSIX permissions on Windows: not checked') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        [0o775, 0o777].each do |mode|
          File.chmod(mode, plugins)
          registry = described_class.send(:new, builtin: false)
          registry.add_source(plugins, security: :low)
          registry.scan
          expect(registry.names).to(be_empty, mode.to_s(8))
        end
        expect(warnings).to(include("Plugin folder #{plugins} is not used: #{plugins} is writable by group or others: execute: chmod go-w #{plugins}"))
      end

      it 'makes a plugin unavailable when the group or others can write one of its files, with the command to fix it' do
        skip('no POSIX permissions on Windows: not checked') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        bundle = File.join(plugins, 'spec_bundle_safe')
        File.chmod(0o666, File.join(bundle, 'commands.rb'))
        File.chmod(0o664, File.join(plugins, 'spec_bundle_single.rb'))
        scan_plugins
        expect(registry.unavailable_reason(:spec_bundle_safe)).to(eq("#{bundle}/commands.rb is writable by group or others: execute: chmod -R go-w #{bundle}"))
        expect(registry.unavailable_reason(:spec_bundle_single)).to(eq("#{plugins}/spec_bundle_single.rb is writable by group or others: execute: chmod go-w #{plugins}/spec_bundle_single.rb"))
        expect { registry.require_code(:spec_bundle_safe, 'commands.rb') }.to(raise_error(BundleRegistry::Unavailable, /writable by group or others/))
      end

      it 'refuses a file of another user, accepts one of root' do
        skip('no POSIX permissions on Windows: not checked') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        manifest = File.join(plugins, 'spec_bundle_safe', described_class::MANIFEST)
        allow(File).to(receive(:stat).and_call_original)
        allow(File).to(receive(:stat).with(manifest).and_return(instance_double(File::Stat, uid: Process.uid + 1, mode: 0o100644)))
        allow(File).to(receive(:stat).with(File.join(plugins, 'spec_bundle_single.rb')).and_return(instance_double(File::Stat, uid: 0, mode: 0o100644)))
        scan_plugins
        expect(registry.unavailable_reason(:spec_bundle_safe)).to(match(/\A#{Regexp.escape(manifest)} is owned by .+, not by .+ or root: execute: sudo chown -R /))
        expect(registry.unavailable_reason(:spec_bundle_single)).to(be_nil)
      end

      it 'does not check a folder without security level (the gem), nor on Windows' do
        File.chmod(0o777, plugins)
        scan_plugins(security: nil)
        expect(registry.names).to(eq(%i[spec_bundle_safe spec_bundle_single]))
        registry = described_class.send(:new, builtin: false)
        allow(Environment.instance).to(receive(:os).and_return(Environment::OS_WINDOWS))
        registry.add_source(plugins, security: :low)
        registry.scan
        expect(registry.unavailable_reason(:spec_bundle_safe)).to(be_nil)
      end
    end

    describe 'loading' do
      it 'loads a file of a bundle and gets its constant' do
        write_bundle(folder, 'spec_bundle_two')
        scan(folder)
        expect(registry.load_constant(:spec_bundle_two, 'commands.rb', 'Commands')).to(be(Aspera::Plugins::SpecBundleTwo::Commands))
      end

      it 'loads the code of a bundle only on use' do
        write_bundle(folder, 'spec_bundle_two', code: "raise 'code of the bundle loaded'")
        scan(folder)
        expect { registry.require_code(:spec_bundle_two, 'commands.rb') }.to(raise_error(RuntimeError, 'code of the bundle loaded'))
      end

      it 'refuses to load a bundle with a missing gem, that is still listed' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'gems' => %w[json aspera_spec_missing_gem]}, code: "raise 'code of the bundle loaded'")
        scan(folder)
        expect(registry.names).to(include(:spec_bundle_two))
        expect(registry.unavailable_reason(:spec_bundle_two)).to(be_nil)
        expect { registry.require_code(:spec_bundle_two, 'commands.rb') }
          .to(raise_error(described_class::Unavailable, 'plugin spec_bundle_two requires gem aspera_spec_missing_gem: gem install aspera_spec_missing_gem'))
      end

      describe '.require_bundle' do
        before { allow(described_class).to(receive(:instance).and_return(registry)) }

        it 'loads the code of a dependency installed in another plugin folder, before the class that uses it' do
          library = write_bundle(other, 'spec_bundle_lib', manifest: {'commands' => false}, code: nil)
          write_bundle_file(library, 'shared.rb', 'module Shared; def self.value = :shared; end')
          write_bundle(folder, 'spec_bundle_user', manifest: {'depends' => %w[spec_bundle_lib]},
            code: "Aspera::BundleRegistry.require_bundle(:spec_bundle_lib, 'shared.rb')\nraise 'not loaded' unless Aspera::Plugins::SpecBundleLib::Shared.value.eql?(:shared)")
          scan(folder, other)
          expect(registry.load_constant(:spec_bundle_user, 'commands.rb', 'Commands')).to(be(Aspera::Plugins::SpecBundleUser::Commands))
        end

        it 'refuses an unavailable dependency, with the reason, and an unknown one' do
          write_bundle(other, 'spec_bundle_lib', manifest: {'commands' => false, 'depends' => %w[spec_bundle_none]}, code: nil)
          scan(folder, other)
          expect { described_class.require_bundle('spec_bundle_lib', 'shared.rb') }
            .to(raise_error(described_class::Unavailable, 'plugin spec_bundle_lib is unavailable: dependency spec_bundle_none is missing'))
          expect { described_class.require_bundle(:spec_bundle_unknown, 'shared.rb') }.to(raise_error(EntityNotFound, /plugin not found: spec_bundle_unknown/))
        end
      end

      describe 'deprecation of an option of a bundle' do
        before { allow(described_class).to(receive(:instance).and_return(registry)) }

        # @param manifest [Hash]   Fields added to the manifest of the bundle
        # @param last     [String] `last` of the deprecation of its option
        # @return [Cli::Option::Value] Option `spec_old` of the bundle, declared on a parser
        def declared_option(manifest, last)
          bundle = write_bundle(folder, 'spec_bundle_dep', manifest: manifest, code: nil)
          write_bundle_file(bundle, 'commands.rb', <<~RUBY)
            class Commands < Aspera::Cli::Plugins::Base
              option :spec_old, description: 'Old option', deprecation: {last: '#{last}', message: 'use --spec-new'}
            end
          RUBY
          scan(folder)
          parser = Cli::Parser.new('test', [])
          registry.load_constant(:spec_bundle_dep, 'commands.rb', 'Commands').option_specs[:spec_old].declare_on(parser)
          parser.declared_options[:spec_old]
        end

        it 'is relative to the version of a bundle released apart from the gem: message with the name and version of the plugin' do
          expect(declared_option({'version' => '1.2.0'}, '1.1.0').deprecation.to_s).to(eq('deprecated after spec_bundle_dep 1.1.0: use --spec-new'))
        end

        it 'refuses a last version that is not older than the version of the bundle' do
          expect { declared_option({'version' => '1.2.0'}, '1.2.0') }.to(raise_error(AssertError, /of plugin spec_bundle_dep, before 1.2.0/))
        end

        it 'is relative to the version of the gem for a bundle without version, as the bundles of the gem' do
          expect(declared_option({}, '4.27.0').deprecation.to_s).to(eq('deprecated after 4.27.0: use --spec-new'))
        end
      end

      it 'loads a bundle whose gems are installed' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'gems' => %w[json]})
        scan(folder)
        expect { registry.require_code(:spec_bundle_two, 'commands.rb') }.not_to(raise_error)
      end

      it 'refuses to load an unavailable bundle, with the reason' do
        write_bundle(folder, 'spec_bundle_two', manifest: {'depends' => %w[spec_bundle_none]}, code: "raise 'code of the bundle loaded'")
        scan(folder)
        expect { registry.require_code(:spec_bundle_two, 'commands.rb') }
          .to(raise_error(described_class::Unavailable, 'plugin spec_bundle_two is unavailable: dependency spec_bundle_none is missing'))
      end

      it 'checks the security level of the source before loading any file' do
        write_bundle(folder, 'spec_bundle_two', code: "raise 'code of the bundle loaded'")
        File.write(File.join(folder, 'spec_bundle_two', 'other.rb'), "raise 'other code loaded'\n")
        checks = []
        check = lambda do |level, what|
          checks.push([level, what])
          raise Error, 'refused'
        end
        registry.security_checks(allowed: ->(_level) { true }, check: check)
        registry.add_source(folder, security: :low)
        registry.scan
        expect { registry.require_code(:spec_bundle_two, 'commands.rb') }.to(raise_error(Error, 'refused'))
        expect { registry.load_constant(:spec_bundle_two, 'other.rb', 'Other') }.to(raise_error(Error, 'refused'))
        expect(checks).to(eq([[:low, 'plugin spec_bundle_two']] * 2))
      end

      it 'requires a file for a bundle and none for a single file' do
        write_single(folder, 'spec_bundle_one')
        write_bundle(folder, 'spec_bundle_two')
        scan(folder)
        expect { registry.require_code(:spec_bundle_two) }.to(raise_error(AssertError))
        expect { registry.require_code(:spec_bundle_one, 'commands.rb') }.to(raise_error(AssertError))
        expect { registry.require_code(:spec_bundle_none) }.to(raise_error(EntityNotFound, /plugin not found: spec_bundle_none/))
      end
    end
  end

  module Cli
    module Plugins
      RSpec.describe(Factory) do
        include BundleRegistrySpecHelper

        subject(:factory) { described_class.send(:new, registry: registry) }

        let(:registry) { BundleRegistry.send(:new, builtin: false) }
        let(:folder) { Dir.mktmpdir }

        before { allow(Log.log).to(receive(:warn)) }

        after do
          Security.instance.reset
          FileUtils.rm_rf(folder)
          remove_spec_constants
        end

        def scan
          factory.add_lookup_folder(folder, security: :low)
          factory.add_plugins_from_lookup_folders
        end

        it 'lists the available plugins with commands, without loading the code of bundles' do
          write_single(folder, 'spec_bundle_one')
          write_bundle(folder, 'spec_bundle_two', code: "raise 'code of the bundle loaded'")
          write_bundle(folder, 'spec_bundle_gem', manifest: {'gems' => %w[aspera_spec_missing_gem]})
          write_bundle(folder, 'spec_bundle_agent', manifest: {'commands' => false}, code: nil)
          write_bundle(folder, 'spec_bundle_bad', manifest: {'depends' => %w[spec_bundle_none]})
          scan
          expect(factory.plugin_list).to(eq(%i[spec_bundle_one spec_bundle_two]))
        end

        it 'leaves out of the list a bundle with a missing gem, so that loading every class works, and gives the reason' do
          write_single(folder, 'spec_bundle_one')
          write_bundle(folder, 'spec_bundle_gem', manifest: {'gems' => %w[aspera_spec_missing_gem]}, code: "raise 'code of the bundle loaded'")
          write_bundle(folder, 'spec_bundle_dep', manifest: {'depends' => %w[spec_bundle_none]})
          write_bundle(folder, 'spec_bundle_agent', manifest: {'commands' => false}, code: nil)
          scan
          expect(factory.plugin_list.map { |name| factory.plugin_class(name) }).to(eq([SpecBundleOne]))
          expect(factory.unavailable_plugins).to(eq(
            spec_bundle_dep: 'plugin spec_bundle_dep is unavailable: dependency spec_bundle_none is missing',
            spec_bundle_gem: 'plugin spec_bundle_gem requires gem aspera_spec_missing_gem: gem install aspera_spec_missing_gem'
          ))
        end

        it 'gives the class of a single file, with its plugin name' do
          path = write_single(folder, 'spec_bundle_one')
          scan
          klass = factory.plugin_class(:spec_bundle_one)
          expect(klass).to(be(SpecBundleOne))
          expect(klass).to(have_attributes(plugin_name: 'spec_bundle_one', application_name: 'SpecBundleOne'))
          expect(factory.describe(:spec_bundle_one)[:path]).to(eq(path))
        end

        it 'gives the class Commands of a bundle, with its plugin name' do
          bundle = write_bundle(folder, 'spec_bundle_two')
          scan
          klass = factory.plugin_class(:spec_bundle_two)
          expect(klass).to(be(Aspera::Plugins::SpecBundleTwo::Commands))
          expect(klass).to(have_attributes(plugin_name: 'spec_bundle_two', application_name: 'SpecBundleTwo'))
          expect(factory.describe(:spec_bundle_two)[:path]).to(eq(bundle))
        end

        it 'refuses to load a bundle with a missing gem' do
          write_bundle(folder, 'spec_bundle_gem', manifest: {'gems' => %w[aspera_spec_missing_gem]})
          scan
          expect { factory.plugin_class(:spec_bundle_gem) }.to(raise_error(Cli::Error, /gem install aspera_spec_missing_gem/))
        end

        it 'does not give a bundle without commands, or an unavailable bundle' do
          write_bundle(folder, 'spec_bundle_agent', manifest: {'commands' => false}, code: nil)
          write_bundle(folder, 'spec_bundle_bad', manifest: {'unknown' => 1})
          write_bundle(folder, 'spec_bundle_dep', manifest: {'depends' => %w[spec_bundle_none]})
          scan
          expect { factory.plugin_class(:spec_bundle_agent) }.to(raise_error(NoSuchElement, /plugin not found: spec_bundle_agent/))
          expect { factory.plugin_class(:spec_bundle_bad) }.to(raise_error(NoSuchElement, /plugin not found: spec_bundle_bad/))
          expect { factory.plugin_class(:spec_bundle_dep) }.to(raise_error(Cli::Error, /plugin spec_bundle_dep is unavailable: dependency spec_bundle_none is missing/))
        end

        it 'makes the runner give the reason when the command names a plugin that cannot be loaded, not an unknown command' do
          write_bundle(folder, 'spec_bundle_gem', manifest: {'gems' => %w[aspera_spec_missing_gem]})
          write_bundle(folder, 'spec_bundle_dep', manifest: {'depends' => %w[spec_bundle_none]})
          scan
          allow(Plugins::Factory).to(receive(:instance).and_return(factory))
          {
            'spec_bundle_gem' => /plugin spec_bundle_gem requires gem aspera_spec_missing_gem: gem install aspera_spec_missing_gem/,
            'spec_bundle_dep' => /plugin spec_bundle_dep is unavailable: dependency spec_bundle_none is missing/
          }.each do |name, message|
            runner = Cli::Runner.new([name])
            allow(runner).to(receive(:init_agents_and_options))
            allow(runner.context.plugin_environment).to(receive_messages(add_lookup_folders: nil, check_updates: nil))
            allow(runner.context.update_checker).to(receive(:check_gem))
            allow(runner.context).to(receive(:options).and_return(instance_double(Cli::Parser, command_or_arg_empty?: false)))
            # Options of the mounts of config and of the service transfer
            allow(Config).to(receive(:declare_options))
            allow(runner.context).to(receive(:transfer))
            allow(runner.context.options).to(receive(:next_arguments?)) { |values| values.eql?([name]) }
            expect { runner.run_with_result }.to(raise_error(Cli::Error, message))
          end
        end

        it 'looks up the user folders, then the bundles of the gem, then the single files of the gem' do
          gem_bundles = File.join(folder, 'gem_bundles')
          registry.add_source(gem_bundles)
          factory.add_lookup_folder(Config.gem_plugins_folder)
          factory.add_lookup_folder(folder, security: :low)
          expect(factory.lookup_folders).to(eq([folder, gem_bundles, Config.gem_plugins_folder]))
        end
      end

      RSpec.describe(Base) do
        it 'gives a plugin name from the class name when not set by the factory' do
          expect(Config.plugin_name).to(eq('config'))
          stub_const('Aspera::Plugins::SpecBundleName::Commands', Class.new(described_class))
          expect(Aspera::Plugins::SpecBundleName::Commands.plugin_name).to(eq('spec_bundle_name'))
        end
      end
    end
  end
end
