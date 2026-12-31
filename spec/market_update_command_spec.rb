# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Commands `config plugins outdated`, `update` and `verify`: plugins installed from a folder market, compared with it.

require_relative 'market_command_helper'
require_relative '../lib/aspera/market/receipt'

module Aspera
  RSpec.describe('config plugins outdated, update, verify') do
    include_context 'with a folder market'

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
  end
end
