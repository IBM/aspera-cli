# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/preset_actions'
require_relative '../lib/aspera/cli/vault_actions'
require_relative '../lib/aspera/cli/result'
require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/cli/option/value'
require_relative '../lib/aspera/cli/security'
require_relative '../lib/aspera/schema/registry'
require_relative '../lib/aspera/log'
require 'securerandom'

# Minimal host class that includes both mixins, backed by simple test doubles.
module Aspera
  module Cli
    RSpec.describe(PresetActions) do
      # -----------------------------------------------------------------------
      # Test host: includes the mixins and exposes injectable doubles
      # -----------------------------------------------------------------------
      let(:config_presets) { {} }
      # Values of secrets are generated, none in source
      let(:secret) { SecureRandom.alphanumeric(12) }
      let(:other) { SecureRandom.alphanumeric(12) }

      let(:presets_double) do
        double('presets', config_presets: config_presets, global_default_preset: 'GLOBAL').tap do |d|
          allow(d).to(receive(:set_key)) do |preset, key, value|
            config_presets[preset] ||= {}
            # as PresetManager#set_key: nil removes the key
            value.nil? ? config_presets[preset].delete(key) : config_presets[preset][key] = value
          end
          allow(d).to(receive(:global_preset?)) { |name| name.eql?('GLOBAL') }
        end
      end

      # A simple in-memory vault double
      let(:vault_store) { {} }
      let(:vault_double) do
        double('vault', read_only?: false).tap do |v|
          allow(v).to(receive(:get)) do |label:, exception: true|
            vault_store[label]
          end
          allow(v).to(receive(:set)) do |entry|
            vault_store[entry[:label]] = entry
          end
        end
      end

      let(:host) do
        presets_captured = presets_double

        Class.new do
          include PresetActions
          include VaultActions

          define_method(:presets) { presets_captured }

          # options stub: vault option returns the double directly via a proc so
          # we can toggle it per example
          attr_writer :vault_option

          def options
            opts_self = self
            Object.new.tap do |o|
              o.define_singleton_method(:get_option) do |sym, mandatory: false|
                opts_self.vault_option if sym == :vault
              end
              o.define_singleton_method(:unprocessed_options_with_value) { |**| {} }
              o.define_singleton_method(:option_declared?) { |_name| false }
            end
          end

          # Override vault to return the injected double directly (bypass Factory)
          attr_writer :vault_double_override

          def vault
            return @vault_instance if @vault_instance_initialized
            @vault_instance_initialized = true
            @vault_instance = @vault_double_override
          end
        end.new
      end

      before do
        host.vault_double_override = nil # default: no vault
      end

      # -----------------------------------------------------------------------
      # secure_preset_option — the private helper
      # -----------------------------------------------------------------------
      describe '#secure_preset_option (via action_preset_secure)' do
        context 'when vault is not configured' do
          it 'tells it, and leaves the preset value unchanged' do
            config_presets['my_preset'] = {'password' => secret} # HashiCorpIgnore
            expect { host.action_preset_secure(config_name: 'my_preset') }.to(raise_error(BadArgument, /a default store is required/))
            expect(config_presets['my_preset']['password']).to(eq(secret))
          end
        end

        context 'when vault is configured' do
          before { host.vault_double_override = vault_double }

          it 'moves a clear-text password into the vault and replaces it with a @vault: reference' do
            config_presets['my_preset'] = {'password' => secret} # HashiCorpIgnore
            expect(Log.log).not_to(receive(:warn))
            host.action_preset_secure(config_name: 'my_preset')
            expect(config_presets['my_preset']['password']).to(eq('@vault:my_preset.password'))
            expect(vault_store['my_preset']).to(include(password: secret))
          end

          it 'moves a clear-text secret field into the vault' do
            config_presets['my_preset'] = {'api_secret' => secret}
            host.action_preset_secure(config_name: 'my_preset')
            expect(config_presets['my_preset']['api_secret']).to(eq('@vault:my_preset.password'))
          end

          it 'tells which secrets are not moved: nested, or in the global preset' do
            config_presets['my_preset'] = {'transfer' => {'password' => secret, 'token' => '@env:TOKEN'}, 'url' => 'https://a.example.com'} # HashiCorpIgnore
            config_presets['GLOBAL'] = {'password' => secret} # HashiCorpIgnore
            warnings = []
            allow(Log.log).to(receive(:warn)) { |&block| warnings.push(block.call) }
            expect(host.action_preset_secure.data).to(eq('No secret to move to the vault.'))
            expect(warnings).to(eq(['my_preset: not moved to the vault, still in the preset: transfer.password', 'GLOBAL: not moved to the vault, still in the preset: password']))
          end

          it 'does not change the presets when the vault cannot be used' do
            config_presets['my_preset'] = {'url' => 'https://a.example.com'}
            allow(vault_double).to(receive(:set).and_raise(Secret::AuthenticationError, 'wrong password'))
            [
              {name: 'my_preset', param_name: 'password', param_value: secret},
              {name: 'my_preset', param_name: {'password' => secret}},
              {name: {'new' => {'password' => secret}, 'my_preset' => nil}}
            ].each do |arguments|
              expect { host.action_preset_set(**arguments) }.to(raise_error(Secret::AuthenticationError))
              expect(config_presets).to(eq({'my_preset' => {'url' => 'https://a.example.com'}}))
            end
          end

          it 'refuses a read only store, which is not read' do
            allow(vault_double).to(receive(:read_only?).and_return(true))
            config_presets['my_preset'] = {'password' => secret} # HashiCorpIgnore
            expect { host.action_preset_secure(config_name: 'my_preset') }.to(raise_error(BadArgument, /read only/))
            # As done by `preset set`: kept with a warning
            expect(Log.log).to(receive(:warn))
            host.send(:secure_preset_option, config_presets['my_preset'], 'my_preset', 'password')
            expect(config_presets['my_preset']['password']).to(eq(secret))
            expect(vault_double).not_to(have_received(:get))
          end

          it 'moves each kind of secret into the vault' do
            %w[token api_key apikey private_key passphrase passcode client_secret].each do |name|
              config_presets.replace('my_preset' => {name => secret})
              vault_store.clear
              host.action_preset_secure(config_name: 'my_preset')
              expect(config_presets['my_preset'][name]).to(eq('@vault:my_preset.password'), name)
              expect(vault_store['my_preset']).to(include(password: secret), name)
            end
          end

          it 'does not touch options that are not a secret, though their name contains a secret keyword' do
            preset = {'access_key' => 'ak', 'ssh_public_key' => 'pk', 'ssh_keys' => '~/.ssh/id', 'token_type' => 'Bearer', 'cache_tokens' => 'yes', 'show_secrets' => 'no', 'secret' => true, 'token' => {'a' => 1}}
            config_presets['my_preset'] = preset.dup
            host.action_preset_secure(config_name: 'my_preset')
            expect(config_presets['my_preset']).to(eq(preset))
            expect(vault_store).to(be_empty)
          end

          it 'does not touch extended values: evaluated in the preset, not in the vault' do
            preset = %w[private_key password token].zip(%w[@file:~/key.pem @env:MY_VARIABLE @json:@file:data.json]).to_h
            config_presets['my_preset'] = preset.dup
            host.action_preset_secure(config_name: 'my_preset')
            expect(config_presets['my_preset']).to(eq(preset))
            expect(vault_store).to(be_empty)
          end

          it 'moves the value given with @val:, without it' do
            config_presets['my_preset'] = {'password' => "@val:@#{secret}"}
            host.action_preset_secure(config_name: 'my_preset')
            expect(vault_store['my_preset']).to(include(password: "@#{secret}"))
          end

          it 'moves a secret that starts with @, but is not an extended value' do
            config_presets['my_preset'] = {'password' => "@#{secret}:x"}
            host.action_preset_secure(config_name: 'my_preset')
            expect(vault_store['my_preset']).to(include(password: "@#{secret}:x"))
          end

          it 'does not touch options whose name does not denote a secret' do
            config_presets['my_preset'] = {'username' => 'alice'}
            host.action_preset_secure(config_name: 'my_preset')
            expect(config_presets['my_preset']['username']).to(eq('alice'))
            expect(vault_store).to(be_empty)
          end

          it 'skips values that are already @vault: references' do
            config_presets['my_preset'] = {'password' => '@vault:my_preset.password'}
            host.action_preset_secure(config_name: 'my_preset')
            # vault should not have been written
            expect(vault_store).to(be_empty)
          end

          it 'skips nil values' do
            config_presets['my_preset'] = {'password' => nil}
            host.action_preset_secure(config_name: 'my_preset')
            expect(vault_store).to(be_empty)
          end

          it 'increments the vault label when the base label is already taken' do
            vault_store['my_preset'] = {label: 'my_preset', password: other} # HashiCorpIgnore
            config_presets['my_preset'] = {'password' => secret} # HashiCorpIgnore
            host.action_preset_secure(config_name: 'my_preset')
            expect(config_presets['my_preset']['password']).to(eq('@vault:my_preset0.password'))
            expect(vault_store['my_preset0']).to(include(password: secret))
          end

          it 'leaves secrets of the global preset in clear without opening the vault' do
            config_presets['GLOBAL'] = {'secret' => secret}
            expect(host).not_to(receive(:vault))
            host.action_preset_secure(config_name: 'GLOBAL')
            expect(config_presets['GLOBAL']['secret']).to(eq(secret))
          end

          it 'refuses a preset that does not exist' do
            expect { host.action_preset_secure(config_name: 'missing') }.to(raise_error(Cli::BadArgument, /no such preset: missing/))
            expect(vault_store).to(be_empty)
          end

          it 'processes all presets when no config_name is given' do
            config_presets['preset_a'] = {'password' => secret} # HashiCorpIgnore
            config_presets['preset_b'] = {'password' => other} # HashiCorpIgnore
            host.action_preset_secure
            expect(config_presets['preset_a']['password']).to(eq('@vault:preset_a.password'))
            expect(config_presets['preset_b']['password']).to(eq('@vault:preset_b.password'))
          end
        end
      end

      # -----------------------------------------------------------------------
      # action_preset_update — automatic vault migration
      # -----------------------------------------------------------------------
      describe '#action_preset_update' do
        # Build a host whose options returns a fixed unprocessed hash
        def host_with_options(unprocessed_hash, vault_override: nil)
          presets_captured = presets_double
          vault_captured   = vault_override

          Class.new do
            include PresetActions
            include VaultActions

            define_method(:presets) { presets_captured }

            define_method(:options) do
              opts_hash = unprocessed_hash
              Object.new.tap do |o|
                o.define_singleton_method(:unprocessed_options_with_value) { |**| opts_hash }
                o.define_singleton_method(:option_declared?) { |_name| false }
                o.define_singleton_method(:get_option) { |*| nil }
              end
            end

            define_method(:vault) do
              return @vault_instance if @vault_instance_initialized
              @vault_instance_initialized = true
              @vault_instance = vault_captured
            end
          end.new
        end

        context 'without vault' do
          it 'saves the password in clear' do
            h = host_with_options({'password' => secret, 'username' => 'bob'})
            h.action_preset_update(name: 'p1')
            expect(config_presets['p1']['password']).to(eq(secret))
          end

          it 'does not declare the global preset' do
            expect(presets_double).not_to(receive(:global_default_preset))
            h = host_with_options({'password' => secret})
            h.action_preset_update(name: 'p1')
          end
        end

        context 'with a restricted security level' do
          after { Security.instance.reset }

          it 'refuses an extended value that the level refuses, which would be evaluated later at another level' do
            Security.instance.lock('in MCP server mode', default: :high)
            h = host_with_options({'ts' => '@val:@ruby:1+1'})
            expect { h.action_preset_update(name: 'p1') }.to(raise_error(BadArgument, /cannot store @ruby:/))
            expect(config_presets).to(be_empty)
          end

          it 'refuses command of option ui' do
            Security.instance.lock('in MCP server mode', default: :high)
            option = Option::Value.new(option: :ui, allowed: [Hash, String], schema: Schema::Registry::UI_OPTIONS)
            h = host_with_options({'ui' => {'command' => ['/bin/true']}})
            allow(h).to(receive(:options).and_return(double('options', unprocessed_options_with_value: {'ui' => {'command' => ['/bin/true']}}, option_declared?: true, option_def: option)))
            expect { h.action_preset_update(name: 'p1') }.to(raise_error(BadArgument, /option ui.command: disabled by security level high/))
            expect { h.action_preset_set(name: 'p1', param_name: 'ui.command', param_value: ['/bin/true']) }.to(raise_error(BadArgument, /ui.command/))
          end

          it 'refuses an option that requires a lower level' do
            Security.instance.lock('in MCP server mode', default: :high)
            h = host_with_options({'notify_template' => 'x'})
            option = Option::Value.new(option: :notify_template, security: :low)
            allow(h).to(receive(:options).and_return(double('options', unprocessed_options_with_value: {'notify_template' => 'x'}, option_declared?: true, option_def: option)))
            expect { h.action_preset_update(name: 'p1') }.to(raise_error(BadArgument, /option notify_template: disabled by security level high/))
          end
        end

        context 'with vault' do
          it 'automatically moves the password to the vault' do
            h = host_with_options({'password' => secret, 'username' => 'bob'}, vault_override: vault_double)
            h.action_preset_update(name: 'p1')
            expect(config_presets['p1']['password']).to(eq('@vault:p1.password'))
            expect(vault_store['p1']).to(include(password: secret))
          end

          it 'leaves non-secret fields in clear' do
            h = host_with_options({'password' => secret, 'username' => 'bob'}, vault_override: vault_double)
            h.action_preset_update(name: 'p1')
            expect(config_presets['p1']['username']).to(eq('bob'))
          end
        end

        context 'with options (deprecated)' do
          it 'warns with the set command to use, without secret value' do
            h = host_with_options({'url' => 'https://a.example.com', 'password' => secret, 'out' => {'level' => 'data'}})
            expect(Log.log).to(receive(:warn)) do |&block|
              message = block.call
              expect(message).to(include('deprecated'))
              expect(message).to(include('ascli config preset set p1 @: url=https://a.example.com out.level=data'))
              expect(message).to(include('secret parameters'))
              expect(message).not_to(include(secret))
            end
            h.action_preset_update(name: 'p1')
            expect(config_presets['p1']['url']).to(eq('https://a.example.com'))
          end

          it 'quotes words of the command for a shell' do
            h = host_with_options({})
            expect(h.send(:set_command_hint, 'p 1', {'ts' => {'source' => "it's"}})).to(eq(%q{ascli config preset set 'p 1' @: 'ts.source=it'\''s'}))
          end

          it 'gives a null value as @none:' do
            h = host_with_options({})
            expect(h.send(:set_command_hint, 'p1', {'url' => nil})).to(eq('ascli config preset set p1 @: url=@none:'))
          end
        end
      end

      # -----------------------------------------------------------------------
      # action_preset_delete — default declarations
      # -----------------------------------------------------------------------
      describe '#action_preset_delete' do
        it 'removes default declarations referring to the deleted preset' do
          config_presets['p1'] = {'url' => 'https://example.com'}
          config_presets['p2'] = {}
          config_presets['default'] = {'aoc' => 'p1', 'node' => 'p1', 'server' => 'p2'}
          host.action_preset_delete(name: 'p1')
          expect(config_presets.key?('p1')).to(be(false))
          expect(config_presets['default']).to(eq({'server' => 'p2'}))
        end
      end

      # -----------------------------------------------------------------------
      # action_preset_get — scalar secret is declared (no key name in Result::Text)
      # -----------------------------------------------------------------------
      describe '#action_preset_get' do
        # Values of secrets are generated, none in source: short, so hidden only as a whole string
        let(:secret) { SecureRandom.alphanumeric(6) }
        let(:username) { SecureRandom.alphanumeric(6) }

        before { config_presets['p1'] = {'username' => username, 'password' => secret} } # HashiCorpIgnore

        it 'declares a secret value' do
          expect(host.action_preset_get(name: 'p1', param_name: 'password').data).to(eq(secret))
          expect(Secret::Hider.instance.hidden_copy(secret)).not_to(eq(secret))
        end

        it 'does not declare a non-secret value' do
          expect(host.action_preset_get(name: 'p1', param_name: 'username').data).to(eq(username))
          expect(Secret::Hider.instance.hidden_copy(username)).to(eq(username))
        end

        it 'shows an extended value that is not a String as config echo does' do
          config_presets['p1'].merge!('n' => '@none:', 'l' => '@json:[1,2]', 'h' => '@json:{"a":1}')
          expect(host.action_preset_get(name: 'p1', param_name: 'n')).to(be_a(Result::Null))
          expect(host.action_preset_get(name: 'p1', param_name: 'l')).to(be_a(Result::ValueList))
          expect(host.action_preset_get(name: 'p1', param_name: 'h').data).to(eq({'a' => 1}))
        end

        it 'shows a value stored as a list, a Boolean or a Hash' do
          config_presets['p1'].merge!('ssh_keys' => ['~/.ssh/id_rsa'], 'b' => true, 'h' => {'a' => 1})
          result = host.action_preset_get(name: 'p1', param_name: 'ssh_keys')
          expect(result).to(be_a(Result::ValueList))
          expect(result.data).to(eq(['~/.ssh/id_rsa']))
          expect(host.action_preset_get(name: 'p1', param_name: 'b')).to(be_a(Result::Text))
          expect(host.action_preset_get(name: 'p1', param_name: 'h').data).to(eq({'a' => 1}))
        end
      end

      # -----------------------------------------------------------------------
      # Presets and entries of the vault shown to a client: a secret can be stored under any name
      # -----------------------------------------------------------------------
      describe 'configuration shown at security levels medium and high' do
        let(:hidden) { Secret::Hider.instance.hidden_marker }
        let(:preset) { {'url' => 'https://server.example.com', 'username' => 'user1', 'key' => secret, '_comment' => 'server of tests', 'sub' => {'value' => other}, 'flag' => true} }

        before do
          config_presets['p1'] = preset
          config_presets['default'] = {'server' => 'p1'}
          config_presets['config'] = {'version' => '4.0.0'}
          host.define_singleton_method(:formatter) { Object.new.tap { |f| f.define_singleton_method(:hide_secrets) { |data| Secret::Hider.instance.hidden_copy(data) } } }
          allow(presets_double).to(receive(:lookup_preset).and_return(preset))
          host.vault_double_override = vault_double
          vault_store['lbl'] = {label: 'lbl', url: 'https://server.example.com', username: 'user1', description: 'entry of tests', value: secret}
          allow(vault_double).to(receive(:all).and_return(vault_store.values))
          host.define_singleton_method(:vault_required) { vault }
        end

        after { Security.instance.reset }

        it 'shows every value that is not a secret by its name at level low' do
          expect(host.action_preset_show(name: 'p1').data).to(eq(preset))
          expect(host.action_preset_get(name: 'p1', param_name: 'key').data).to(eq(secret))
          expect(host.action_preset_lookup(criteria: {'url' => 'https://server.example.com', 'username' => 'user1'}).data).to(eq(preset))
          expect(host.action_preset_overview.data).to(include({'preset' => 'p1', 'parameter' => 'key', 'value' => secret}))
          expect(host.action_vault_show(label: 'lbl').data).to(eq(vault_store['lbl']))
          expect(host.action_vault_list.data).to(eq(vault_store.values))
        end

        %w[medium high].each do |level|
          context "with level #{level}" do
            let(:shown) { preset.merge('key' => hidden, 'sub' => {'value' => hidden}) }

            before { Security.instance.options = {'level' => level} }

            it 'shows the names of the parameters of a preset, and only the values of its URL, user name and comments' do
              expect(host.action_preset_show(name: 'p1').data).to(eq(shown))
              expect(host.action_preset_lookup(criteria: {'url' => 'https://server.example.com', 'username' => 'user1'}).data).to(eq(shown))
              expect(config_presets['p1']['key']).to(eq(secret))
            end

            it 'hides a single parameter of a preset, unless it is its URL or user name' do
              expect(host.action_preset_get(name: 'p1', param_name: 'key').data).to(eq(hidden))
              expect(host.action_preset_get(name: 'p1', param_name: 'sub').data).to(eq({'value' => hidden}))
              expect(host.action_preset_get(name: 'p1', param_name: 'sub.value').data).to(eq(hidden))
              expect(host.action_preset_get(name: 'p1', param_name: 'url').data).to(eq('https://server.example.com'))
              expect(host.action_preset_get(name: 'p1', param_name: 'username').data).to(eq('user1'))
            end

            it 'shows the default presets of plugins and the version of the configuration' do
              expect(host.action_preset_show(name: 'default').data).to(eq({'server' => 'p1'}))
              expect(host.action_preset_get(name: 'default', param_name: 'server').data).to(eq('p1'))
              rows = host.action_preset_overview.data
              expect(rows).to(include({'preset' => 'default', 'parameter' => 'server', 'value' => 'p1'}, {'preset' => 'config', 'parameter' => 'version', 'value' => '4.0.0'}))
            end

            it 'lists all presets with the same values hidden' do
              rows = host.action_preset_overview.data.select { |row| row['preset'].eql?('p1') }
              expect(rows.to_h { |row| [row['parameter'], row['value']] }).to(eq(shown))
            end

            it 'shows of an entry of the vault only its label, URL, user name and description' do
              entry = vault_store['lbl'].merge(value: hidden)
              expect(host.action_vault_show(label: 'lbl').data).to(eq(entry))
              expect(host.action_vault_list.data).to(eq([entry]))
            end
          end
        end
      end

      # -----------------------------------------------------------------------
      # GLOBAL keyword: global default preset, created only by actions writing in it
      # -----------------------------------------------------------------------
      describe 'GLOBAL preset name' do
        before { config_presets['GLOBAL'] = {'url' => 'https://example.com'} }

        it 'does not create the global preset when reading it' do
          host.action_preset_show(name: 'GLOBAL')
          host.action_preset_get(name: 'GLOBAL', param_name: 'url')
          expect(presets_double).to(have_received(:global_default_preset).with(create: false).twice)
        end

        it 'creates the global preset when writing in it' do
          host.action_preset_set(name: 'GLOBAL', param_name: 'format', param_value: 'json')
          expect(presets_double).to(have_received(:global_default_preset).with(create: true))
        end

        it 'raises BadArgument for an unknown preset' do
          expect { host.action_preset_show(name: 'nope') }.to(raise_error(BadArgument, /no such preset: nope/))
        end
      end

      # -----------------------------------------------------------------------
      # action_preset_set — automatic vault migration
      # -----------------------------------------------------------------------
      describe '#action_preset_set' do
        before { config_presets['p1'] = {} }

        context 'with vault' do
          before { host.vault_double_override = vault_double }

          it 'automatically secures a password set via action_preset_set' do
            host.action_preset_set(name: 'p1', param_name: 'password', param_value: secret)
            expect(config_presets['p1']['password']).to(eq('@vault:p1.password'))
          end

          it 'does not alter a non-secret option' do
            host.action_preset_set(name: 'p1', param_name: 'url', param_value: 'https://example.com')
            expect(config_presets['p1']['url']).to(eq('https://example.com'))
            expect(vault_store).to(be_empty)
          end
        end

        # Converted, or split with dot-notation, a secret as key name would not be hidden in results
        context 'with a secret as parameter name' do
          before { Secret::Hider.instance.add_secret_values(secret) }

          after { Security.instance.reset }

          %w[medium high].each do |level|
            it "is refused with level #{level}" do
              Security.instance.options = {'level' => level}
              expect { host.action_preset_set(name: 'p1', param_name: secret, param_value: 'v') }
                .to(raise_error(BadArgument, /preset parameter name: cannot process a secret at security level #{level}.*give a name that is not a secret/))
              expect(config_presets['p1']).to(be_empty)
            end
          end

          it 'is allowed with level low' do
            host.action_preset_set(name: 'p1', param_name: secret, param_value: 'v')
            expect(config_presets['p1']).to(eq({secret => 'v'}))
          end
        end

        context 'with a Hash of parameters' do
          it 'merges deeply, with option names converted, and removes keys with nil' do
            config_presets['p1'] = {'url' => 'https://a.example.com', 'username' => 'bob', 'out' => {'format' => 'json', 'level' => 'data'}}
            host.action_preset_set(name: 'p1', param_name: {'username' => nil, 'out' => {'level' => nil, 'pivot' => 'single'}, 'log-level' => 'info'})
            expect(config_presets['p1']).to(eq({'url' => 'https://a.example.com', 'out' => {'format' => 'json', 'pivot' => 'single'}, 'log_level' => 'info'}))
          end

          it 'refuses a third argument' do
            expect { host.action_preset_set(name: 'p1', param_name: {'a' => 1}, param_value: 'x') }.to(raise_error(BadArgument, /no other argument/))
          end
        end

        context 'with a Hash of presets' do
          it 'merges into several presets, and deletes a preset with nil, and its default declarations' do
            config_presets['p2'] = {'url' => 'https://b.example.com'}
            config_presets['default'] = {'server' => 'p2', 'aoc' => 'p1'}
            host.action_preset_set(name: {'p1' => {'url' => 'https://a.example.com'}, 'p2' => nil})
            expect(config_presets['p1']).to(eq({'url' => 'https://a.example.com'}))
            expect(config_presets.key?('p2')).to(be(false))
            expect(config_presets['default']).to(eq({'aoc' => 'p1'}))
          end

          it 'refuses to change the config section' do
            expect { host.action_preset_set(name: {'config' => {'version' => 'x'}}) }.to(raise_error(BadArgument, /section config/))
          end

          it 'refuses a value that is not a Hash' do
            expect { host.action_preset_set(name: {'p1' => 'x'}) }.to(raise_error(BadArgument, /parameters of preset p1/))
          end
        end

        context 'with a parameter name' do
          it 'removes the parameter with nil' do
            config_presets['p1'] = {'url' => 'https://a.example.com', 'username' => 'bob'}
            host.action_preset_set(name: 'p1', param_name: 'username', param_value: nil)
            expect(config_presets['p1']).to(eq({'url' => 'https://a.example.com'}))
          end

          it 'requires a Hash or a parameter' do
            expect { host.action_preset_set(name: 'p1') }.to(raise_error(BadArgument, /expecting <Hash> of parameters/))
          end
        end
      end
    end
  end
end
