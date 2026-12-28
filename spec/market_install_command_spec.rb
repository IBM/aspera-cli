# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `config plugins install`, with `ascli` in another process: plugins of a folder market installed in a plugin folder,
# then `config plugins list` and `show` give the market of their receipt.

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/cli/info'
require_relative '../lib/aspera/cli/version'
require_relative '../lib/aspera/market/archive'
require_relative '../lib/aspera/market/folder'
require_relative '../lib/aspera/market/receipt'
require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'rubygems/package'
require 'rbconfig'
require 'tmpdir'
require 'yaml'
require 'zlib'

module Aspera
  RSpec.describe('config plugins install') do
    include BundleRegistrySpecHelper

    let(:source_root) { File.expand_path('..', __dir__) }
    let(:root) { Dir.mktmpdir }
    let(:home) { File.join(root, 'home') }
    let(:market) { File.join(root, 'market') }
    let(:plugins) { File.join(root, 'plugins') }

    # @param args [Array<String>] Arguments of `ascli`; the market `public` and the plugin folder are declared
    # @return [Array(String, String, Integer)] Standard output, error output, exit status
    def ascli(*args, folder: plugins)
      cmd = [RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Cli::Info::CMD_NAME), *args,
        "--plugin.market.public.url=#{market}", "--plugin.folder=#{folder}", '--version-check-days=0', '--format=json']
      output, error, status = Open3.capture3({'ASCLI_HOME' => home}, *cmd)
      [output, error, status.exitstatus]
    end

    before do
      FileUtils.mkdir_p([home, market, plugins], mode: 0o755)
      File.write(File.join(market, 'market.yaml'), {'name' => 'public', 'title' => 'Public'}.to_yaml)
      write_bundle(market, 'spec_bundle_lib', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => false, 'gems' => ['spec-bundle-no-such-gem']}, code: nil)
      write_bundle(market, 'spec_bundle_chat', manifest: {'version' => '1.2.0', 'engine' => '~> 1.0', 'depends' => ['spec_bundle_lib']})
      Market::Folder.new(market).write_index
    end

    after { FileUtils.rm_rf(root) }

    it 'installs a plugin and its dependency, then list gives source market and the market, and show the receipt' do
      output, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).map { |row| row.values_at('name', 'market', 'version', 'action') })
        .to(eq([%w[spec_bundle_lib public 1.0.0 install], %w[spec_bundle_chat public 1.2.0 install]]))
      expect(error).to(match(/Plugins need gems: spec-bundle-no-such-gem: execute: .*install .*spec-bundle-no-such-gem/))
      output, error, status = ascli('config', 'plugins', 'list', '--fields=plugin,version,source,market')
      expect(status).to(eq(0), error)
      rows = JSON.parse(output).select { |row| row['source'].eql?('market') }
      expect(rows).to(eq([
        {'plugin' => 'spec_bundle_chat', 'version' => '1.2.0', 'source' => 'market', 'market' => 'public'},
        {'plugin' => 'spec_bundle_lib', 'version' => '1.0.0', 'source' => 'market', 'market' => 'public'}
      ]))
      output, error, status = ascli('config', 'plugins', 'show', 'spec_bundle_chat')
      expect(status).to(eq(0), error)
      expect(JSON.parse(output)).to(include('source' => 'market', 'market' => 'public', 'url' => market, 'commit' => nil))
      expect(JSON.parse(output)['installed']).to(match(/\A\d{4}-\d\d-\d\dT/))
    end

    it 'shows what would be installed with option dry_run, and warns for a folder not in option plugin.folder' do
      output, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins, '--dry-run=yes', folder: home)
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).map { |row| row['action'] }).to(eq(%w[install install]))
      expect(Dir.children(plugins)).to(be_empty)
      expect(error).to(include("Folder #{File.realpath(plugins)} is not in option plugin.folder: its plugins are not used").or(include("Folder #{plugins} is not in option plugin.folder")))
    end

    it 'installs a family, all or nothing' do
      File.write(File.join(market, 'market.yaml'), {'name' => 'public', 'title' => 'Public', 'families' => [{'name' => 'teamwork', 'title' => 'Collaboration'}]}.to_yaml)
      write_bundle(market, 'spec_bundle_chat', manifest: {'version' => '1.2.0', 'engine' => '~> 1.0', 'depends' => ['spec_bundle_lib'], 'families' => ['teamwork']})
      write_bundle(market, 'spec_bundle_future', manifest: {'version' => '1.0.0', 'engine' => '>= 99', 'families' => ['teamwork']})
      Market::Folder.new(market).write_index
      _, error, status = ascli('config', 'plugins', 'family', 'install', 'teamwork', plugins)
      expect(status).not_to(eq(0))
      expect(error).to(include('plugin spec_bundle_future 1.0.0 requires plugin API >= 99'))
      expect(Dir.children(plugins)).to(be_empty)
      FileUtils.rm_rf(File.join(market, 'spec_bundle_future'))
      Market::Folder.new(market).write_index
      output, error, status = ascli('config', 'plugins', 'family', 'install', 'public/teamwork', plugins)
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).map { |row| row['name'] }).to(eq(%w[spec_bundle_lib spec_bundle_chat]))
    end

    describe 'uninstall' do
      before do
        File.write(File.join(market, 'spec_bundle_chat', 'commands.rb'), <<~RUBY)
          module Aspera
            module Plugins
              module SpecBundleChat
                class Commands < Aspera::Cli::Plugins::Base
                  option :chat_token, description: 'Token of the chat'
                end
              end
            end
          end
        RUBY
        Market::Folder.new(market).write_index
        _, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
        expect(status).to(eq(0), error)
      end

      it 'refuses a plugin needed by another one, a plugin not installed from a market, an unknown plugin' do
        _, error, status = ascli('config', 'plugins', 'uninstall', 'spec_bundle_lib')
        expect([status, error]).to(match([1, /Plugin spec_bundle_lib is needed by: spec_bundle_chat: not removed/]))
        write_bundle(plugins, 'spec_bundle_mine')
        _, error, status = ascli('config', 'plugins', 'uninstall', 'spec_bundle_mine')
        expect([status, error]).to(match([1, /Plugin spec_bundle_mine is not installed from a market \(no receipt in .*\): not removed/]))
        expect(File.exist?(File.join(plugins, 'spec_bundle_mine', 'plugin.yaml'))).to(be(true))
        _, error, status = ascli('config', 'plugins', 'uninstall', 'spec_bundle_nothing')
        expect([status, error]).to(match([4, /spec_bundle_nothing: not found/]))
      end

      it 'removes a plugin, and lists what it leaves: default preset, options in presets, vault entries, cache' do
        File.write(File.join(home, 'config.yaml'), {
          'config'           => {'version' => Cli::VERSION},
          'default'          => {'spec_bundle_chat' => 'chat_default'},
          'chat_default'     => {'url' => 'https://chat.example.com', 'chat_token' => '@vault:chat.password'},
          'shared'           => {'chat_token' => '@vault:shared.password', 'url' => 'https://other.example.com'},
          'unrelated'        => {'url' => 'https://other.example.com'}
        }.to_yaml)
        FileUtils.mkdir_p(File.join(home, 'persist_store'))
        File.write(File.join(home, 'persist_store', 'spec_bundle_chat_session.txt'), '{}')
        output, error, status = ascli('config', 'plugins', 'uninstall', 'spec_bundle_chat')
        expect(status).to(eq(0), error)
        result = JSON.parse(output)
        expect(result.slice('removed', 'market', 'version')).to(eq({'removed' => File.join(plugins, 'spec_bundle_chat'), 'market' => 'public', 'version' => '1.2.0'}))
        expect(result['left']).to(eq([
          'default preset chat_default',
          'reference to the vault: preset chat_default, option chat_token',
          'options chat_token in preset shared',
          'reference to the vault: preset shared, option chat_token',
          'cache entry spec_bundle_chat_session'
        ]))
        expect(File.exist?(File.join(plugins, 'spec_bundle_chat'))).to(be(false))
        expect(File.exist?(File.join(home, 'persist_store', 'spec_bundle_chat_session.txt'))).to(be(true))
        output, = ascli('config', 'plugins', 'uninstall', 'spec_bundle_lib')
        expect(JSON.parse(output)['left']).to(eq([]))
      end
    end

    it 'writes a pack, from which plugins are installed on a host without access to the market' do
      # No gem: not downloaded (no network)
      write_bundle(market, 'spec_bundle_lib', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => false}, code: nil)
      Market::Folder.new(market).write_index
      pack = File.join(root, 'pack.tgz')
      output, error, status = ascli('config', 'plugins', 'market', 'pack', pack, 'spec_bundle_chat')
      expect(status).to(eq(0), error)
      result = JSON.parse(output)
      expect(result).to(include('file' => pack, 'sha256' => Digest::SHA256.file(pack).hexdigest, 'plugins' => ['public/spec_bundle_lib 1.0.0', 'public/spec_bundle_chat 1.2.0']))
      _, error, status = ascli('config', 'plugins', 'market', 'pack', File.join(root, 'old.tgz'), 'engine:0.9', 'spec_bundle_chat')
      expect([status, error]).to(match([1, /plugin spec_bundle_chat 1.2.0 requires plugin API ~> 1.0, engine provides 0.9/]))
      FileUtils.rm_rf(market)
      cmd = [RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Cli::Info::CMD_NAME), 'config', 'plugins', 'install', 'spec_bundle_chat', plugins,
        "--plugin.market.offline.url=#{pack}", "--plugin.market.offline.sha256=#{result['sha256']}", "--plugin.folder=#{plugins}", '--version-check-days=0', '--format=json']
      output, error, status = Open3.capture3({'ASCLI_HOME' => home}, *cmd)
      expect(status.exitstatus).to(eq(0), error)
      expect(JSON.parse(output).map { |row| row.values_at('name', 'market', 'action') }).to(eq([%w[spec_bundle_lib offline install], %w[spec_bundle_chat offline install]]))
    end

    describe 'gems in a pack' do
      let(:gem_source) { File.join(root, 'gem_source') }

      # Local source of gems (no network): a gem built here, and the index of RubyGems written by hand (`gem generate_index` is not in all versions of RubyGems)
      # @return [String] File of the configuration of RubyGems with this source only
      def local_gem_source
        FileUtils.mkdir_p([File.join(gem_source, 'gems'), File.join(gem_source, 'quick', 'Marshal.4.8'), File.join(gem_source, 'lib')])
        spec = Gem::Specification.new do |gem|
          gem.name = 'spec-bundle-gem'
          gem.version = '1.0.0'
          gem.summary = 'Gem of a spec'
          gem.authors = ['Specs']
          gem.files = ['lib/spec_bundle_gem.rb']
        end
        Dir.chdir(gem_source) do
          File.write('lib/spec_bundle_gem.rb', "module SpecBundleGem; end\n")
          ui = Gem::DefaultUserInteraction.ui
          Gem::DefaultUserInteraction.ui = Gem::SilentUI.new
          File.rename(Gem::Package.build(spec), File.join('gems', "#{spec.full_name}.gem"))
          Gem::DefaultUserInteraction.ui = ui
          list = Gem::Util.gzip(Marshal.dump([[spec.name, spec.version, spec.platform.to_s]]))
          File.binwrite('specs.4.8.gz', list)
          File.binwrite('latest_specs.4.8.gz', list)
          File.binwrite('prerelease_specs.4.8.gz', Gem::Util.gzip(Marshal.dump([])))
          File.binwrite(File.join('quick', 'Marshal.4.8', "#{spec.full_name}.gemspec.rz"), Zlib::Deflate.deflate(Marshal.dump(spec)))
        end
        gemrc = File.join(root, 'gemrc')
        File.write(gemrc, {sources: ["file://#{'/' unless gem_source.start_with?('/')}#{gem_source}/"]}.to_yaml)
        gemrc
      end

      it 'packs the gems of the plugins, and install tells how to install them from the pack, without network' do
        write_bundle(market, 'spec_bundle_lib', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => false, 'gems' => ['spec-bundle-gem']}, code: nil)
        Market::Folder.new(market).write_index
        pack = File.join(root, 'pack.tgz')
        cmd = [RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Cli::Info::CMD_NAME), 'config', 'plugins', 'market', 'pack', pack, 'spec_bundle_chat',
          "--plugin.market.public.url=#{market}", '--version-check-days=0', '--format=json']
        _, error, status = Open3.capture3({'ASCLI_HOME' => home, 'GEMRC' => local_gem_source}, *cmd)
        expect(status.exitstatus).to(eq(0), error)
        archive = Market::Archive.new(pack)
        expect(Dir.glob('**/*', base: archive.extracted.folder).select { |path| path.start_with?('gems/') }).to(eq(['gems/spec-bundle-gem-1.0.0.gem']))
        expect(File.read(File.join(archive.extracted.folder, 'SHA256SUMS'))).to(include('  gems/spec-bundle-gem-1.0.0.gem'))
        archive.cleanup
        cmd = [RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Cli::Info::CMD_NAME), 'config', 'plugins', 'install', 'spec_bundle_chat', plugins,
          "--plugin.market.offline.url=#{pack}", "--plugin.folder=#{plugins}", '--version-check-days=0', '--format=json']
        _, error, status = Open3.capture3({'ASCLI_HOME' => home}, *cmd)
        expect(status.exitstatus).to(eq(0), error)
        expect(error).to(include("Plugins need gems: spec-bundle-gem: in the pack: extract them: tar -xzf #{pack} gems, then execute: "))
        expect(error).to(match(%r{ install --local .*gems/spec-bundle-gem-1.0.0.gem}))
      end
    end

    describe 'outdated, update, verify' do
      # @param fields [Hash] Fields changed in the manifest of a bundle of the market
      def change_manifest(name, fields)
        file = File.join(market, name, 'plugin.yaml')
        File.write(file, YAML.safe_load(File.read(file)).merge(fields).to_yaml)
      end

      # @param yanked [Array<Hash>] Versions withdrawn (hand-written part of the index)
      def write_yanked(yanked)
        index_file = File.join(market, 'market.yaml')
        File.write(index_file, YAML.safe_load(File.read(index_file)).merge('yanked' => yanked).to_yaml)
      end

      # @return [Array<Hash>] Rows of the command, in JSON
      def rows(*args)
        output, error, status = ascli('config', 'plugins', *args)
        expect(status).to(eq(0), error)
        JSON.parse(output)
      end

      before do
        _, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
        expect(status).to(eq(0), error)
      end

      it 'finds a newer version and installs it, tells to restart long running processes' do
        expect(rows('outdated').map { |row| row.values_at('plugin', 'installed', 'available', 'status') })
          .to(eq([['spec_bundle_chat', '1.2.0', '1.2.0', 'up to date'], ['spec_bundle_lib', '1.0.0', '1.0.0', 'up to date']]))
        change_manifest('spec_bundle_chat', 'version' => '1.3.0')
        Market::Folder.new(market).write_index
        expect(rows('outdated').first.values_at('available', 'status')).to(eq(['1.3.0', 'newer version']))
        output, error, status = ascli('config', 'plugins', 'update')
        expect(status).to(eq(0), error)
        expect(JSON.parse(output).map { |row| row.values_at('name', 'version', 'action') }).to(eq([%w[spec_bundle_lib 1.0.0 keep], %w[spec_bundle_chat 1.3.0 replace]]))
        expect(error).to(include('Restart the processes of ascli that last (e.g. mcp server)'))
        expect(Market::Receipt.read(File.join(plugins, 'spec_bundle_chat'))['version']).to(eq('1.3.0'))
        expect(rows('update')).to(be_empty)
      end

      it 'skips a newer version that is not compatible, or withdrawn, with the reason, and warns for an installed version withdrawn' do
        change_manifest('spec_bundle_chat', 'version' => '2.0.0', 'engine' => '>= 99')
        Market::Folder.new(market).write_index
        expect(rows('outdated').first['status']).to(match(/\Anewer version not installable: requires plugin API >= 99, engine provides \d/))
        expect(rows('update')).to(be_empty)
        change_manifest('spec_bundle_chat', 'engine' => '~> 1.0')
        write_yanked([{'name' => 'spec_bundle_chat', 'version' => '2.0.0', 'reason' => 'broken'}, {'name' => 'spec_bundle_chat', 'version' => '1.2.0'}])
        Market::Folder.new(market).write_index
        expect(rows('outdated').first['status']).to(eq('installed version withdrawn: withdrawn; newer version not installable: broken'))
        output, error, status = ascli('config', 'plugins', 'update', 'spec_bundle_chat')
        expect(status).to(eq(0), error)
        expect(JSON.parse(output)).to(be_empty)
        expect(error).to(include('Plugin spec_bundle_chat: installed version withdrawn: withdrawn; newer version not installable: broken'))
        _, error, status = ascli('config', 'plugins', 'install', 'public/spec_bundle_chat', File.join(root, 'other'))
        expect([status, error]).to(match([1, /plugin spec_bundle_chat 2.0.0 is withdrawn from market public: broken/]))
      end

      it 'ignores a receipt that is not valid, with a warning' do
        file = File.join(plugins, 'spec_bundle_chat', Market::Receipt::FILE)
        receipt = YAML.safe_load(File.read(file))
        commands = %w[outdated update verify]
        [{'version' => 'abc'}, {'files' => ['commands.rb']}].each do |fields|
          File.write(file, receipt.merge(fields).to_yaml)
          commands.each do |command|
            output, error, status = ascli('config', 'plugins', command)
            expect(status).to(eq(0), error)
            expect(output).not_to(include('spec_bundle_chat'))
            expect(error).to(include("Receipt #{file} is not valid"))
          end
        end
      end

      it 'goes on with the other plugins when a market cannot be read' do
        other = File.join(root, 'market2')
        FileUtils.mkdir_p(other)
        File.write(File.join(other, 'market.yaml'), {'name' => 'second', 'title' => 'Second'}.to_yaml)
        write_bundle(other, 'spec_bundle_alone', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0'})
        Market::Folder.new(other).write_index
        rows('install', 'second/spec_bundle_alone', plugins, "--plugin.market.second.url=#{other}")
        change_manifest('spec_bundle_chat', 'version' => '1.3.0')
        Market::Folder.new(market).write_index
        broken = '--plugin.market.second.url=/nowhere/market.tgz'
        expect(rows('outdated', broken).map { |row| row.values_at('plugin', 'market', 'installed', 'status') }).to(eq([
          ['spec_bundle_alone', 'second', '1.0.0', 'market is not read: archive /nowhere/market.tgz: not found'],
          ['spec_bundle_chat', 'public', '1.2.0', 'newer version'],
          ['spec_bundle_lib', 'public', '1.0.0', 'up to date']
        ]))
        output, error, status = ascli('config', 'plugins', 'update', broken)
        expect(status).to(eq(0), error)
        expect(JSON.parse(output).map { |row| row['name'] }).to(include('spec_bundle_chat'))
        expect(error).to(include('Plugin spec_bundle_alone: market is not read: archive /nowhere/market.tgz: not found'))
        _, error, status = ascli('config', 'plugins', 'update', 'spec_bundle_alone', broken)
        expect([status, error]).to(match([1, /archive .*not found/]))
      end

      it 'keeps the former version when its files were changed since the installation' do
        kept = -> { Dir.glob('.spec_bundle_chat.old-*', File::FNM_DOTMATCH, base: plugins) }
        change_manifest('spec_bundle_chat', 'version' => '1.3.0')
        Market::Folder.new(market).write_index
        rows('update')
        expect(kept.call).to(be_empty)
        File.write(File.join(plugins, 'spec_bundle_chat', 'commands.rb'), '# changed', mode: 'a')
        File.write(File.join(plugins, 'spec_bundle_chat', 'notes.txt'), 'mine')
        change_manifest('spec_bundle_chat', 'version' => '1.4.0')
        Market::Folder.new(market).write_index
        _, error, status = ascli('config', 'plugins', 'update')
        expect(status).to(eq(0), error)
        expect(kept.call.length).to(eq(1))
        folder = File.join(plugins, kept.call.first)
        expect(error).to(include("Plugin spec_bundle_chat: files changed since its installation (changed: commands.rb, added: notes.txt): the former version is kept in #{folder}"))
        expect(File.read(File.join(folder, 'notes.txt'))).to(eq('mine'))
        expect(rows('verify').map { |row| row['status'] }.uniq).to(eq(['ok']))
      end

      it 'detects the files changed, added or removed since the installation' do
        expect(rows('verify')).to(eq([{'plugin' => 'spec_bundle_chat', 'market' => 'public', 'status' => 'ok'}, {'plugin' => 'spec_bundle_lib', 'market' => 'public', 'status' => 'ok'}]))
        File.write(File.join(plugins, 'spec_bundle_chat', 'commands.rb'), '# changed', mode: 'a')
        File.write(File.join(plugins, 'spec_bundle_chat', 'extra.rb'), '# added')
        expect(rows('verify').first['status']).to(eq('changed: commands.rb, added: extra.rb'))
      end
    end

    describe 'lock file' do
      let(:lock) { File.join(root, 'plugins.lock') }
      let(:other) { File.join(root, 'other') }

      before do
        # No gem: a pack would download it (no network)
        write_bundle(market, 'spec_bundle_lib', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => false}, code: nil)
        Market::Folder.new(market).write_index
        _, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
        expect(status).to(eq(0), error)
        _, error, status = ascli('config', 'plugins', 'export', lock)
        expect(status).to(eq(0), error)
      end

      # @param folder [String] Plugin folder
      # @return [Hash] Receipts of the bundles, without the date of installation
      def receipts(folder) = Dir.children(folder).reject { |child| child.start_with?('.') }.sort.to_h { |name| [name, Market::Receipt.read(File.join(folder, name)).except('installed')] }

      it 'installs in another folder the versions of the lock file, with the same receipts' do
        expect(YAML.safe_load(File.read(lock))['plugins'].map { |plugin| plugin.values_at('name', 'market', 'version') })
          .to(eq([%w[spec_bundle_chat public 1.2.0], %w[spec_bundle_lib public 1.0.0]]))
        _, error, status = ascli('config', 'plugins', 'import', lock, other, folder: other)
        expect(status).to(eq(0), error)
        expect(receipts(other)).to(eq(receipts(plugins)))
      end

      it 'refuses a plugin whose files differ from the lock file' do
        File.write(File.join(market, 'spec_bundle_lib', 'plugin.yaml'), "# changed\n", mode: 'a')
        _, error, status = ascli('config', 'plugins', 'import', lock, other, folder: other)
        expect([status, error]).to(match([1, /plugin spec_bundle_lib 1.0.0 of market public: files differ from the lock file: changed: plugin.yaml/]))
        expect(Dir.exist?(other) ? Dir.children(other).reject { |child| child.start_with?('.') } : []).to(be_empty)
      end

      it 'packs the versions of a lock file' do
        pack = File.join(root, 'pack.tgz')
        output, error, status = ascli('config', 'plugins', 'market', 'pack', pack, "lock:#{lock}")
        expect(status).to(eq(0), error)
        expect(JSON.parse(output)['plugins']).to(eq(['public/spec_bundle_lib 1.0.0', 'public/spec_bundle_chat 1.2.0']))
      end
    end

    it 'tells that a plugin installed from a market is superseded by a renamed plugin, and how to remove it when the new one is installed' do
      _, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
      expect(status).to(eq(0), error)
      write_bundle(market, 'spec_bundle_talk', manifest: {'version' => '2.0.0', 'engine' => '~> 1.0', 'replaces' => ['spec_bundle_chat'], 'depends' => ['spec_bundle_lib']})
      Market::Folder.new(market).write_index
      hint = 'superseded by public/spec_bundle_talk: install it, then uninstall it: ascli config plugins uninstall spec_bundle_chat'
      output, error, status = ascli('config', 'plugins', 'list', '--fields=plugin,status')
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).find { |row| row['plugin'].eql?('spec_bundle_chat') }['status']).to(eq("available; #{hint}"))
      output, = ascli('config', 'plugins', 'outdated')
      expect(JSON.parse(output).find { |row| row['plugin'].eql?('spec_bundle_chat') }['status']).to(eq("up to date; #{hint}"))
      _, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_talk', plugins)
      expect(status).to(eq(0), error)
      expect(error).to(include('Plugin spec_bundle_talk replaces plugin spec_bundle_chat: uninstall it: ascli config plugins uninstall spec_bundle_chat'))
    end

    it 'shows a market for another plugin API as incompatible, and installs none of its plugins' do
      index_file = File.join(market, 'market.yaml')
      File.write(index_file, YAML.safe_load(File.read(index_file)).merge('engine' => '>= 99').to_yaml)
      output, = ascli('config', 'plugins', 'market', 'list')
      expect(JSON.parse(output).first['status']).to(match(/\Aincompatible: market requires plugin API >= 99, engine provides \d/))
      output, = ascli('config', 'plugins', 'market', 'browse')
      expect(JSON.parse(output).map { |row| row['compatible'] }).to(eq([false, false]))
      _, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
      expect([status, error]).to(match([1, /plugin spec_bundle_chat of market public: market requires plugin API >= 99/]))
    end

    it 'at security level high (MCP server): browses the markets of the configuration, refuses an installation and a market given by the client' do
      File.write(File.join(home, 'config.yaml'), {
        'config'      => {'version' => Cli::VERSION},
        'default'     => {'config' => 'cli_default'},
        'cli_default' => {'plugin' => {'market' => {'public' => {'url' => market}}}}
      }.to_yaml)
      run = lambda do |*args|
        cmd = [RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Cli::Info::CMD_NAME), *args, '--security.level=high', '--version-check-days=0', '--format=json']
        output, error, status = Open3.capture3({'ASCLI_HOME' => home}, *cmd)
        [output, error, status.exitstatus]
      end
      output, error, status = run.call('config', 'plugins', 'market', 'browse')
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).map { |row| row['plugin'] }).to(eq(%w[spec_bundle_chat spec_bundle_lib]))
      output, error, status = run.call('config', 'plugins', 'market', 'search', 'spec')
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).length).to(eq(2))
      _, error, status = run.call('config', 'plugins', 'install', 'spec_bundle_chat')
      expect([status, error]).to(match([2, /disabled by security level high/]))
      _, error, status = run.call('config', 'plugins', 'market', 'list', '--plugin.market.other.url=https://github.com/<OWNER>/<REPO>')
      expect([status, error]).to(match([2, /option plugin.market: disabled by security level high/]))
    end

    it 'refuses the name of a plugin of the gem' do
      write_bundle(market, 'node', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0'})
      Market::Folder.new(market).write_index
      _, error, status = ascli('config', 'plugins', 'install', 'public/node')
      expect(status).not_to(eq(0))
      expect(error).to(include('node is the name of a built-in plugin'))
    end
  end
end
