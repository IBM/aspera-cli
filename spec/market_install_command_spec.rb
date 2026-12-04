# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `config plugins install`, with `ascli` in another process: plugins of a folder market installed in a plugin folder,
# then `config plugins list` and `show` give the market of their receipt.

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/cli/info'
require_relative '../lib/aspera/market/folder'
require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'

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

    it 'installs a plugin and its dependency, then list gives the market as source, and show the receipt' do
      output, error, status = ascli('config', 'plugins', 'install', 'spec_bundle_chat', plugins)
      expect(status).to(eq(0), error)
      expect(JSON.parse(output).map { |row| row.values_at('name', 'market', 'version', 'action') })
        .to(eq([%w[spec_bundle_lib public 1.0.0 install], %w[spec_bundle_chat public 1.2.0 install]]))
      expect(error).to(match(/Plugins need gems: spec-bundle-no-such-gem: execute: .*install .*spec-bundle-no-such-gem/))
      output, error, status = ascli('config', 'plugins', 'list', '--fields=plugin,version,source')
      expect(status).to(eq(0), error)
      rows = JSON.parse(output).select { |row| row['source'].eql?('public') }
      expect(rows).to(eq([
        {'plugin' => 'spec_bundle_chat', 'version' => '1.2.0', 'source' => 'public'},
        {'plugin' => 'spec_bundle_lib', 'version' => '1.0.0', 'source' => 'public'}
      ]))
      output, error, status = ascli('config', 'plugins', 'show', 'spec_bundle_chat')
      expect(status).to(eq(0), error)
      expect(JSON.parse(output)).to(include('source' => 'public', 'market' => 'public', 'url' => market, 'commit' => nil))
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

    it 'refuses the name of a plugin of the gem' do
      write_bundle(market, 'node', manifest: {'version' => '1.0.0', 'engine' => '~> 1.0'})
      Market::Folder.new(market).write_index
      _, error, status = ascli('config', 'plugins', 'install', 'public/node')
      expect(status).not_to(eq(0))
      expect(error).to(include('node is the name of a built-in plugin'))
    end
  end
end
