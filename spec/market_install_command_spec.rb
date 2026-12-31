# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `config plugins install`, with `ascli` in another process: plugins of a folder market installed in a plugin folder,
# then `config plugins list` and `show` give the market of their receipt.

require_relative 'market_command_helper'
require_relative '../lib/aspera/cli/version'

module Aspera
  RSpec.describe('config plugins install') do
    include_context 'with a folder market'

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
