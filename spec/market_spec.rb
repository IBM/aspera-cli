# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Market of plugins, without network: index `market.yaml` validated, source folder, index generated from the bundles of a folder,
# validation of the folder before publication (manifests, `version` and `engine`, dependencies, families, Git attributes).

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/market/folder'
require_relative '../lib/aspera/market/archive'
require_relative '../lib/aspera/cli/test_kit'
require 'tmpdir'
require 'fileutils'
require 'yaml'
require 'digest'
require 'rubygems/package'
require 'zlib'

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

      it 'refuses a requirement that RubyGems cannot read: of a plugin, of a version, of a dependency' do
        index['plugins'] = [plugin('chat', engine: 'abc', versions: [{'version' => '0.9.0', 'engine' => '~> 1.0', 'commit' => 'a' * 40, 'depends' => [{'name' => 'lib', 'version' => 'xyz'}]}])]
        expect(described_class.index_errors(index)).to(eq([
          'plugin chat 1.0.0: engine: Illformed requirement ["abc"]',
          'plugin chat 0.9.0: depends: lib: Illformed requirement ["xyz"]'
        ]))
      end

      it 'compares the versions withdrawn as versions' do
        index['yanked'] = [{'name' => 'chat', 'version' => '1.0.0.0', 'reason' => 'broken'}]
        expect(described_class.yanked(index, 'chat', '1.0.0')).to(eq('broken'))
        expect(described_class.yanked(index, 'chat', '1.0.1')).to(be_nil)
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

      describe '#write_index' do
        let(:hand_written) { "# Market of the specs\nname: spec_market # inline\ntitle: Market of the specs\n" }

        it 'writes the plugins at the end of the file, keeps the hand-written text, replaces the plugins written before' do
          write_index(hand_written)
          write_market_bundle('chat', manifest: {'title' => "A long title: #{'x' * 100}"})
          market.write_index
          text = File.read(market.index_file)
          expect(text).to(start_with("#{hand_written}\n#{Market::Folder::GENERATED_COMMENT}\nplugins:\n- name: chat\n"))
          expect(market.index['plugins'].map { |entry| entry['title'] }).to(eq(["A long title: #{'x' * 100}"]))
          write_market_bundle('lib')
          market.write_index
          expect(File.read(market.index_file).scan(Market::Folder::GENERATED_COMMENT).length).to(eq(1))
          expect(market.index['plugins'].map { |entry| entry['name'] }).to(eq(%w[chat lib]))
          expect(market.outdated).to(be_empty)
        end

        it 'keeps the keys after the plugins, with their comments' do
          write_index("name: spec_market\nplugins:\n- name: old\n  version: 1.0.0\n\n# Families\nfamilies:\n- name: chat\n  title: Chat\ntitle: Market\n")
          write_market_bundle('chat')
          market.write_index
          expect(File.read(market.index_file)).to(start_with("name: spec_market\n\n# Families\nfamilies:\n- name: chat\n  title: Chat\ntitle: Market\n\n#{Market::Folder::GENERATED_COMMENT}\n"))
          expect(market.index['plugins'].map { |entry| entry['name'] }).to(eq(['chat']))
        end
      end

      describe '#outdated' do
        it 'gives the plugins not listed, listed without bundle, changed, and the order' do
          write_index(index.merge('plugins' => [plugin('lib'), plugin('chat', description: 'Bundle chat'), plugin('old')]))
          write_market_bundle('chat', manifest: {'version' => '1.1.0'})
          write_market_bundle('lib')
          write_market_bundle('video')
          expect(market.outdated).to(eq([
            'plugin chat: version changed',
            'plugin lib: description changed',
            'plugin video is not listed',
            'plugin old is listed without bundle'
          ]))
          write_index(index.merge('plugins' => [plugin('lib', description: 'Bundle lib'), plugin('chat', description: 'Bundle chat')]))
          FileUtils.rm_rf(File.join(folder, 'video'))
          write_market_bundle('chat')
          expect(market.outdated).to(eq(['plugins are not in the generated order']))
        end
      end

      it 'refuses a symbolic link in a bundle, accepts hidden files (not installed)', if: !Gem.win_platform? do
        write_index
        write_market_bundle('chat')
        File.write(File.join(folder, 'chat', '.rubocop.yml'), 'x')
        File.symlink('/etc/hosts', File.join(folder, 'chat', 'hosts'))
        expect(market.errors).to(eq(['chat/hosts: symbolic link, refused at installation']))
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

    describe Market::Archive do
      let(:packs) { Dir.mktmpdir }

      after { FileUtils.rm_rf(packs) }

      # @param files [Hash{String => String}] Content by name, else the files of the market folder
      # @return [String] Path of a pack `.tgz` of the files
      def pack(files = Dir.glob('**/*', base: folder).select { |name| File.file?(File.join(folder, name)) }.to_h { |name| [name, File.read(File.join(folder, name))] })
        path = File.join(packs, 'pack.tgz')
        File.open(path, 'wb') do |file|
          Zlib::GzipWriter.wrap(file) do |gzip|
            Gem::Package::TarWriter.new(gzip) do |tar|
              files.each { |name, content| tar.add_file_simple(name, 0o644, content.bytesize) { |io| io.write(content) } }
            end
          end
        end
        path
      end

      before do
        write_index(index.merge('plugins' => [plugin('chat', families: ['chat'])]))
        write_market_bundle('chat', manifest: {'families' => ['chat']})
      end

      it 'reads a pack given by a path or a file URL, with its SHA-256, extracted in a temporary folder deleted by cleanup' do
        path = pack
        [path, UriReader.file_url(path)].each do |url|
          archive = Market::Archive.new(url, sha256: Digest::SHA256.file(path).hexdigest.upcase)
          expect(archive.index['plugins'].map { |entry| entry['name'] }).to(eq(['chat']))
          extracted = archive.extracted.folder
          expect(File.read(File.join(extracted, 'chat', 'plugin.yaml'))).to(include('name: chat'))
          archive.cleanup
          expect(File.exist?(extracted)).to(be(false))
        end
      end

      describe 'on https' do
        include Cli::TestKit

        it 'reads a pack given by a https URL, downloaded, whatever the name given by the server, its size limited while received' do
          content = File.binread(pack)
          http_answers { |request| http_response(content, headers: {'Content-Type' => 'application/x-gzip', 'Content-Disposition' => 'attachment; filename=other.tgz'}) if request.path.eql?('/pack.tgz') }
          archive = Market::Archive.new('https://mirror.example.com/pack.tgz')
          expect(archive.index['name']).to(eq('spec_market'))
          archive.cleanup
          expect { Market::Archive.new('https://mirror.example.com/pack.tgz', max_size: 100).index }.to(raise_error(Error, /download: larger than 100 bytes\z/))
        end
      end

      it 'reads a pack or a folder in the home folder' do
        path = pack
        allow(Dir).to(receive(:home).and_return(packs))
        ["file:///~/#{File.basename(path)}", "~/#{File.basename(path)}"].each do |url|
          source = Market.source({'url' => url})
          expect(source).to(be_a(Market::Archive))
          expect(source.index['name']).to(eq('spec_market'))
          source.cleanup
        end
        allow(Dir).to(receive(:home).and_return(File.dirname(folder)))
        ["file:///~/#{File.basename(folder)}", "~/#{File.basename(folder)}"].each do |url|
          source = Market.source({'url' => url})
          expect(source).to(be_a(Market::Folder))
          expect(source.folder).to(eq(File.expand_path(folder)))
        end
      end

      it 'gives the path searched for a file URL not found: relative to the current folder with 3 slashes' do
        expect { Market::Archive.new('file:///none/pack.tgz').index }.to(raise_error(Error, "archive file:///none/pack.tgz: not found: #{File.expand_path('none/pack.tgz')}"))
      end

      it 'refuses a pack whose SHA-256 differs, a URL of another scheme, a missing pack' do
        expect { Market::Archive.new(pack, sha256: '0' * 64).index }.to(raise_error(Error, /SHA-256 is \h{64}, expected 0{64}\z/))
        expect { Market::Archive.new('ftp://mirror.example.com/pack.tgz') }.to(raise_error(ParameterError, /https: or file: URL expected/))
        expect { Market::Archive.new(File.join(packs, 'none.tgz')).index }.to(raise_error(Error, /none.tgz: not found\z/))
        expect { Market::Archive.new('x', sha256: 'abc') }.to(raise_error(ParameterError, /64 hexadecimal digits/))
      end

      it 'refuses a pack with a parent folder, a hidden file, too large, without deleting files outside of it' do
        archive = Market::Archive.new(pack('market.yaml' => 'name: x', '../outside' => 'x'))
        expect { archive.index }.to(raise_error(Error, %r{: entry \.\./outside: parent folder}))
        expect(File.exist?(File.join(packs, '..', 'outside'))).to(be(false))
        expect { Market::Archive.new(pack('chat/.origin.yaml' => 'x')).index }.to(raise_error(Error, %r{: entry chat/.origin.yaml: hidden name\z}))
        expect { Market::Archive.new(pack, max_size: 100).index }.to(raise_error(Error, /: (larger|files larger) than 100 bytes\z/))
      end

      it 'refuses a pack without index at its root' do
        expect { Market::Archive.new(pack('top/market.yaml' => 'name: x')).index }.to(raise_error(Error, /is not a market: no index market.yaml/))
      end
    end

    describe 'config plugins market index' do
      include Cli::TestKit

      # No plugin folder: the market is data
      def plugin_folders = []

      before do
        write_index
        write_market_bundle('chat', manifest: {'families' => ['chat']})
      end

      it 'writes the plugins of the index, then checks that it is up to date' do
        expect(ascli('config', 'plugins', 'market', 'index', folder).data).to(eq("Wrote #{market.index_file}: 1 plugin"))
        expect(market.index['plugins'].map { |entry| entry['name'] }).to(eq(['chat']))
        expect(ascli('config', 'plugins', 'market', 'index', folder, 'check').data).to(eq("Index #{market.index_file} is up to date"))
      end

      it 'fails the check of an outdated index, with the differences and the command to update it' do
        ascli('config', 'plugins', 'market', 'index', folder)
        write_market_bundle('lib')
        expect { ascli('config', 'plugins', 'market', 'index', folder, 'check') }
          .to(raise_error(Cli::Error, /\AIndex .* is not up to date:\n- plugin lib is not listed\nUpdate it: ascli config plugins market index #{Regexp.escape(folder)}\z/))
      end

      it 'fails for a market that is not valid, without writing the index' do
        write_market_bundle('lib', without: ['version'])
        expect { ascli('config', 'plugins', 'market', 'index', folder) }
          .to(raise_error(Cli::Error, /\AMarket .* is not valid:\n- bundle lib: no version in the manifest\z/))
        expect(File.read(market.index_file)).not_to(include('plugins'))
      end
    end
  end
end
