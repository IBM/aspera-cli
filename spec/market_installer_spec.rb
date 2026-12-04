# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Installation of plugins of markets (`Market::Installer`): plan with dependencies, refusals, receipt, lock of the plugin folder;
# markets in a folder, in an archive, and on a fake GitHub API (no network).

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/market/installer'
require_relative '../lib/aspera/market/pack'
require_relative '../lib/aspera/market/source'
require_relative '../lib/aspera/cli/test_kit'
require 'base64'
require 'digest'
require 'fileutils'
require 'rubygems/package'
require 'stringio'
require 'tmpdir'
require 'yaml'
require 'zlib'

module Aspera
  RSpec.describe(Market::Installer) do
    include BundleRegistrySpecHelper
    include Cli::TestKit

    let(:public_folder) { Dir.mktmpdir }
    let(:other_folder) { Dir.mktmpdir }
    let(:target) { Dir.mktmpdir }
    let(:registry) do
      BundleRegistry.send(:new, builtin: false).tap do |registry|
        registry.add_source(target)
        registry.scan
      end
    end
    let(:markets) { {'public' => Market::Folder.new(public_folder), 'other' => Market::Folder.new(other_folder)} }
    let(:declarations) { {'public' => {'url' => public_folder}, 'other' => {'url' => other_folder}} }

    # @return [Market::Installer] Installer in the target folder, with the markets `public` and `other`
    def installer(sources = markets) = described_class.new(markets: sources, declarations: declarations, folder: target, registry: registry, reserved: %i[node])

    # @param folder  [String] Folder of the market
    # @param name    [String] Name of the market (index)
    # @param plugins [Hash{String => Hash}] Fields of the manifest of each bundle
    def write_market(folder, name, plugins)
      File.write(File.join(folder, Market::INDEX), {'name' => name, 'title' => "Market #{name}"}.to_yaml)
      plugins.each do |plugin, fields|
        manifest = {'name' => plugin, 'title' => "Product #{plugin}", 'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => true}.merge(fields)
        write_bundle(folder, plugin, manifest: manifest.to_yaml)
      end
      Market::Folder.new(folder).write_index
    end

    # @param steps [Array<Market::Installer::Step>] Plan
    # @return [Array<Array>] Name, market, version and action of each step
    def summary(steps) = steps.map { |step| [step.name, step.market, step.version, step.action] }

    before do
      write_market(public_folder, 'public', {'lib' => {'commands' => false, 'gems' => ['spec-no-such-gem']}, 'chat' => {'depends' => ['lib'], 'version' => '1.2.0'}, 'future' => {'engine' => '>= 99'}})
      File.write(File.join(public_folder, 'chat', '.rubocop.yml'), 'hidden')
      write_market(other_folder, 'other', {'video' => {'depends' => [{'name' => 'public/lib', 'version' => '~> 1.0'}]}, 'chat' => {}})
    end

    after do
      [public_folder, other_folder, target].each { |folder| FileUtils.rm_rf(folder) }
      remove_spec_constants
    end

    it 'installs a plugin and its dependency, with their receipt, without hidden files' do
      steps = installer.plan('public/chat')
      expect(summary(steps)).to(eq([['lib', 'public', '1.0.0', :install], ['chat', 'public', '1.2.0', :install]]))
      installer.install(steps)
      expect(Dir.children(File.join(target, 'chat')).sort).to(eq(%w[.origin.yaml commands.rb plugin.yaml]))
      receipt = Market::Receipt.read(File.join(target, 'chat'))
      expect(receipt.slice('market', 'url', 'version')).to(eq({'market' => 'public', 'url' => public_folder, 'version' => '1.2.0'}))
      expect(receipt['files']).to(eq({
        'commands.rb' => Digest::SHA256.file(File.join(public_folder, 'chat', 'commands.rb')).hexdigest,
        'plugin.yaml' => Digest::SHA256.file(File.join(public_folder, 'chat', 'plugin.yaml')).hexdigest
      }))
      expect(Time.iso8601(receipt['installed'])).to(be_within(60).of(Time.now))
      expect(Dir.children(target).sort).to(eq(%w[.install.lock chat lib]))
      expect(installer.missing_gems(steps)).to(eq(['spec-no-such-gem']))
    end

    it 'finds a plugin in the only market that has it, and refuses a plugin in several markets, or in none' do
      expect(summary(installer.plan('video')).map(&:first)).to(eq(%w[lib video]))
      expect { installer.plan('chat') }.to(raise_error(Error, 'plugin chat is in several markets: public, other: use <MARKET>/chat'))
      expect { installer.plan('nothing') }.to(raise_error(Error, 'no market has plugin nothing'))
      expect { installer.plan('nowhere/chat') }.to(raise_error(Error, 'market nowhere is not declared: declared: public, other'))
    end

    it 'takes a dependency in the market named by the dependency (name of its index), or keeps it if registered in a version that meets the requirement' do
      expect(summary(installer.plan('other/video'))).to(eq([['lib', 'public', '1.0.0', :install], ['video', 'other', '1.0.0', :install]]))
      installer.install(installer.plan('public/lib'))
      registry.scan
      expect(summary(installer.plan('other/video'))).to(eq([['lib', 'public', '1.0.0', :keep], ['video', 'other', '1.0.0', :install]]))
    end

    it 'refuses a plugin not compatible with the engine, a dependency in a version that is not met, a name of a plugin of the gem' do
      expect { installer.plan('public/future') }.to(raise_error(Error, /\Aplugin future 1.0.0 requires plugin API >= 99, engine provides \d/))
      write_market(other_folder, 'other', {'video' => {'depends' => [{'name' => 'public/lib', 'version' => '>= 2'}]}})
      expect { installer.plan('other/video') }.to(raise_error(Error, 'video requires lib >= 2, market public has 1.0.0'))
      write_market(public_folder, 'public', {'node' => {}})
      expect { installer.plan('public/node') }.to(raise_error(Error, 'node is the name of a built-in plugin'))
    end

    it 'does not change a bundle without receipt, or installed from another market, and replaces another version of the same market' do
      write_bundle(target, 'chat', manifest: {'title' => 'Mine'})
      expect { installer.plan('public/chat') }.to(raise_error(Error, %r{/chat exists, not installed from a market: not changed\z}))
      expect(YAML.safe_load(File.read(File.join(target, 'chat', 'plugin.yaml')))['title']).to(eq('Mine'))
      FileUtils.rm_rf(File.join(target, 'chat'))
      installer.install(installer.plan('other/chat'))
      expect { installer.plan('public/chat') }.to(raise_error(Error, %r{/chat is installed from market other, not from public: not changed\z}))
      expect(summary(installer.plan('other/chat')).last.last).to(eq(:keep))
      write_market(other_folder, 'other', {'chat' => {'version' => '1.5.0'}})
      steps = installer.install(installer.plan('other/chat'))
      expect(summary(steps)).to(eq([['chat', 'other', '1.5.0', :replace]]))
      expect(Market::Receipt.read(File.join(target, 'chat'))['version']).to(eq('1.5.0'))
      expect(Dir.children(target).sort).to(eq(%w[.install.lock chat]))
    end

    it 'refuses a plugin of the same name in another plugin folder' do
      other_plugins = Dir.mktmpdir
      write_bundle(other_plugins, 'chat')
      registry.add_source(other_plugins)
      registry.scan
      expect { installer.plan('public/chat') }.to(raise_error(Error, "plugin chat exists in #{other_plugins}: not installed in #{target}"))
    ensure
      FileUtils.rm_rf(other_plugins)
    end

    it 'waits for the lock of the plugin folder held by another installation, then keeps what it installed' do
      steps = installer.plan('public/lib')
      File.open(File.join(target, described_class::LOCK_FILE), File::RDWR | File::CREAT) do |lock|
        lock.flock(File::LOCK_EX)
        thread = Thread.new { installer.install(steps) }
        sleep(0.5)
        expect(thread).to(be_alive)
        expect(File.exist?(File.join(target, 'lib'))).to(be(false))
        # The other installation installs the plugin, then releases the lock
        FileUtils.cp_r(File.join(public_folder, 'lib'), File.join(target, 'lib'))
        Market::Receipt.write(File.join(target, 'lib'), {'market' => 'public', 'version' => '1.0.0'})
        lock.flock(File::LOCK_UN)
        expect(summary(thread.value)).to(eq([['lib', 'public', '1.0.0', :keep]]))
      end
    end

    describe '#family_plan' do
      before do
        File.write(File.join(public_folder, Market::INDEX), {'name' => 'public', 'title' => 'Market public', 'families' => [{'name' => 'teamwork', 'title' => 'Collaboration'}, {'name' => 'empty', 'title' => 'Empty'}]}.to_yaml)
        write_bundle(public_folder, 'video', manifest: {'name' => 'video', 'title' => 'Video', 'version' => '2.0.0', 'engine' => '~> 1.0', 'families' => ['teamwork']}.to_yaml)
        manifest_file = File.join(public_folder, 'chat', 'plugin.yaml')
        File.write(manifest_file, YAML.safe_load(File.read(manifest_file)).merge('families' => ['teamwork']).to_yaml)
        Market::Folder.new(public_folder).write_index
      end

      it 'installs the plugins of a family and their dependencies' do
        steps = installer.install(installer.family_plan('teamwork'))
        expect(summary(steps)).to(eq([['lib', 'public', '1.0.0', :install], ['chat', 'public', '1.2.0', :install], ['video', 'public', '2.0.0', :install]]))
        expect(Dir.children(target).sort).to(eq(%w[.install.lock chat lib video]))
        expect(summary(installer.family_plan('public/teamwork')).map(&:last)).to(eq(%i[keep keep keep]))
      end

      it 'installs nothing if a plugin of the family cannot be installed' do
        manifest_file = File.join(public_folder, 'future', 'plugin.yaml')
        File.write(manifest_file, YAML.safe_load(File.read(manifest_file)).merge('families' => ['teamwork']).to_yaml)
        Market::Folder.new(public_folder).write_index
        expect { installer.family_plan('teamwork') }.to(raise_error(Error, /\Aplugin future 1.0.0 requires plugin API >= 99/))
        expect(File.exist?(target) && Dir.children(target)).to(be_empty)
      end

      it 'refuses a family not declared, or without plugin' do
        expect { installer.family_plan('nothing') }.to(raise_error(Error, 'no market has family nothing'))
        expect { installer.family_plan('other/teamwork') }.to(raise_error(Error, 'market other has no family teamwork'))
        expect { installer.family_plan('empty') }.to(raise_error(Error, 'family empty of market public has no plugin'))
      end
    end

    describe "pack (#{Market::Pack})" do
      let(:pack) { File.join(other_folder, 'pack.tgz') }

      # Gems of the plugins: not downloaded (no network)
      before { allow(Market::Pack).to(receive(:fetch_gems).and_return([])) }

      # @return [Market::Installer] Installer for another host (pack): no folder, no registry
      def packer(engine = Cli::Info::PLUGIN_API_VERSION) = Market::Installer.new(markets: markets, folder: nil, registry: nil, reserved: %i[node], engine: engine)

      it 'packs plugins of several markets with their dependencies, a market itself, from which they are installed' do
        planner = packer
        steps = planner.plan('other/video')
        sha256 = Market::Pack.write(pack, steps: steps, installer: planner, markets: markets)
        expect(sha256).to(eq(Digest::SHA256.file(pack).hexdigest))
        archive = Market::Archive.new(pack, sha256: sha256)
        index = archive.index
        expect(index.slice('name', 'title')).to(eq({'name' => 'public', 'title' => 'Pack of Market public, Market other'}))
        expect(index['plugins'].map { |plugin| plugin['name'] }).to(eq(%w[lib video]))
        expect(index['plugins'].last['depends']).to(eq([{'name' => 'lib', 'version' => '~> 1.0'}]))
        extracted = archive.extracted.folder
        sums = File.read(File.join(extracted, Market::Pack::SUMS)).lines.to_h { |line| line.chomp.split('  ', 2).reverse }
        expect(sums.keys).to(eq(['lib/commands.rb', 'lib/plugin.yaml', 'market.yaml', 'video/commands.rb', 'video/plugin.yaml']))
        sums.each { |path, sum| expect(Digest::SHA256.file(File.join(extracted, path)).hexdigest).to(eq(sum)) }
        declarations['offline'] = {'url' => pack}
        offline = installer({'offline' => archive})
        expect(summary(offline.install(offline.plan('video')))).to(eq([['lib', 'offline', '1.0.0', :install], ['video', 'offline', '1.0.0', :install]]))
        expect(Market::Receipt.read(File.join(target, 'video'))['url']).to(eq(pack))
      ensure
        archive&.cleanup
      end

      it 'includes the dependencies registered on this host, and refuses a plugin not compatible with the plugin API of the target' do
        installer.install(installer.plan('public/lib'))
        expect(summary(packer.plan('public/chat')).map(&:last)).to(eq(%i[install install]))
        expect { packer('0.9').plan('public/chat') }.to(raise_error(Error, 'plugin chat 1.2.0 requires plugin API ~> 1.0, engine provides 0.9'))
      end
    end

    it 'installs from a market in an archive' do
      pack = File.join(other_folder, 'pack.tgz')
      File.open(pack, 'wb') do |file|
        Zlib::GzipWriter.wrap(file) do |gzip|
          Gem::Package::TarWriter.new(gzip) do |tar|
            Dir.glob('**/*', base: public_folder).select { |name| File.file?(File.join(public_folder, name)) }.each do |name|
              content = File.read(File.join(public_folder, name))
              tar.add_file_simple(name, 0o644, content.bytesize) { |io| io.write(content) }
            end
          end
        end
      end
      archive = Market::Archive.new(pack)
      steps = installer({'public' => archive}).install(installer({'public' => archive}).plan('public/chat'))
      expect(summary(steps).map(&:last)).to(eq(%i[install install]))
      expect(File.read(File.join(target, 'chat', 'commands.rb'))).to(eq(File.read(File.join(public_folder, 'chat', 'commands.rb'))))
    ensure
      archive&.cleanup
    end

    it 'installs from a market on GitHub, the commit in the receipt' do
      commit = 'a1b2c3d4e5f60718293a4b5c6d7e8f9012345678'
      top = "owner-repo-#{commit[0, 7]}"
      io = StringIO.new(''.b)
      gzip = Zlib::GzipWriter.new(io)
      Gem::Package::TarWriter.new(gzip) do |tar|
        Dir.glob('**/*', base: public_folder).select { |name| File.file?(File.join(public_folder, name)) }.each do |name|
          content = File.read(File.join(public_folder, name))
          tar.add_file_simple("#{top}/#{name}", 0o644, content.bytesize) { |file| file.write(content) }
        end
      end
      gzip.finish
      index = File.read(File.join(public_folder, Market::INDEX))
      http_answers do |request|
        case request.path
        when '/repos/owner/repo/commits' then [{'sha' => commit}]
        when '/repos/owner/repo/contents/market.yaml' then {'type' => 'file', 'encoding' => 'base64', 'content' => Base64.encode64(index)}
        when "/repos/owner/repo/tarball/#{commit}" then http_response(nil, status: 302, headers: {'Location' => 'https://codeload.example.com/archive.tgz'})
        when '/archive.tgz' then http_response(io.string, headers: {'Content-Type' => 'application/x-gzip'})
        end
      end
      github = Market::Github.new('https://github.com/owner/repo')
      declarations['public'] = {'url' => 'https://github.com/owner/repo', 'ref' => 'main'}
      installer({'public' => github}).install(installer({'public' => github}).plan('chat'))
      expect(Market::Receipt.read(File.join(target, 'chat')).slice('market', 'url', 'ref', 'commit'))
        .to(eq({'market' => 'public', 'url' => 'https://github.com/owner/repo', 'ref' => 'main', 'commit' => commit}))
      expect(File.exist?(File.join(target, 'lib', 'plugin.yaml'))).to(be(true))
    ensure
      github&.cleanup
    end
  end
end
