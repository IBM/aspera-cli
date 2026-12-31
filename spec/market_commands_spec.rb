# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands `config plugins market list|browse|show` and `config plugins family list`, on markets declared in option `plugin` (key `market`):
# folders, and a repository of a fake GitHub API (no network).

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/cli/test_kit'
require_relative '../lib/aspera/market'
require_relative '../lib/aspera/market/receipt'
require_relative '../lib/aspera/cli/runner'
require 'date'
require 'base64'
require 'fileutils'
require 'tmpdir'
require 'yaml'

module Aspera
  RSpec.describe('config plugins market') do
    include Cli::TestKit
    include BundleRegistrySpecHelper

    let(:public_folder) { Dir.mktmpdir }
    let(:other_folder) { Dir.mktmpdir }
    let(:commit) { 'a1b2c3d4e5f60718293a4b5c6d7e8f9012345678' }

    # No plugin folder: markets are data
    def plugin_folders = []

    # @param folder   [String] Folder of the market
    # @param name     [String] Name of the market
    # @param plugins  [Hash{String => Hash}] Fields of the manifest of each bundle
    def write_market(folder, name, plugins)
      File.write(File.join(folder, Market::INDEX), {'name' => name, 'title' => "Market #{name}", 'families' => [{'name' => 'chat', 'title' => 'Chat'}]}.to_yaml)
      plugins.each do |plugin, fields|
        write_bundle(folder, plugin, manifest: {'name' => plugin, 'title' => "Product #{plugin}", 'version' => '1.0.0', 'engine' => '~> 1.0', 'commands' => true}.merge(fields).to_yaml)
      end
      Market::Folder.new(folder).write_index
    end

    # @return [Array<String>] Options that declare the markets `public` and `other`
    def markets = ["--plugin.market.public.url=#{public_folder}", "--plugin.market.other.url=#{other_folder}"]

    before do
      write_market(public_folder, 'public', {'slack' => {'families' => ['chat'], 'description' => 'Messages'}, 'lib' => {'engine' => '>= 99'}})
      write_market(other_folder, 'other', {'slack' => {'version' => '2.0.0'}, 'video' => {}})
    end

    after do
      FileUtils.rm_rf(public_folder)
      FileUtils.rm_rf(other_folder)
    end

    describe 'list' do
      it 'lists the declared markets, with the number of plugins, and why a market cannot be read' do
        result = ascli('config', 'plugins', 'market', 'list', *markets, '--plugin.market.broken.url=/nowhere/market.tgz')
        expect(result.data.map { |row| row.slice(:market, :plugins, :trusted) }).to(eq([
          {market: 'public', plugins: 2, trusted: false},
          {market: 'other', plugins: 2, trusted: false},
          {market: 'broken', plugins: nil, trusted: false}
        ]))
        expect(result.data.map { |row| row[:status] }).to(eq(['ok', 'ok', 'archive /nowhere/market.tgz: not found']))
      end

      it 'lists the other markets when there is no network for one' do
        allow(Log.log).to(receive(:warn))
        allow(Market::Github).to(receive(:new).and_return(instance_double(Market::Github, cleanup: nil).tap { |source| allow(source).to(receive(:index).and_raise(SocketError, 'no network')) }))
        options = [*markets, '--plugin.market.remote.url=https://github.com/example/plugins']
        expect(ascli('config', 'plugins', 'market', 'list', *options).data.map { |row| row[:status] }).to(eq(['ok', 'ok', 'no network']))
        expect(ascli('config', 'plugins', 'market', 'browse', *options).data.length).to(eq(4))
        expect(Log.log).to(have_received(:warn)) { |&block| expect(block.call).to(eq('Market remote is not read: no network')) }
      end

      it 'lists no market by default, and says how to declare one' do
        messages = []
        allow(Log.log).to(receive(:warn)) { |*args, &block| messages.push(args.first || block.call) }
        expect(ascli('config', 'plugins', 'market', 'list').data).to(be_empty)
        expect(messages).to(contain_exactly(/\ANo market is declared: use option plugin.market/))
        expect(ascli('config', 'plugins', 'market', 'browse').data).to(be_empty)
        expect(messages.length).to(eq(2))
        ascli('config', 'plugins', 'market', 'list', *markets)
        expect(messages.length).to(eq(2))
      end
    end

    describe 'browse' do
      it 'lists the plugins of all markets, with their compatibility' do
        rows = ascli('config', 'plugins', 'market', 'browse', *markets).data
        expect(rows.map { |row| [row[:market], row[:plugin], row[:version], row[:compatible]] }).to(eq([
          ['public', 'lib', '1.0.0', false],
          ['public', 'slack', '1.0.0', true],
          ['other', 'slack', '2.0.0', true],
          ['other', 'video', '1.0.0', true]
        ]))
        expect(rows[1].slice(:families, :description, :installed)).to(eq({families: ['chat'], description: 'Messages', installed: nil}))
      end

      it 'lists the plugins of one market, declared or given by its path, refuses a name not declared' do
        expect(ascli('config', 'plugins', 'market', 'browse', 'other', *markets).data.map { |row| row[:plugin] }).to(eq(%w[slack video]))
        expect(ascli('config', 'plugins', 'market', 'browse', other_folder).data.map { |row| row[:market] }.uniq).to(eq([other_folder]))
        expect { ascli('config', 'plugins', 'market', 'browse', 'nowhere', *markets) }.to(raise_error(Cli::BadArgument, 'No market nowhere, declared: public, other'))
      end

      it 'skips a market that cannot be read, with a warning, when all are listed' do
        allow(Log.log).to(receive(:warn))
        rows = ascli('config', 'plugins', 'market', 'browse', *markets, '--plugin.market.broken.url=/nowhere/market.tgz').data
        expect(rows.length).to(eq(4))
        expect(Log.log).to(have_received(:warn)) { |&block| expect(block.call).to(eq('Market broken is not read: archive /nowhere/market.tgz: not found')) }
      end

      it 'refuses a market given by its path at security level medium' do
        expect { ascli('config', 'plugins', 'market', 'browse', other_folder, '--security.level=medium') }.to(raise_error(Cli::BadArgument, /disabled by security level medium/))
      end
    end

    describe 'show' do
      it 'shows the manifest of a plugin of a market, by market and name, or by name if a single market has it' do
        data = ascli('config', 'plugins', 'market', 'show', 'public/slack', *markets).data
        expect(data).to(include('market' => 'public', 'name' => 'slack', 'version' => '1.0.0', 'commands' => true, 'compatible' => true, 'installed' => nil))
        expect(ascli('config', 'plugins', 'market', 'show', 'video', *markets).data).to(include('market' => 'other', 'name' => 'video'))
      end

      it 'refuses a plugin in several markets, or in none' do
        expect { ascli('config', 'plugins', 'market', 'show', 'slack', *markets) }.to(raise_error(Cli::BadArgument, 'Plugin slack is in several markets: public, other: use <MARKET>/slack'))
        expect { ascli('config', 'plugins', 'market', 'show', 'nothing', *markets) }.to(raise_error(Cli::BadIdentifier, /nothing: not found/))
        expect { ascli('config', 'plugins', 'market', 'show', 'public/nothing', *markets) }.to(raise_error(Cli::BadIdentifier, /nothing: not found/))
      end
    end

    describe 'search' do
      it 'finds the plugins whose name, title, description or keywords contain all the words, in all markets' do
        write_market(other_folder, 'other', {'slack' => {'version' => '2.0.0', 'keywords' => %w[chat Messaging]}, 'video' => {'description' => 'Upload videos'}})
        expect(ascli('config', 'plugins', 'market', 'search', 'messaging', *markets).data.map { |row| [row[:market], row[:plugin]] }).to(eq([%w[other slack]]))
        expect(ascli('config', 'plugins', 'market', 'search', 'MESSAGES', *markets).data.map { |row| [row[:market], row[:plugin]] }).to(eq([%w[public slack]]))
        expect(ascli('config', 'plugins', 'market', 'search', 'upload', 'videos', *markets).data.map { |row| row[:plugin] }).to(eq(['video']))
        expect(ascli('config', 'plugins', 'market', 'search', 'upload', 'slack', *markets).data).to(be_empty)
      end
    end

    describe 'show documentation' do
      it 'gives the SKILL.md of the bundle, else its README.md, else none' do
        File.write(File.join(public_folder, 'slack', 'SKILL.md'), "# Slack skill\n")
        File.write(File.join(public_folder, 'slack', 'README.md'), "# Slack readme\n")
        File.write(File.join(other_folder, 'video', 'README.md'), "# Video readme\n")
        expect(ascli('config', 'plugins', 'market', 'show', 'public/slack', *markets).data.slice('documentation_file', 'documentation'))
          .to(eq({'documentation_file' => 'SKILL.md', 'documentation' => "# Slack skill\n"}))
        expect(ascli('config', 'plugins', 'market', 'show', 'other/video', *markets).data.slice('documentation_file', 'documentation'))
          .to(eq({'documentation_file' => 'README.md', 'documentation' => "# Video readme\n"}))
        expect(ascli('config', 'plugins', 'market', 'show', 'other/slack', *markets).data.slice('documentation_file', 'documentation'))
          .to(eq({'documentation_file' => nil, 'documentation' => nil}))
      end
    end

    describe 'family list' do
      it 'lists the families of the markets, with their plugins' do
        expect(ascli('config', 'plugins', 'family', 'list', *markets).data).to(eq([
          {market: 'public', family: 'chat', title: 'Chat', description: nil, plugins: ['slack']},
          {market: 'other', family: 'chat', title: 'Chat', description: nil, plugins: []}
        ]))
      end
    end

    describe 'plugin not installed' do
      it 'tells the market of a first word that is a plugin of a declared market, else the usual error' do
        expect { ascli('video', 'list', *markets) }.to(raise_error(Cli::BadArgument, 'plugin video is not installed, it is in market other: ascli config plugins install other/video'))
        expect { ascli('slack', 'list', *markets) }.to(raise_error(Cli::BadArgument, 'plugin slack is not installed, it is in markets public, other: ascli config plugins install <MARKET>/slack'))
        expect { ascli('nothing', *markets) }.to(raise_error(Cli::BadArgument, /unknown value for command: nothing/))
      end

      it 'reads a market on GitHub only from the cache: no request, the usual error without cache' do
        github = '--plugin.market.public.url=https://github.com/owner/repo'
        expect { ascli('slack', github) }.to(raise_error(Cli::BadArgument, /unknown value for command: slack/))
        expect(http_requests).to(be_empty)
        index = YAML.safe_load(File.read(File.join(public_folder, Market::INDEX)))
        http_answers do |request|
          answer =
            case request.path
            when %r{/branches/engine-} then http_response({'message' => 'Branch not found'}, status: 404)
            when '/repos/owner/repo/commits' then [{'sha' => commit}]
            when '/repos/owner/repo/contents/market.yaml' then {'type' => 'file', 'encoding' => 'base64', 'content' => Base64.encode64(index.to_yaml)}
            end
          answer.respond_to?(:status) ? answer : http_response(answer, headers: {'ETag' => '"1"'})
        end
        ascli('config', 'plugins', 'market', 'browse', github)
        http_requests.clear
        expect { ascli('slack', github) }.to(raise_error(Cli::BadArgument, 'plugin slack is not installed, it is in market public: ascli config plugins install public/slack'))
        expect(http_requests).to(be_empty)
      end
    end

    describe 'plugin that became built-in' do
      let(:plugins) { Dir.mktmpdir }

      def plugin_folders = [plugins]

      after { FileUtils.rm_rf(plugins) }

      it 'tells that a local plugin is superseded by a built-in one, and how to remove it' do
        write_bundle(plugins, 'spec_bundle_old')
        write_bundle(plugins, 'spec_bundle_new', manifest: {'replaces' => ['other/spec_bundle_old']})
        factory = Cli::Plugins::Factory.instance
        allow(factory).to(receive(:builtin?).and_call_original)
        allow(factory).to(receive(:builtin?).with(have_attributes(name: :spec_bundle_new)).and_return(true))
        rows = ascli('config', 'plugins', 'list').data
        expect(rows.find { |row| row[:plugin].eql?(:spec_bundle_old) }[:status])
          .to(eq("available; superseded by built-in plugin spec_bundle_new: remove #{File.join(plugins, 'spec_bundle_old')}"))
      ensure
        remove_spec_constants
      end
    end

    describe 'periodic check of updates' do
      let(:plugins) { Dir.mktmpdir }
      let(:today) { Date.new(2026, 12, 4) }

      # Run a command with the periodic checks (`ascli` of the test kit disables them)
      # @return [Array<String>] Warnings logged
      def run_checked(*args)
        warnings = []
        allow(Log.log).to(receive(:warn)) { |message = nil, &block| warnings.push(block.nil? ? message : block.call) }
        Cli::Runner.new([*args, 'config', 'echo', 'x', "--plugin.folder=#{plugins}", '--version-check-days=1', '--progress-bar=no'], main_folder: home, config_file: nil).run_with_result
        warnings
      end

      before do
        allow(Date).to(receive(:today)) { today }
        allow_any_instance_of(Cli::UpdateChecker).to(receive(:gem_version).and_return({need_update: false}))
        write_bundle(plugins, 'spec_bundle_checked', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0'})
        Market::Receipt.write(File.join(plugins, 'spec_bundle_checked'), {'market' => 'public', 'version' => '1.0.0'})
      end

      after { FileUtils.rm_rf(plugins) }

      it 'warns of a newer version in a market on the network, once in the period' do
        index = {'name' => 'public', 'title' => 'Public', 'plugins' => [{'name' => 'spec_bundle_checked', 'title' => 'Checked', 'version' => '1.1.0', 'engine' => '~> 1.0'}]}
        http_answers do |request|
          case request.path
          when %r{/branches/engine-} then http_response({'message' => 'Branch not found'}, status: 404)
          when '/repos/owner/repo/commits' then [{'sha' => commit}]
          when '/repos/owner/repo/contents/market.yaml' then {'type' => 'file', 'encoding' => 'base64', 'content' => Base64.encode64(index.to_yaml)}
          end
        end
        github = '--plugin.market.public.url=https://github.com/owner/repo'
        expect(run_checked(github)).to(include('Newer versions of plugins: spec_bundle_checked 1.1.0 (installed: 1.0.0): execute: ascli config plugins update'))
        count = http_requests.length
        expect(run_checked(github)).not_to(include(start_with('Newer versions of plugins')))
        expect(http_requests.length).to(eq(count))
        allow(Date).to(receive(:today)) { today + 1 }
        expect(run_checked(github)).to(include(start_with('Newer versions of plugins')))
      end

      it 'gives a warning, not an error, when the market cannot be reached' do
        allow(Rest).to(receive(:start_http_session).and_raise(SocketError, 'host not resolved'))
        warnings = run_checked('--plugin.market.public.url=https://github.com/owner/repo')
        expect(warnings).to(include(start_with('Updates of plugins not checked: ')))
      end

      it 'does not check the plugins of a local market' do
        write_market(public_folder, 'public', {'spec_bundle_checked' => {'version' => '2.0.0'}})
        expect(run_checked("--plugin.market.public.url=#{public_folder}")).not_to(include(start_with('Newer versions of plugins')))
        expect(Dir.glob('plugin_updates_last_check*', base: File.join(home, 'persist_store'))).to(be_empty)
      end
    end

    describe 'on GitHub' do
      it 'finds a plugin by a word of its keywords, and shows its SKILL.md, read from the repository' do
        index = YAML.safe_load(File.read(File.join(public_folder, Market::INDEX)))
        index['plugins'].last['keywords'] = ['instant messaging']
        manifest = File.read(File.join(public_folder, 'slack', 'plugin.yaml'))
        files = {'market.yaml' => index.to_yaml, 'slack/plugin.yaml' => manifest, 'slack/SKILL.md' => "# Skill of slack\n"}
        http_answers do |request|
          case request.path
          when %r{/branches/engine-} then http_response({'message' => 'Branch not found'}, status: 404)
          when '/repos/owner/repo/commits' then [{'sha' => commit}]
          when %r{\A/repos/owner/repo/contents/(.+)\z}
            text = files[Regexp.last_match(1)]
            text.nil? ? http_response({'message' => 'Not Found'}, status: 404) : {'type' => 'file', 'encoding' => 'base64', 'content' => Base64.encode64(text)}
          end
        end
        github = '--plugin.market.public.url=https://github.com/owner/repo'
        expect(ascli('config', 'plugins', 'market', 'search', 'messaging', github).data.map { |row| row[:plugin] }).to(eq(['slack']))
        data = ascli('config', 'plugins', 'market', 'show', 'public/slack', github).data
        expect(data.slice('name', 'documentation_file', 'documentation')).to(eq({'name' => 'slack', 'documentation_file' => 'SKILL.md', 'documentation' => "# Skill of slack\n"}))
      end

      it 'browses a private repository of GitHub Enterprise Server, with the token' do
        token = SecureRandom.hex(16)
        index = YAML.safe_load(File.read(File.join(public_folder, Market::INDEX)))
        http_answers do |request|
          case request.path
          when %r{/branches/engine-} then http_response({'message' => 'Branch not found'}, status: 404)
          when '/api/v3/repos/owner/repo/commits' then [{'sha' => commit}]
          when '/api/v3/repos/owner/repo/contents/market.yaml' then {'type' => 'file', 'encoding' => 'base64', 'content' => Base64.encode64(index.to_yaml)}
          end
        end
        rows = ascli('config', 'plugins', 'market', 'browse', 'ibm', '--plugin.market.ibm.url=https://github.example.com/owner/repo', "--plugin.market.ibm.token=#{token}").data
        expect(rows.map { |row| row[:plugin] }).to(eq(%w[lib slack]))
        expect(http_requests.map { |request| request.headers['authorization'] }).to(all(eq("Bearer #{token}")))
      end
    end
  end
end
