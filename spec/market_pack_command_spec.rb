# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands `config plugins market pack`, `export` and `import`: plugins installed from a pack, or with the versions of a lock file.

require_relative 'market_command_helper'
require_relative '../lib/aspera/market/archive'
require_relative '../lib/aspera/market/receipt'
require 'digest'
require 'rubygems/package'
require 'zlib'

module Aspera
  RSpec.describe('config plugins market pack, export, import') do
    include_context 'with a folder market'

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
  end
end
