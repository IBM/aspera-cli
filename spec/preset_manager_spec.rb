# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/cli/preset_manager'
require_relative '../lib/aspera/cli/error'
require 'base64'
require 'securerandom'
require 'tmpdir'

RSpec.describe(Aspera::Cli::PresetManager) do
  around do |example|
    Dir.mktmpdir do |dir|
      @dir = dir
      example.run
    end
  end

  let(:config_file) { File.join(@dir, 'config.yaml') }

  def manager(content = nil, **kwargs)
    File.write(config_file, content) unless content.nil?
    described_class.new(config_file: config_file, **kwargs)
  end

  describe 'config file' do
    it 'declares the secrets of presets, so that they are hidden also under another key' do
      secret = SecureRandom.alphanumeric(12)
      manager("config: {version: '1'}\nnode: {url: a, password: '#{secret}'}\n") # HashiCorpIgnore
      expect(Aspera::Secret::Hider.instance.contains_secret?({'note' => secret})).to(be(true))
    end

    it 'does not log the value of a secret parameter' do
      old, new = Array.new(2) { SecureRandom.alphanumeric(12) }
      pm = manager("config: {version: '#{Aspera::Cli::VERSION}'}\n")
      messages = []
      %i[info warn].each { |level| allow(Aspera::Log.log).to(receive(level)) { |text = nil, &block| messages.push(text || block.call) } }
      [old, old, new].each { |value| pm.set_key('p', 'node_password', value) }
      pm.set_key('p', 'smtp.password', new)
      pm.set_key('p', 'url', 'https://example.com')
      expect(messages.length).to(eq(6))
      expect(messages.join("\n")).to(include('Updated: p: url <- https://example.com').and(match(/keeping same value.*node_password/)).and(match(/overwriting value.*node_password/)))
      expect(messages.join("\n")).not_to(match(/#{old}|#{new}/))
    end

    it 'converts a number under a secret key to a String, so that it is hidden, without saving the file' do
      number = SecureRandom.random_number(10**8...10**9)
      pm = manager("config: {version: '#{Aspera::Cli::VERSION}'}\nnode: {port: 33001, password: #{number}, ts: {remote_password: #{number + 1}}}\n") # HashiCorpIgnore
      expect(pm.config_presets['node']).to(eq({'port' => 33_001, 'password' => number.to_s, 'ts' => {'remote_password' => (number + 1).to_s}}))
      hidden = Aspera::Secret::Hider.instance.hidden_copy(pm.config_presets['node'])
      expect(hidden['port']).to(eq(33_001))
      expect(JSON.generate(hidden)).not_to(match(/#{number}|#{number + 1}/))
      expect(Aspera::Secret::Hider.instance.contains_secret?({'note' => number.to_s})).to(be(true))
      expect(pm.save_if_needed).to(be(false))
    end

    it 'starts with a new configuration when there is no file' do
      pm = manager
      expect(pm.config_presets.keys).to(eq(['config']))
      expect(pm.config_presets['config']['version']).to(eq(Aspera::Cli::VERSION))
    end

    it 'reads an empty file as an empty configuration, written only when changed' do
      pm = manager("# only a comment\n")
      expect(pm.config_presets.keys).to(eq(['config']))
      expect(pm.save_if_needed).to(be(false))
      expect(File.read(config_file)).to(eq("# only a comment\n"))
      pm.set_key('p1', 'key', 'val')
      expect(pm.save_if_needed).to(be(true))
      expect(described_class.new(config_file: config_file).config_presets['p1']).to(eq({'key' => 'val'}))
    end

    it 'reads nothing without configuration file, and refuses to save a change' do
      pm = described_class.new(config_file: nil)
      expect(pm.config_presets.keys).to(eq(['config']))
      expect(pm.save_if_needed).to(be(false))
      pm.set_key('p1', 'key', 'val')
      expect { pm.save_if_needed }.to(raise_error(Aspera::Cli::BadArgument, /No configuration file/))
      expect(Dir.children(@dir)).to(be_empty)
    end

    it 'raises on YAML syntax error' do
      expect { manager("a: [\n") }.to(raise_error(Psych::SyntaxError))
    end

    it 'renames an invalid config file and raises' do
      expect { manager("config: {}\n") }.to(raise_error(Aspera::Cli::Error, /No version found/))
      expect(File.exist?(config_file)).to(be(false))
      expect(Dir.children(@dir).first).to(match(/manual_conversion_needed$/))
    end

    it 'raises on duplicate keys and keeps the config file' do
      content = "config: {version: '1'}\nmy_preset:\n  url: a\n  url: b\n"
      expect { manager(content) }.to(raise_error(Aspera::Cli::Error, /config.yaml: .*Duplicate keys: my_preset.url/))
      expect(Dir.children(@dir)).to(eq(['config.yaml']))
      expect(File.read(config_file)).to(eq(content))
    end

    it 'keeps section config with the version, so that the file can be loaded, when a command removes it' do
      [->(presets) { presets.delete('config') }, ->(presets) { presets['config'].delete('version') }].each do |change|
        pm = manager("config: {version: '1'}\np1: {key: val}\n")
        change.call(pm.config_presets)
        expect(pm.save_if_needed).to(be(true))
        expect(described_class.new(config_file: config_file).config_presets).to(eq({'config' => {'version' => Aspera::Cli::VERSION}, 'p1' => {'key' => 'val'}}))
      end
    end

    it 'saves only when changed' do
      pm = manager
      expect(pm.save_if_needed).to(be(true))
      expect(pm.save_if_needed).to(be(false))
      expect(manager.config_presets['config']['version']).to(eq(Aspera::Cli::VERSION))
    end

    context 'when the config file is a symbolic link', unless: Gem.win_platform? do
      let(:target_file) { File.join(@dir, 'real', 'my_config.yaml') }

      before do
        Dir.mkdir(File.dirname(target_file))
        File.symlink(File.join('real', 'my_config.yaml'), config_file)
      end

      it 'writes the file it points to, and keeps the link' do
        File.write(target_file, "config: {version: '1'}\np1: {key: val}\n")
        expect(manager.save_if_needed).to(be(true))
        expect(File.symlink?(config_file)).to(be(true))
        saved = Aspera::Yaml.safe_load(File.read(target_file))
        expect(saved).to(eq({'config' => {'version' => Aspera::Cli::VERSION}, 'p1' => {'key' => 'val'}}))
        expect(File.stat(target_file).mode & 0o777).to(eq(0o600))
      end

      it 'creates the file it points to' do
        pm = manager
        pm.set_key('p1', 'key', 'val')
        expect(pm.save_if_needed).to(be(true))
        expect(File.symlink?(config_file)).to(be(true))
        expect(Aspera::Yaml.safe_load(File.read(target_file))['p1']).to(eq({'key' => 'val'}))
        expect(File.stat(target_file).mode & 0o777).to(eq(0o600))
      end

      it 'follows a link to a link, in a folder that is a link' do
        folder = File.join(@dir, 'real', 'folder')
        Dir.mkdir(folder)
        File.symlink(folder, File.join(@dir, 'linked_folder'))
        File.symlink(File.join('..', '..', 'config.yaml'), File.join(folder, 'config.yaml'))
        other_path = File.join(@dir, 'linked_folder', 'config.yaml')
        expect(described_class.new(config_file: other_path).save_if_needed).to(be(true))
        expect([other_path, config_file].all? { |path| File.symlink?(path) }).to(be(true))
        expect(File.file?(target_file)).to(be(true))
      end

      it 'keeps the link when deprecated vault options are migrated' do
        File.write(target_file, "config: {version: '4.27.0'}\nglobal_common_defaults:\n  vault:\n    name: ops.bin\n    type: file\n")
        allow(Aspera::Log.log).to(receive(:warn))
        manager
        expect(File.symlink?(config_file)).to(be(true))
        expect(Aspera::Yaml.safe_load(File.read(target_file))['global_common_defaults']['vault']['default']).to(eq('file'))
      end
    end

    it 'migrates deprecated vault options, creates a backup file, and rewrites the config file' do
      content = "config: {version: '4.27.0'}\nglobal_common_defaults:\n  vault:\n    name: ops.bin\n    type: file\n"
      backup_path = "#{config_file}.pre#{Aspera::Cli::VERSION}.bak"
      expect(Aspera::Log.log).to(receive(:warn)).with(no_args) { |&block| expect(block.call).to(match(/option vault: parameters of one store are deprecated/)) }
      expect(Aspera::Log.log).to(receive(:warn)).with(no_args) { |&block| expect(block.call).to(match(/Migrated vault option in .*backup saved to/)) }
      pm = manager(content)
      expect(File.exist?(backup_path)).to(be(true))
      expect(File.read(backup_path)).to(eq(content))
      expect(pm.config_presets['global_common_defaults']['vault']).to(eq({'default' => 'file', 'stores' => {'file' => {'name' => 'ops.bin', 'type' => 'file'}}}))
      # Rewritten file on disk is migrated
      reloaded = Aspera::Yaml.safe_load(File.read(config_file))
      expect(reloaded['global_common_defaults']['vault']).to(eq({'default' => 'file', 'stores' => {'file' => {'name' => 'ops.bin', 'type' => 'file'}}}))
      # Second load does not re-warn or re-migrate
      expect(Aspera::Log.log).not_to(receive(:warn))
      pm2 = described_class.new(config_file: config_file)
      expect(pm2.config_presets['global_common_defaults']['vault']).to(eq({'default' => 'file', 'stores' => {'file' => {'name' => 'ops.bin', 'type' => 'file'}}}))
    end
  end

  describe 'migration of deprecated vault options' do
    it 'uses the migrated value when the file cannot be written' do
      content = "config: {version: '4.27.0'}\nglobal_common_defaults:\n  vault:\n    name: ops.bin\n    type: file\n"
      warnings = []
      allow(Aspera::Log.log).to(receive(:warn)) { |&block| warnings.push(block.call) }
      allow(FileUtils).to(receive(:cp).and_raise(Errno::EACCES))
      pm = manager(content)
      expect(pm.config_presets['global_common_defaults']['vault']['default']).to(eq('file'))
      expect(warnings.last).to(match(/\AVault option in .* not migrated: Permission denied/))
      expect(File.read(config_file)).to(eq(content))
    end
  end

  describe '#plugin_default_name' do
    it 'raises when default preset does not exist' do
      pm = manager("config: {version: '1'}\ndefault: {node: missing}\n")
      expect { pm.plugin_default_name(:node) }.to(raise_error(Aspera::Cli::Error, /No such preset: missing/))
    end

    it 'ignores defaults when disabled' do
      pm = manager("config: {version: '1'}\ndefault: {node: missing}\n", use_plugin_defaults: false)
      expect(pm.plugin_default_name(:node)).to(be_nil)
    end
  end

  describe '#set_key' do
    subject(:pm) { manager("config: {version: '1'}\np: {a: 1, outer: {x: 1, y: 2}}\n") }

    it 'merges and deletes values using dot notation' do
      pm.set_key('p', 'outer.z', 3)
      pm.set_key('p', 'new.deep.k', 'v')
      expect(pm.config_presets['p']).to(eq({'a' => 1, 'outer' => {'x' => 1, 'y' => 2, 'z' => 3}, 'new' => {'deep' => {'k' => 'v'}}}))
      pm.set_key('p', 'outer.x', nil)
      pm.set_key('p', 'absent.x', nil)
      expect(pm.config_presets['p']['outer']).to(eq({'y' => 2, 'z' => 3}))
    end

    it 'sets, keeps and deletes simple values' do
      pm.set_key('p', :b, 2)
      pm.set_key('p', 'a', 1)
      pm.set_key('p', 'a', nil)
      expect(pm.config_presets['p']).to(eq({'outer' => {'x' => 1, 'y' => 2}, 'b' => 2}))
    end

    it 'creates the preset if needed' do
      pm.set_key('q', 'k', 'v')
      expect(pm.config_presets['q']).to(eq({'k' => 'v'}))
    end

    it 'converts a number under a secret key to a String, also with dot notation or in a Hash' do
      number = SecureRandom.random_number(10**8...10**9)
      pm.set_key('q', 'password', number)
      pm.set_key('q', 'ts.remote_password', number)
      pm.set_key('q', 'sub', {'secret' => number, 'port' => 22})
      expect(pm.config_presets['q']).to(eq({'password' => number.to_s, 'ts' => {'remote_password' => number.to_s}, 'sub' => {'secret' => number.to_s, 'port' => 22}}))
    end
  end

  describe '#set_global_default' do
    it 'creates the global preset and declares it as default' do
      pm = manager
      pm.set_global_default(:format, 'json')
      expect(pm.config_presets['default']).to(eq({'config' => 'global_common_defaults'}))
      expect(pm.config_presets['global_common_defaults']).to(eq({'format' => 'json'}))
      pm.set_global_default(:display, 'data')
      expect(pm.config_presets['global_common_defaults']).to(eq({'format' => 'json', 'display' => 'data'}))
    end
  end

  describe '#global_default_preset' do
    it 'declares and creates the global preset, so that the saved configuration can be loaded' do
      pm = manager
      expect(pm.global_default_preset).to(eq('global_common_defaults'))
      expect(pm.config_presets['default']).to(eq({'config' => 'global_common_defaults'}))
      expect(pm.config_presets['global_common_defaults']).to(eq({}))
      pm.save_if_needed
      expect(manager.plugin_default_name(:config)).to(eq('global_common_defaults'))
    end

    it 'does not declare nor create the global preset when only reading' do
      pm = manager
      expect(pm.global_default_preset(create: false)).to(eq('global_common_defaults'))
      expect(pm.config_presets.keys).to(eq(['config']))
    end

    it 'returns the declared global preset without modification' do
      pm = manager("config: {version: '1'}\ndefault: {config: mine}\nmine: {a: 1}\n")
      expect(pm.global_default_preset).to(eq('mine'))
      expect(pm.config_presets['mine']).to(eq({'a' => 1}))
      expect(pm.config_presets.key?('global_common_defaults')).to(be(false))
    end
  end

  describe '#global_preset?' do
    it 'identifies the declared global preset' do
      pm = manager("config: {version: '1'}\ndefault: {config: mine}\nmine: {a: 1}\n")
      expect(pm.global_preset?('mine')).to(be(true))
      expect(pm.global_preset?('other')).to(be(false))
    end

    it 'does not declare the global preset' do
      pm = manager
      expect(pm.global_preset?('global_common_defaults')).to(be(false))
      expect(pm.config_presets.keys).to(eq(['config']))
    end
  end

  describe '#by_name' do
    let(:pm) { manager("config: {version: '1'}\nmy.server: {url: a}\nmine: {url: b, sub: {c: 1}}\n") }

    it 'finds a preset whose name contains a dot, also with dot-notation' do
      expect(pm.by_name('my.server')).to(eq({'url' => 'a'}))
      expect(pm.by_name('my.server.url')).to(eq('a'))
    end

    it 'digs into a preset with dot-notation' do
      expect(pm.by_name('mine.url')).to(eq('b'))
      expect(pm.by_name('mine.sub.c')).to(eq(1))
    end

    it 'raises for an unknown preset' do
      expect { pm.by_name('mine.nope') }.to(raise_error(Aspera::Cli::Error, /Unknown config preset/))
    end

    it 'declares a secret read alone, also given by an extended value' do
      secret = SecureRandom.alphanumeric(12)
      encoded = manager("config: {version: '1'}\nnode: {password: '@base64:#{Base64.strict_encode64(secret)}'}\n") # HashiCorpIgnore
      expect(Aspera::Secret::Hider.instance.contains_secret?(secret)).to(be(false))
      expect(encoded.by_name('node.password')).to(eq(secret))
      expect(Aspera::Secret::Hider.instance.contains_secret?(secret)).to(be(true))
    end
  end

  describe '#lookup_preset' do
    it 'finds preset by canonical URL and username' do
      pm = manager("config: {version: '1'}\ns: {url: 'https://h:443/', username: u}\nt: text\n")
      expect(pm.lookup_preset(url: 'https://h', username: 'u')).to(eq({'url' => 'https://h:443/', 'username' => 'u'}))
      expect(pm.lookup_preset_name(url: 'https://h', username: 'u')).to(eq('s'))
      expect(pm.lookup_preset(url: 'https://h', username: 'v')).to(be_nil)
    end
  end

  describe '#read_key' do
    it 'reads a key as @preset:<name>.<key>: evaluated and declared, nil if missing' do
      secret = SecureRandom.alphanumeric(12)
      pm = manager("config: {version: '1'}\nnode.example.com: {url: 'https://n', password: '@base64:#{Base64.strict_encode64(secret)}'}\n") # HashiCorpIgnore
      expect(pm.read_key('node.example.com', 'password')).to(eq(secret))
      expect(Aspera::Secret::Hider.instance.contains_secret?(secret)).to(be(true))
      expect(Aspera::Cli::Security.instance.configured?('https://n')).to(be(true))
      expect(pm.read_key('node.example.com', 'username')).to(be_nil)
    ensure
      Aspera::Cli::Security.instance.reset
    end
  end

  describe '#defaults_set' do
    let(:pm) { manager("config: {version: '1'}\ndefault: {aoc: old}\nold: {url: a}\n") }

    it 'refuses to replace the default of a plugin given as a Symbol, unless override' do
      expect { pm.defaults_set(:aoc, 'new', {'url' => 'b'}, true, false) }.to(raise_error(Aspera::Cli::Error, /default configuration already exists/))
      pm.defaults_set(:aoc, 'new', {'url' => 'b'}, true, true)
      expect(pm.by_name('default.aoc')).to(eq('new'))
    end

    it 'refuses to replace an existing preset, unless override' do
      expect { pm.defaults_set(:node, 'old', {'url' => 'b'}, false, false) }.to(raise_error(Aspera::Cli::Error, /Preset already exists/))
    end
  end

  describe '.deep_merge!' do
    it 'merges nested hashes, source wins on scalars' do
      dst = {'a' => {'b' => 1, 'c' => 2}, 'd' => 1}
      expect(described_class.deep_merge!(dst, {'a' => {'c' => 3}, 'd' => {'e' => 1}})).to(eq({'a' => {'b' => 1, 'c' => 3}, 'd' => {'e' => 1}}))
    end
  end
end
