# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Cli::Security and its use by ExtendedValue — no server, no config file needed.

require_relative '../lib/aspera/cli/security'
require_relative '../lib/aspera/cli/extended_value'
require_relative '../lib/aspera/cli/preset_manager'
require_relative '../lib/aspera/cli/option/value'
require_relative '../lib/aspera/cli/command'
require_relative '../lib/aspera/schema/registry'
require 'base64'
require 'zlib'
require 'fileutils'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(Security) do
      subject(:security) { described_class.instance }

      # Temporary folder: on macOS, its real path differs (symbolic link /var -> /private/var)
      let(:folder) { Dir.mktmpdir }
      let(:allowed_folder) { File.join(folder, 'allowed').tap { |path| Dir.mkdir(path) } }
      let(:allowed_file) { File.join(allowed_folder, 'key.pem').tap { |path| File.write(path, 'in folder') } }
      let(:other_file) { File.join(folder, 'other.txt').tap { |path| File.write(path, 'other') } }

      after do
        security.reset
        FileUtils.rm_rf(folder)
      end

      def evaluate(value) = ExtendedValue.instance.evaluate(value, context: 'test')

      # Value that decodes to an extended value: inserted as is by @extend:, not evaluated again
      def extend_file(path) = "@extend:@base64:#{Base64.strict_encode64("@file:#{path}@")}@"

      describe 'level low (default)' do
        it 'allows all extended values' do
          ENV['ASCLI_TEST_SECURITY'] = 'value'
          expect(security.level).to(eq(:low))
          expect(evaluate("@file:#{other_file}")).to(eq('other'))
          expect(evaluate(extend_file(other_file))).to(eq("@file:#{other_file}@"))
          expect(evaluate('@ruby:1+1')).to(eq(2))
          expect(evaluate('@env:ASCLI_TEST_SECURITY')).to(eq('value'))
          expect(evaluate("@zlib:#{Zlib::Deflate.deflate('value')}")).to(eq('value'))
        ensure
          ENV.delete('ASCLI_TEST_SECURITY')
        end
      end

      describe 'level high' do
        before { security.options = {'level' => 'high'} }

        it 'refuses @ruby:, @file:, @uri:, @env: and @zlib:' do
          ['@ruby:1+1', "@file:#{other_file}", "@uri:file://#{other_file}", '@env:HOME', "@zlib:#{Zlib::Deflate.deflate('value')}"].each do |value|
            expect { evaluate(value) }.to(raise_error(BadArgument, /extended value is disabled by security level high/))
          end
        end

        it 'refuses @zlib: before decompressing, in MCP server mode' do
          security.reset
          security.lock('in MCP server mode', default: :high)
          bomb = Zlib::Deflate.deflate(Zlib::Deflate.deflate("\0" * 10_000_000, Zlib::BEST_COMPRESSION), Zlib::BEST_COMPRESSION)
          expect(Zlib::Inflate).not_to(receive(:inflate))
          expect { evaluate("@zlib:@zlib:#{bomb}") }.to(raise_error(BadArgument, /@zlib: extended value is disabled by security level high/))
        end

        it 'does not evaluate @file: in a value decoded by @extend:' do
          expect(evaluate(extend_file(other_file))).to(eq("@file:#{other_file}@"))
        end

        it 'refuses @file: in a preset written with an encoded value' do
          presets = PresetManager.new(config_file: File.join(folder, 'config.yaml'))
          presets.set_key('x', 'k', evaluate("@base64:#{Base64.strict_encode64("@file:#{other_file}")}"))
          expect { presets.by_name('x.k') }.to(raise_error(BadArgument, /@file: extended value is disabled by security level high/))
        end

        it 'allows other extended values' do
          expect(evaluate('@json:{"a":1}')).to(eq({'a' => 1}))
        end

        it 'refuses to read a file for a command' do
          expect { security.read_file(other_file) }.to(raise_error(BadArgument, /reading files is disabled by security level high/))
        end
      end

      describe 'level medium' do
        before { security.options = {'level' => 'medium', 'allowed_paths' => [allowed_folder, other_file]} }

        it 'reads files in allowed paths' do
          expect(evaluate("@file:#{allowed_file}")).to(eq('in folder'))
          expect(evaluate("@file:#{other_file}")).to(eq('other'))
        end

        it 'reads a file in allowed paths as text or bytes, for a command' do
          binary = File.join(allowed_folder, 'data.bin').tap { |path| File.binwrite(path, "\xFF\x00".b) }
          expect(security.read_file(allowed_file)).to(eq('in folder'))
          expect(security.read_file(binary, binmode: true)).to(eq("\xFF\x00".b))
          expect(security.read_file(binary, binmode: true).encoding).to(eq(Encoding::BINARY))
          expect { security.read_file(File.join(folder, 'outside.txt')) }.to(raise_error(BadArgument, /no such file in security.allowed_paths/))
        end

        it 'refuses files outside of allowed paths, also with .. or a symbolic link, and missing files' do
          outside = File.join(folder, 'outside.txt').tap { |path| File.write(path, 'outside') }
          link = File.join(allowed_folder, 'link').tap { |path| File.symlink(outside, path) }
          [outside, File.join(allowed_folder, '..', 'outside.txt'), link, File.join(allowed_folder, 'missing')].each do |path|
            expect { evaluate("@file:#{path}") }.to(raise_error(BadArgument, /no such file in security.allowed_paths/))
          end
        end

        it 'refuses @ruby:, @uri:, @env: and @zlib:' do
          ['@ruby:1+1', "@uri:file://#{allowed_file}", '@env:HOME', "@zlib:#{Zlib::Deflate.deflate('value')}"].each do |value|
            expect { evaluate(value) }.to(raise_error(BadArgument, /extended value is disabled by security level medium/))
          end
        end

        # A file found by a command in a folder it reads (e.g. `config ascp logs <folder>`) is skipped when outside of allowed paths
        it 'tells if a path found in a folder can be read: not through a symbolic link outside of allowed paths' do
          outside = File.join(folder, 'outside').tap { |path| Dir.mkdir(path) }
          link = File.join(allowed_folder, 'link').tap { |path| File.symlink(outside, path) }
          expect(security.readable_path?(allowed_file)).to(be(true))
          [outside, link, File.join(allowed_folder, 'missing')].each { |path| expect(security.readable_path?(path)).to(be(false)) }
        end
      end

      # Secret read by @secret: on terminal
      describe 'secret processed by another extended value' do
        let(:secret) { SecureRandom.alphanumeric(12) }

        around do |example|
          saved = Environment.instance.url_method
          Environment.instance.url_method = :text
          example.run
        ensure
          Environment.instance.url_method = saved
        end

        before { type_on_terminal(secret) }

        it 'is allowed with level low' do
          expect(evaluate('@list:@secret:pw')).to(eq(secret[1..].split(secret[0])))
          expect(evaluate('@extend:<@secret:pw@>')).to(eq("<#{secret}>"))
        end

        %w[medium high].each do |level|
          it "is refused with level #{level}, also in @extend: (a short secret is hidden only as whole value)" do
            security.options = {'level' => level}
            expect { evaluate('@list:@secret:pw') }.to(raise_error(BadArgument, /@list: cannot process a secret at security level #{level}/))
            expect { evaluate('@json:@secret:pw') }.to(raise_error(BadArgument, /@json: cannot process a secret/))
            type_on_terminal(SecureRandom.alphanumeric(6))
            expect { evaluate('@extend:<@secret:pw@>') }.to(raise_error(BadArgument, /@extend: cannot process a secret/))
          end
        end

        it 'is allowed with level high as whole value, and other values can be processed' do
          security.options = {'level' => 'high'}
          expect(evaluate('@secret:pw')).to(eq(secret))
          expect(evaluate("@json:@base64:#{Base64.strict_encode64('{"a":1}')}")).to(eq({'a' => 1}))
          expect(evaluate('@extend:<@base64:YQ==@>')).to(eq('<a>'))
        end

        it 'gives how to use the secret, and where to set the level' do
          security.lock('in test', default: :high)
          expect { evaluate('@list:@secret:pw') }.to(raise_error(BadArgument, /give the secret as the whole value, or use level low \(option security when starting/))
        end
      end

      describe '#options=' do
        it 'refuses a missing allowed path' do
          expect { security.options = {'level' => 'medium', 'allowed_paths' => [File.join(folder, 'missing')]} }
            .to(raise_error(BadArgument, /no such file or folder/))
        end

        it 'refuses a sub-option marked `x-security` in the schema, however it is given' do
          option = Option::Value.new(option: :out, allowed: [Hash, String], schema: Schema::Registry::OUT_OPTIONS)
          security.lock('in MCP server mode', default: :high)
          expect { option.assign_value({'file' => '/tmp/x'}, source: :cmdline) }.to(raise_error(BadArgument, /option out.file: disabled by security level high/))
          expect { option.assign_value({'format' => 'json'}, source: :cmdline) }.not_to(raise_error)
          expect { option.check_security({file: '/tmp/x'}) }.to(raise_error(BadArgument, /out.file/))
          ui = Option::Value.new(option: :ui, allowed: [Hash, String], schema: Schema::Registry::UI_OPTIONS)
          expect { ui.assign_value({'command' => ['x']}, source: :preset) }.to(raise_error(BadArgument, /ui.command/))
          expect { ui.assign_value({'mode' => 'terminal'}, source: :preset) }.not_to(raise_error)
        end

        # `mcp server` executes one command at a time: a client could keep the others waiting for ever
        it 'refuses a value above `x-security-max` in the schema when a client gives it, not when the operator does, nor at level low' do
          new_option = -> { Option::Value.new(option: :http, allowed: Hash, schema: Schema::Registry::HTTP_OPTIONS) }
          accepted = {'retry_max' => 3, 'retry_sleep' => '1m', 'open_timeout' => 60, 'read_timeout' => '5m', 'write_timeout' => 300.0}
          refused = {'retry_max' => 1_000_000_000, 'retry_sleep' => '1000d', 'open_timeout' => 61, 'read_timeout' => '5m 1s', 'write_timeout' => 300.5}
          client = %i[cmdline preset]
          operator = %i[default env]
          %i[high medium].each do |level|
            security.reset
            security.options = {'level' => level.to_s}
            expect { new_option.call.assign_value(accepted, source: :cmdline) }.not_to(raise_error)
            refused.each do |key, value|
              client.each do |source|
                expect { new_option.call.assign_value({key => value}, source: source) }.to(raise_error(BadArgument, /option http.#{key}: maximum \d+ at security level #{level}/))
              end
            end
            expect { new_option.call.assign_value({'retry_sleep' => 'soon'}, source: :cmdline) }.to(raise_error(BadArgument, /retry_sleep: Invalid duration: soon/))
            operator.each { |source| expect { new_option.call.assign_value(refused, source: source) }.not_to(raise_error) }
            expect { new_option.call.assign_value(refused, source: :preset, configured: true) }.not_to(raise_error)
          end
          security.reset
          expect { new_option.call.assign_value(refused, source: :cmdline) }.not_to(raise_error)
        end

        it 'does not wait for a long delay asked by a server, but at level low' do
          expect(security.retry_delay_allowed?(1_000_000)).to(be(true))
          security.lock('in MCP server mode', default: :high)
          expect([60, 61].map { |delay| security.retry_delay_allowed?(delay) }).to(eq([true, false]))
        end

        it 'does not restrict values set by the program or by the environment of the process' do
          security.lock('in MCP server mode', default: :high)
          %i[default code env].each { |source| expect { Option::Value.new(option: :home, security: :low).assign_value('/x', source: source) }.not_to(raise_error) }
          %i[cmdline preset plugin_preset].each { |source| expect { Option::Value.new(option: :home, security: :low).assign_value('/x', source: source) }.to(raise_error(BadArgument)) }
        end

        it 'refuses option config_file from the command line and presets, accepts it at level low' do
          security.lock('in MCP server mode', default: :high)
          %i[cmdline preset plugin_preset].each { |source| expect { Option::Value.new(option: :config_file, security: :low).assign_value('/x', source: source) }.to(raise_error(BadArgument, /option config_file: disabled by security level high/)) }
          %i[default code env].each { |source| expect { Option::Value.new(option: :config_file, security: :low).assign_value('/x', source: source) }.not_to(raise_error) }
          security.reset
          expect { Option::Value.new(option: :config_file, security: :low).assign_value('/x', source: :cmdline) }.not_to(raise_error)
        end

        it 'refuses option config_file at level medium' do
          security.options = {'level' => 'medium'}
          expect { Option::Value.new(option: :config_file, security: :low).assign_value('/x', source: :cmdline) }.to(raise_error(BadArgument, /option config_file: disabled by security level medium/))
        end

        it 'refuses options vault and vault_password from the command line and presets, accepts them at level low' do
          security.lock('in MCP server mode', default: :high)
          refused = %i[cmdline preset plugin_preset]
          accepted = %i[default code env]
          {vault: [[Hash], {'default' => 'f'}], vault_password: [Option::Type::STRING, 'x']}.each do |option, (types, value)|
            refused.each { |source| expect { Option::Value.new(option: option, security: :low, allowed: types).assign_value(value, source: source) }.to(raise_error(BadArgument, /option #{option}: disabled by security level high/)) }
            accepted.each { |source| expect { Option::Value.new(option: option, security: :low, allowed: types).assign_value(value, source: source) }.not_to(raise_error) }
          end
          security.reset
          expect { Option::Value.new(option: :vault, security: :low, allowed: [Hash]).assign_value({'default' => 'f'}, source: :cmdline) }.not_to(raise_error)
        end

        it 'refuses an unknown level' do
          expect { security.options = {'level' => 'none'} }.to(raise_error(BadArgument, /security.level: expecting one of/))
        end
      end

      describe '#lock' do
        it 'sets the level when not set by option' do
          security.lock('in test', default: :high)
          expect(security.level).to(eq(:high))
        end

        it 'keeps the level set by option' do
          security.options = {'level' => 'medium', 'allowed_paths' => [allowed_folder]}
          security.lock('in test', default: :high)
          expect(security.level).to(eq(:medium))
        end

        it 'refuses changes, but accepts the same value again (e.g. from a preset read for each command), or no value' do
          security.options = {'level' => 'medium', 'allowed_paths' => [allowed_folder]}
          security.lock('in test', default: :high)
          expect { security.options = {'level' => 'medium', 'allowed_paths' => [allowed_folder]} }.not_to(raise_error)
          expect { security.options = {} }.not_to(raise_error)
          [{'level' => 'low'}, {'level' => 'medium', 'allowed_paths' => [folder]}, {'level' => 'medium'}].each do |value|
            expect { security.options = value }.to(raise_error(BadArgument, /security cannot be changed in test/))
          end
          expect(security.level).to(eq(:medium))
        end
      end

      describe '#writable_path' do
        let(:writable_folder) { File.join(folder, 'writable').tap { |path| Dir.mkdir(path) } }

        before { security.lock('in MCP server mode', default: :high) }

        it 'allows any path at level low' do
          security.reset
          expect(security.writable_path(File.join(folder, 'any', 'file.rb'))).to(eq(File.join(folder, 'any', 'file.rb')))
        end

        it 'refuses all paths when none is writable' do
          expect { security.writable_path(File.join(folder, 'file.rb')) }.to(raise_error(BadArgument, /writing is refused by security level high/))
        end

        it 'allows files, existing or not, in writable paths, and refuses others, also with .. or a symbolic link' do
          security.reset
          security.options = {'level' => 'high', 'writable_paths' => [writable_folder]}
          expect(security.writable_path(File.join(writable_folder, 'sub', 'new.txt'))).to(eq(File.join(File.realpath(writable_folder), 'sub', 'new.txt')))
          expect { security.writable_path(File.join(writable_folder, '..', 'plugins', 'x.rb')) }.to(raise_error(BadArgument))
          expect { security.writable_path("#{writable_folder}-other/x") }.to(raise_error(BadArgument))
          link = File.join(writable_folder, 'link')
          File.symlink(folder, link)
          expect { security.writable_path(File.join(link, 'x.rb')) }.to(raise_error(BadArgument))
        end

        it 'refuses a symbolic link to a missing file or folder: writing would create it where the link points' do
          security.reset
          security.options = {'level' => 'medium', 'writable_paths' => [writable_folder]}
          outside = File.join(folder, 'plugins', 'evil.rb')
          File.symlink(outside, File.join(writable_folder, 'out'))
          File.symlink(File.join(folder, 'missing_dir'), File.join(writable_folder, 'dir'))
          expect { security.writable_path(File.join(writable_folder, 'out')) }.to(raise_error(BadArgument, /symbolic link to a missing file/))
          expect { security.writable_path(File.join(writable_folder, 'dir', 'x.rb')) }.to(raise_error(BadArgument, /symbolic link to a missing file/))
          expect { security.writable_path(outside) }.to(raise_error(BadArgument, /not in security.writable_paths/))
          # A link to an existing file in writable paths is allowed
          File.write(File.join(writable_folder, 'target.txt'), 'x')
          File.symlink(File.join(writable_folder, 'target.txt'), File.join(writable_folder, 'ok'))
          expect(security.writable_path(File.join(writable_folder, 'ok'))).to(eq(File.join(File.realpath(writable_folder), 'target.txt')))
        end

        it 'allows the folder of a command, while it is executed' do
          file = File.join(writable_folder, 'new.txt')
          security.with_own_folder(writable_folder) do
            expect(security.writable_path(file)).to(eq(File.join(File.realpath(writable_folder), 'new.txt')))
            expect { security.writable_path(File.join(writable_folder, '..', 'new.txt')) }.to(raise_error(BadArgument))
          end
          expect { security.writable_path(file) }.to(raise_error(BadArgument))
          expect { security.with_own_folder(writable_folder) { raise(Cli::Error, 'failure') } }.to(raise_error(Cli::Error, 'failure'))
          expect { security.writable_path(file) }.to(raise_error(BadArgument))
        end

        it 'cannot be changed when locked' do
          expect { security.options = {'writable_paths' => [writable_folder]} }.to(raise_error(BadArgument, /cannot be changed/))
        end
      end

      describe '#check_level' do
        it 'allows any feature without attribute, and `low` features at level low' do
          expect { security.check_level(nil, 'x') }.not_to(raise_error)
          expect { security.check_level(:low, 'x') }.not_to(raise_error)
          expect(security.allowed?(:high)).to(be(true))
        end

        it 'refuses features above their level, and tells how to allow them' do
          security.lock('in MCP server mode', default: :high)
          expect { security.check_level(:low, 'option notify_template') }.to(raise_error(BadArgument, /option notify_template: disabled by security level high: use level low/))
          expect { security.check_level(:medium, 'x') }.to(raise_error(BadArgument, /use level medium/))
          expect { security.check_level(:high, 'x') }.not_to(raise_error)
        end

        it 'allows `medium` features at level medium only up to medium' do
          security.lock('in MCP server mode', default: :medium)
          expect { security.check_level(:medium, 'x') }.not_to(raise_error)
          expect { security.check_level(:low, 'x') }.to(raise_error(BadArgument))
        end
      end

      describe 'attribute `security:`' do
        it 'refuses to set an option from command line or preset above its level, not from the program' do
          option = Option::Value.new(option: :notify_template, security: :low)
          security.lock('in MCP server mode', default: :high)
          expect { option.assign_value('<%= 1 %>', source: :cmdline) }.to(raise_error(BadArgument, /option notify_template: disabled by security level high/))
          expect { option.assign_value('<%= 1 %>', source: :preset) }.to(raise_error(BadArgument))
          expect { option.assign_value('<%= 1 %>', source: :default) }.not_to(raise_error)
          expect(option.value).to(eq('<%= 1 %>'))
        end

        it 'allows the option at level low' do
          option = Option::Value.new(option: :notify_template, security: :low)
          expect { option.assign_value('x', source: :cmdline) }.not_to(raise_error)
        end

        it 'refuses an unknown level' do
          expect { Option::Value.new(option: :x, security: :none) }.to(raise_error(Aspera::AssertError))
          expect { Command.new(id: :x, description: 'x', security: :none) }.to(raise_error(Aspera::AssertError))
        end

        it 'refuses a command above its level' do
          expect(Security.instance.allowed?(Command.new(id: :x, description: 'x', security: :low).security)).to(be(true))
          security.lock('in MCP server mode', default: :high)
          expect(security.allowed?(Command.new(id: :x, description: 'x', security: :low).security)).to(be(false))
        end
      end

      describe '#shown_configuration' do
        # Values are generated, none in source
        let(:text) { SecureRandom.alphanumeric(12) }
        let(:data) do
          {
            'url' => 'https://server.example.com', 'username' => 'user1', 'key' => text, 'count' => 3, 'flag' => true, 'none' => nil,
            'sub' => {'url' => 'https://other.example.com', 'value' => text}, 'list' => [text, {username: 'user2', other: text}]
          }
        end
        let(:hidden) { Secret::Hider.instance.hidden_marker }

        # @return [Object] What a client sees of the data: values of `url` and `username` only
        def shown = security.shown_configuration(data) { |key| %w[url username].include?(key.to_s) }

        it 'shows the configuration as is at level low' do
          expect(shown).to(eq(data))
        end

        it 'shows only the names, and the values of the keys that are given, at levels medium and high' do
          %w[medium high].each do |level|
            security.reset
            security.options = {'level' => level}
            expect(shown).to(eq({
              'url' => 'https://server.example.com', 'username' => 'user1', 'key' => hidden, 'count' => hidden, 'flag' => true, 'none' => nil,
              'sub' => {'url' => 'https://other.example.com', 'value' => hidden}, 'list' => [hidden, {username: 'user2', other: hidden}]
            }))
          end
          # Not modified
          expect(data['key']).to(eq(text))
        end
      end

      describe '#check_stored_value' do
        it 'accepts any value at level low' do
          expect { security.check_stored_value({'a' => ['@ruby:1']}, 'preset') }.not_to(raise_error)
        end

        it 'refuses at level high a value that holds a refused extended value, at any depth' do
          security.lock('in MCP server mode', default: :high)
          expect { security.check_stored_value('@val:@ruby:1+1', 'preset option p') }.to(raise_error(BadArgument, /cannot store @ruby:/))
          expect { security.check_stored_value({'a' => ['@env:HOME']}, 'preset') }.to(raise_error(BadArgument, /@env:/))
          expect { security.check_stored_value('@json:{"a":1}', 'preset') }.not_to(raise_error)
        end
      end

      # A secret of the server's configuration (preset, vault, environment) must not be sent to a `url` that is not in its configuration (e.g. chosen by a client).
      describe '#check_credential_host' do
        let(:secret) { SecureRandom.hex(16) }
        let(:configured_url) { 'https://server.example.com' }
        let(:client_url) { 'https://elsewhere.example.com' }

        # @param secret_source [Symbol] source of the option holding the secret
        # @param url_source    [Symbol] source of option `url`
        def check(level, secret_source, url_source, url: client_url)
          security.options = {'level' => level}
          security.check_credential_host(what: 'option password', secret: secret, secret_source: secret_source, url: url, url_source: url_source)
        end

        it 'refuses, at level medium and high, a secret read from the configuration sent to a URL that is not in it, whatever the source of the option' do
          security.add_configured({'url' => configured_url, 'password' => secret})
          %w[medium high].each do |level|
            # e.g. `--preset=myserver --url=...`
            expect { check(level, :preset, :cmdline) }.to(raise_error(BadArgument, /a secret of the configuration cannot be sent to a URL that is not in the configuration at security level #{level}/))
            # e.g. `--password=@preset:myserver.password --url=...`
            expect { check(level, :cmdline, :cmdline) }.to(raise_error(BadArgument, /security level #{level}/))
            # e.g. `--preset=@json:{"url":"...","password":"@preset:myserver.password"}`: a preset given by the client
            expect { check(level, :preset, :preset) }.to(raise_error(BadArgument, /security level #{level}/))
          end
        end

        it 'refuses a secret of the environment sent to a URL that is not in the configuration' do
          expect { check('high', :env, :interactive) }.to(raise_error(BadArgument, /security level high/))
        end

        it 'allows a secret of the configuration sent to a URL of the configuration, or of the environment' do
          security.add_configured({'url' => configured_url, 'password' => secret})
          %w[medium high].each do |level|
            expect { check(level, :preset, :preset, url: configured_url) }.not_to(raise_error)
            # the same URL, given on the command line
            expect { check(level, :cmdline, :cmdline, url: configured_url) }.not_to(raise_error)
            expect { check(level, :preset, :env) }.not_to(raise_error)
          end
        end

        it 'allows the secret of the client, sent anywhere, and no URL' do
          %w[medium high].each do |level|
            expect { check(level, :cmdline, :cmdline) }.not_to(raise_error)
            # a preset given by the client, with its own secret
            expect { check(level, :preset, :preset) }.not_to(raise_error)
            expect { check(level, :env, :env, url: nil) }.not_to(raise_error)
          end
        end

        it 'does not restrict at level low (the command line default)' do
          security.add_configured({'password' => secret})
          expect { check('low', :preset, :cmdline) }.not_to(raise_error)
        end

        it 'declares the strings of a structure, and only strings' do
          security.add_configured({'a' => [configured_url, {'b' => secret}], 'n' => 1})
          expect(security.configured?(configured_url)).to(be(true))
          expect(security.configured?(secret)).to(be(true))
          expect(security.configured?(1)).to(be(false))
          expect(security.configured?(client_url)).to(be(false))
          security.reset
          expect(security.configured?(secret)).to(be(false))
        end
      end

      describe '#check_egress' do
        let(:secret) { SecureRandom.hex(16) }
        let(:configured_url) { 'https://server.example.com/path' }
        let(:client_url) { 'https://elsewhere.example.com' }

        before do
          security.options = {'level' => 'high'}
          security.add_configured({'url' => configured_url, 'password' => secret, 'crn' => 'crn:v1:identifier', 'token_uri' => client_url.sub('elsewhere', 'token')})
        end

        # @param parts [Hash] Parts of the request
        def check(url: client_url, **parts) = security.check_egress(url: url, **parts)

        it 'compares the scheme, the host and the port' do
          ['https://server.example.com', 'https://SERVER.example.com:443/other'].each { |url| expect { check(url: url, auth: {password: secret}) }.not_to(raise_error) }
          ['http://server.example.com', 'https://server.example.com:8443', 'https://server.example.com.example.net', 'https://server.example.com@example.net', 'not a url'].each do |url|
            expect { check(url: url, auth: {password: secret}) }.to(raise_error(BadArgument, /auth.password/), url)
          end
        end

        it 'compares only the host when there is no URL, and an address without scheme as it is in the configuration' do
          security.add_configured({'server' => 'smtp.example.com', 'daemon' => '192.0.2.1:55002'})
          [{host: 'server.example.com'}, {host: 'SERVER.example.com'}, {host: 'smtp.example.com'}, {url: '192.0.2.1:55002'}].each do |destination|
            expect { security.check_egress(**destination, auth: {password: secret}) }.not_to(raise_error)
          end
          [{host: 'example.com'}, {host: 'server.example.com.example.net'}, {host: ''}, {host: nil}, {url: '192.0.2.1:55003'}, {url: '192.0.2.2:55002'}].each do |destination|
            expect { security.check_egress(**destination, auth: {password: secret}) }.to(raise_error(BadArgument, /auth.password/), destination.to_s)
          end
        end

        it 'finds a secret in the address itself, and does not show it' do
          [{host: "#{secret}.example.net"}, {url: "https://#{secret}.example.net"}].each do |destination|
            expect { security.check_egress(**destination) }.to(raise_error(BadArgument, /cannot be sent to this address/) { |e| expect(e.message).not_to(include(secret)) })
          end
        end

        it 'finds a secret in any part, also inside a text' do
          {
            path:    "items/#{secret}/x",
            query:   {'a' => [{'b' => secret}]},
            headers: {'Cookie' => "a=1; b=#{secret}"},
            body:    JSON.generate({'a' => secret})
          }.each { |part, value| expect { check(part => value) }.to(raise_error(BadArgument, /#{part}/)) }
          expect { check(headers: {'Authorization' => "Basic #{["user:#{secret}"].pack('m0')}"}) }.to(raise_error(BadArgument, /Authorization/))
          expect { check(url: "#{client_url}/#{secret}") }.to(raise_error(BadArgument, /url/))
        end

        it 'finds a secret encoded in a path or a query' do
          encoded = security.add_configured({'password' => "#{secret}/ +é"})['password']
          expect { check(path: "items/#{ERB::Util.url_encode(encoded)}") }.to(raise_error(BadArgument, /path/))
          expect { check(query: URI.encode_www_form('a' => encoded)) }.to(raise_error(BadArgument, /query/))
        end

        it 'finds a short secret only as the whole value of a secret key' do
          word = 'files'
          empty = ''
          security.add_configured({'password' => word, 'secret' => empty})
          expect { check(body: {'path' => word, 'text' => "some #{word}", 'password' => empty}) }.not_to(raise_error)
          expect { check(body: {'password' => word}) }.to(raise_error(BadArgument, /body.password/))
        end

        it 'ignores what is not a secret: identifier, URL, other values, stream' do
          expect { check(headers: {'x' => 'crn:v1:identifier'}, body: {'a' => configured_url, 'b' => 1, 'c' => nil}) }.not_to(raise_error)
          expect { check(body: StringIO.new(secret)) }.not_to(raise_error)
        end

        it 'does nothing at level low' do
          security.options = {'level' => 'low'}
          expect { check(auth: {password: secret}) }.not_to(raise_error)
        end

        it 'does not show the secret in the message' do
          expect { check(path: secret) }.to(raise_error(BadArgument) { |e| expect(e.message).not_to(include(secret)) })
        end
      end

      describe '#service_url' do
        let(:secret) { security.add_configured({'password' => SecureRandom.hex(16)})['password'] }

        before { security.options = {'level' => 'high'} }

        def check(url) = security.check_egress(url: url, auth: {password: secret})

        it 'declares the URL of a service, and returns it' do
          expect(security.service_url('https://service.example.com/api')).to(eq('https://service.example.com/api'))
          expect { check('https://service.example.com/other') }.not_to(raise_error)
          expect { check('https://other.example.com') }.to(raise_error(BadArgument))
          security.reset
          security.options = {'level' => 'high'}
          security.add_configured({'password' => secret})
          expect { check('https://service.example.com') }.to(raise_error(BadArgument))
        end

        it 'declares a URL given by a server only if the URL of this server is trusted' do
          security.add_configured('https://org.example.com')
          security.service_url('https://service.example.com')
          expect(security.service_url('https://api1.example.com', from: 'https://org.example.com')).to(eq('https://api1.example.com'))
          security.service_url('https://api2.example.com', from: 'https://service.example.com')
          security.service_url('https://api3.example.com', from: 'https://client.example.com')
          # same host, but not the URL of the configuration: a client could choose a path that redirects to its host
          security.service_url('https://api4.example.com', from: 'https://org.example.com/redirect')
          expect { check('https://api1.example.com') }.not_to(raise_error)
          expect { check('https://api2.example.com') }.not_to(raise_error)
          expect { check('https://api3.example.com') }.to(raise_error(BadArgument))
          expect { check('https://api4.example.com') }.to(raise_error(BadArgument))
        end

        it 'refuses what is not a URL' do
          expect { security.service_url('service.example.com') }.to(raise_error(Aspera::AssertError))
        end
      end

      # e.g. parameters of agent `node` in option `transfer`
      describe '#check_credentials_in' do
        let(:secret) { SecureRandom.hex(16) }

        before do
          security.add_configured({'url' => 'https://node.example.com', 'password' => secret})
          security.options = {'level' => 'high'}
        end

        it 'refuses a secret of the configuration with a URL that is not in it' do
          expect { security.check_credentials_in({'agent' => 'node', 'url' => 'https://elsewhere.example.com', 'password' => secret}, what: 'option transfer') }
            .to(raise_error(BadArgument, /option transfer: password: a secret of the configuration cannot be sent/))
          expect { security.check_credentials_in({url: 'https://elsewhere.example.com', api_key: secret}, what: 'option transfer') }.to(raise_error(BadArgument, /api_key/))
          # Secret keys by name, see `Secret::Hider#secret?`
          expect { security.check_credentials_in({'url' => 'https://elsewhere.example.com', 'apikey' => secret}, what: 'o') }.to(raise_error(BadArgument, /o: apikey: a secret/))
        end

        it 'allows the URL of the configuration, a secret of the client, and a value without URL' do
          expect { security.check_credentials_in({'url' => 'https://node.example.com', 'password' => secret}, what: 'o') }.not_to(raise_error)
          expect { security.check_credentials_in({'url' => 'https://elsewhere.example.com', 'password' => SecureRandom.hex(16)}, what: 'o') }.not_to(raise_error)
          expect { security.check_credentials_in({'password' => secret}, what: 'o') }.not_to(raise_error)
          expect { security.check_credentials_in('text', what: 'o') }.not_to(raise_error)
        end

        it 'checks a secret of a nested object with the URL of an enclosing object' do
          expect { security.check_credentials_in({'url' => 'https://elsewhere.example.com', 'auth' => {'password' => secret}}, what: 'o') }
            .to(raise_error(BadArgument, /o: auth.password: a secret/))
          expect { security.check_credentials_in({'url' => 'https://node.example.com', 'list' => [{'password' => secret}]}, what: 'o') }.not_to(raise_error)
          expect { security.check_credentials_in([{'url' => 'https://elsewhere.example.com', 'password' => secret}], what: 'o') }.to(raise_error(BadArgument, /o: 0.password/))
        end

        it 'checks the other hosts given, with their source' do
          expect { security.check_credentials_in({'password' => secret}, what: 'o', hosts: [['https://elsewhere.example.com', :cli]]) }.to(raise_error(BadArgument, /o: password/))
          expect { security.check_credentials_in({'password' => secret}, what: 'o', hosts: [['https://elsewhere.example.com', :env]]) }.not_to(raise_error)
          expect { security.check_credentials_in({'password' => secret}, what: 'o', hosts: [['https://node.example.com', :cli]]) }.not_to(raise_error)
        end

        it 'is not checked at level low' do
          security.options = {'level' => 'low'}
          expect { security.check_credentials_in({'url' => 'https://elsewhere.example.com', 'password' => secret}, what: 'o') }.not_to(raise_error)
        end

        # A new `Hash` option with a secret must tell where the secret goes, else the check looks for key `url` only (e.g. `server` of option `smtp` was missed)
        it 'knows the host of every secret of the schemas of options' do
          hider = Secret::Hider.instance
          missing = []
          walk = lambda do |node, path, host_known|
            case node
            when Hash
              host_known ||= node.key?('x-sent-to') || (node['properties'].is_a?(Hash) && node['properties'].key?('url'))
              if node['properties'].is_a?(Hash) && !host_known
                node['properties'].each do |name, property|
                  next unless property.is_a?(Hash) && Array(property['type']).include?('string') && !property.key?('enum') && hider.secret?(name, 'x')
                  missing.push("#{path.join('.')}.#{name}")
                end
              end
              node.each { |key, value| walk.call(value, path + [key], host_known) }
            when Array then node.each_with_index { |value, index| walk.call(value, path + [index], host_known) }
            end
          end
          root = File.expand_path('../lib/aspera', __dir__)
          files = [File.join(root, 'cli/options.schema.yaml'), *Dir[File.join(root, 'plugins/*/schemas/{options,agent_options}.yaml')]]
          expect(files.length).to(be > 5)
          files.each { |file| walk.call(YAML.load_file(file), [File.basename(File.dirname(file))], false) }
          expect(missing).to(be_empty, "declare x-sent-to (keys that receive the secrets, [] if none) in: #{missing.join(', ')}")
        end

        # Keys `x-sent-to` of the schema, instead of `url`
        context 'with the schema of option smtp' do
          let(:schema) { Schema::Registry.instance.reader(Schema::Registry::SMTP_OPTIONS) }

          before do
            security.add_configured({'server' => 'smtp.example.com', 'oauth' => {'base_url' => 'https://login.example.com', 'auth' => {'password' => secret}}})
          end

          it 'refuses the password of the configuration sent to another server' do
            expect { security.check_credentials_in({'server' => 'smtp.elsewhere.example.com', 'username' => 'u', 'password' => secret}, what: 'option smtp', schema: schema) }
              .to(raise_error(BadArgument, /option smtp: password: a secret of the configuration cannot be sent/))
            expect { security.check_credentials_in({'server' => 'smtp.example.com', 'password' => secret}, what: 'option smtp', schema: schema) }.not_to(raise_error)
          end

          it 'refuses a secret of oauth with another token endpoint, or another server (receives the token)' do
            value = {'server' => 'smtp.example.com', 'oauth' => {'base_url' => 'https://login.example.com', 'auth' => {'password' => secret}}}
            expect { security.check_credentials_in(value, what: 'option smtp', schema: schema) }.not_to(raise_error)
            expect { security.check_credentials_in(value.merge('server' => 'smtp.elsewhere.example.com'), what: 'option smtp', schema: schema) }
              .to(raise_error(BadArgument, /option smtp: oauth.auth.password/))
            expect { security.check_credentials_in(value.merge('oauth' => value['oauth'].merge('base_url' => 'https://elsewhere.example.com')), what: 'option smtp', schema: schema) }
              .to(raise_error(BadArgument, /option smtp: oauth.auth.password/))
          end
        end
      end

      describe 'error message' do
        it 'gives the level that allows a refused extended value, and where to set it' do
          security.options = {'level' => 'high'}
          expect { evaluate("@file:#{other_file}") }.to(raise_error(BadArgument, /use level medium with the file in security.allowed_paths \(option security\), or give the value itself/))
          expect { evaluate('@env:HOME') }.to(raise_error(BadArgument, /use level low \(option security\)/))
        end

        it 'says that a locked level is set when starting' do
          security.lock('in test', default: :high)
          expect { evaluate("@file:#{other_file}") }.to(raise_error(BadArgument, /option security when starting, as it cannot be changed in test/))
        end
      end
    end
  end
end
