# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Market of plugins, without network: index `market.yaml` validated, source folder, index generated from the bundles of a folder,
# validation of the folder before publication (manifests, `version` and `engine`, dependencies, families, Git attributes).

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/market/folder'
require 'tmpdir'
require 'fileutils'
require 'yaml'

module Aspera
  RSpec.describe(Market) do
    include BundleRegistrySpecHelper

    let(:folder) { Dir.mktmpdir }
    let(:market) { Market::Folder.new(folder) }
    let(:index) do
      {
        'name'     => 'spec_market',
        'title'    => 'Market of the specs',
        'owner'    => 'Specs',
        'families' => [{'name' => 'chat', 'title' => 'Chat', 'description' => 'Messages'}]
      }
    end

    after { FileUtils.rm_rf(folder) }

    # @param content [Hash, String] Index, or its YAML text
    def write_index(content = index)
      File.write(File.join(folder, Market::INDEX), content.is_a?(Hash) ? content.to_yaml : content)
    end

    # @param name     [String] Name of the bundle
    # @param manifest [Hash]   Fields added to the manifest of a bundle of a market (version, engine, description)
    # @param without  [Array<String>] Fields removed from the manifest
    # @return [String] Folder of the bundle
    def write_market_bundle(name, manifest: {}, without: [])
      manifest = {'name' => name, 'title' => "Product #{name}", 'version' => '1.0.0', 'engine' => '~> 1.0', 'description' => "Bundle #{name}", 'commands' => true}
        .merge(manifest).except(*without)
      write_bundle(folder, name, manifest: manifest.to_yaml)
    end

    # @return [Hash] Entry of a plugin in the index
    def plugin(name, **fields) = {'name' => name, 'title' => "Product #{name}", 'version' => '1.0.0', 'engine' => '~> 1.0'}.merge(fields.transform_keys(&:to_s))

    describe '.index_errors' do
      it 'accepts an index with dependencies in the market, by name, with a version, with the name of the market, and in another market' do
        index['plugins'] = [
          plugin('lib'),
          plugin('chat', families: ['chat'], depends: ['lib', {'name' => 'spec_market/lib', 'version' => '~> 1.0'}, 'other/login'], gems: ['websocket'])
        ]
        expect(described_class.index_errors(index)).to(be_empty)
      end

      it 'requires the name and the title of the market, version and engine of a plugin, no other field' do
        expect(described_class.index_errors({'name' => 'spec_market'}).join).to(include('title'))
        index['plugins'] = [plugin('chat').except('version')]
        expect(described_class.index_errors(index).join).to(include('version'))
        index['plugins'] = [plugin('chat', path: 'chat')]
        expect(described_class.index_errors(index).join).to(include('/plugins/0/path'))
      end

      it 'refuses a family not declared, a dependency not in the market, a plugin or a family twice' do
        index['families'].push({'name' => 'chat', 'title' => 'Again'})
        index['plugins'] = [plugin('chat', families: ['video'], depends: ['lib', 'spec_market/login']), plugin('chat')]
        expect(described_class.index_errors(index)).to(eq([
          'family chat is declared twice',
          'plugin chat is listed twice',
          'plugin chat: family video is not declared in the market',
          'plugin chat: dependency lib is not in the market',
          'plugin chat: dependency spec_market/login is not in the market'
        ]))
      end
    end

    describe Market::Folder do
      it 'generates the plugins of the index from the bundles, keeps the hand-written part, ignores folders without manifest and single files' do
        write_index
        write_market_bundle('lib')
        write_market_bundle('chat', manifest: {'families' => ['chat'], 'depends' => ['lib', 'other/login'], 'gems' => ['websocket'], 'mcp' => 'Instructions'})
        FileUtils.mkdir_p(File.join(folder, 'skill'))
        File.write(File.join(folder, 'skill', 'SKILL.md'), '# Skill')
        write_single(folder, 'single')
        expect(market.errors).to(be_empty)
        expect(market.generate).to(eq(index.merge('plugins' => [
          plugin('chat', description: 'Bundle chat', families: ['chat'], depends: ['lib', 'other/login'], gems: ['websocket']),
          plugin('lib', description: 'Bundle lib')
        ])))
        expect(market.generate['plugins'].first.keys).to(eq(%w[name title version engine description families depends gems]))
      end

      it 'reads the index as written: not generated again from the bundles' do
        write_index(index.merge('plugins' => [plugin('chat')]))
        write_market_bundle('lib')
        expect(market.index['plugins'].map { |entry| entry['name'] }).to(eq(['chat']))
      end

      it 'refuses an index that is missing, not a mapping, or invalid' do
        expect { market.index }.to(raise_error(Error, /is not a market: no index market.yaml/))
        expect(market.errors).to(eq(["#{folder} is not a market: no index market.yaml"]))
        write_index('- a list')
        expect { market.index }.to(raise_error(Error, /invalid index .*: not a mapping/))
        write_index(index.merge('plugins' => [plugin('chat', families: ['video'])]))
        expect { market.index }.to(raise_error(Error, /family video is not declared in the market/))
      end

      it 'refuses a bundle without version or engine, or with an invalid manifest' do
        write_index
        write_market_bundle('chat', without: ['version'])
        write_market_bundle('lib', without: %w[version engine])
        write_market_bundle('video', manifest: {'name' => 'other'})
        expect(market.errors).to(eq([
          'bundle chat: no version in the manifest',
          'bundle lib: no version nor engine in the manifest',
          "invalid manifest #{File.join(folder, 'video', 'plugin.yaml')}: name other is not the name of the folder video"
        ]))
      end

      it 'refuses a dependency that is not in the market, a family that is not declared' do
        write_index
        write_market_bundle('chat', manifest: {'depends' => ['lib'], 'families' => %w[chat video]})
        expect(market.errors).to(eq([
          'plugin chat: family video is not declared in the market',
          'plugin chat: dependency lib is not in the market'
        ]))
      end

      it 'does not check the Git attributes outside of a Git work tree' do
        write_index
        write_market_bundle('chat')
        File.write(File.join(folder, '.gitattributes'), "chat export-ignore\n")
        expect(market.errors).to(be_empty)
      end

      context 'with a Git work tree' do
        # Only the attributes of the repository: not those of the configuration of the user or of the system
        git_env = {'GIT_CONFIG_GLOBAL' => File::NULL, 'GIT_CONFIG_NOSYSTEM' => '1', 'GIT_ATTR_NOSYSTEM' => '1'}

        around do |example|
          saved = ENV.to_h.slice(*git_env.keys)
          ENV.update(git_env)
          example.run
        ensure
          git_env.each_key { |key| saved.key?(key) ? ENV[key] = saved[key] : ENV.delete(key) }
        end

        before do
          skip('git not found') unless system('git', 'init', '-q', folder, out: File::NULL, err: File::NULL)
          write_index
        end

        it 'refuses files tracked by Git LFS or marked export-ignore, also by a folder or by the attributes of a bundle' do
          write_market_bundle('chat')
          write_market_bundle('lib')
          FileUtils.mkdir_p(File.join(folder, 'lib', 'docs'))
          File.write(File.join(folder, 'chat', 'logo.png'), 'image')
          File.write(File.join(folder, 'chat', 'notes.txt'), 'notes')
          File.write(File.join(folder, 'lib', 'docs', 'guide.md'), 'guide')
          File.write(File.join(folder, '.gitattributes'), "*.png filter=lfs diff=lfs merge=lfs -text\nlib/docs export-ignore\n")
          File.write(File.join(folder, 'chat', '.gitattributes'), "notes.txt export-ignore\n")
          expect(market.errors).to(eq([
            'chat/logo.png: tracked by Git LFS: a GitHub archive has the pointer, not the file',
            'chat/notes.txt: marked export-ignore: missing from a GitHub archive',
            'lib/docs/: marked export-ignore: missing from a GitHub archive'
          ]))
        end

        it 'accepts files with other attributes' do
          write_market_bundle('chat')
          File.write(File.join(folder, 'chat', 'logo.png'), 'image')
          File.write(File.join(folder, '.gitattributes'), "*.png binary\n*.rb text eol=lf\n")
          expect(market.errors).to(be_empty)
        end
      end
    end
  end
end
