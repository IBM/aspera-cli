# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'securerandom'
require 'tmpdir'
require 'yaml'
require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/cli/process_settings'
require_relative '../lib/aspera/ascp/installation'
require_relative '../lib/aspera/products/transferd'
require_relative '../lib/aspera/plugins/xfer/ascp_actions'

# A deprecated option, or a shorthand (`log_level`), and the key of the option of type `Hash` that has the same state, given by several sources:
# the source with the highest priority wins, whatever the form it uses (`Parser#key_setter`).
module Aspera
  module Cli
    RSpec.describe('Sources of an option and of the key that replaces it') do
      # State of the process that the options change: not restored by `ProcessSettings` (set at level `low` only)
      around do |example|
        installation = Ascp::Installation.instance
        urls = installation.transferd_urls
        # The reader fails when it is not set
        sdk_directory = Products::Transferd.instance_variable_get(:@sdk_dir)
        Dir.mktmpdir do |folder|
          @home = folder
          ProcessSettings.preserve { example.run }
        end
      ensure
        installation.transferd_urls = urls
        Products::Transferd.instance_variable_set(:@sdk_dir, sdk_directory)
        Security.instance.reset
      end

      # @param argv    [Array<String>]          Options of the command line
      # @param env     [Hash{String => String}] Environment
      # @param default [Hash]                   Global default preset
      # @param named   [Hash]                   Preset loaded with option `-P`
      # @return [Context] Context after `config echo x`
      def run_with(*argv, env: {}, default: {}, named: {})
        stub_const('ENV', ENV.to_h.reject { |k, _| k.start_with?('ASCLI_') }.merge(env))
        config = {'config' => {'version' => Cli::VERSION}, 'default' => {'config' => 'global'}, 'global' => default, 'named' => named}
        File.write(File.join(@home, 'config.yaml'), config.to_yaml)
        argv.push('-Pnamed') unless named.empty?
        Runner.new(['config', 'echo', 'x', '--version-check-days=0', *argv], main_folder: @home).tap(&:run_with_result).context
      end

      # State, by name of the case
      states = {
        interactive: ->(context) { context.options.interactive? },
        log_type:    ->(_) { Log.instance.logger_type },
        log_level:   ->(_) { Log.instance.level },
        insecure:    ->(context) { context.http_config.insecure },
        ignore:      ->(context) { context.http_config.ignore_cert_host_port.map(&:first) },
        sdk:         ->(context) { [Aspera::Plugins::Xfer::AscpActions.sdk_value(context.options, 'folder'), Products::Transferd.sdk_directory].uniq },
        retry_max:   ->(_) { Rest::Parameters.instance.retry_max },
        proxy:       ->(context) { context.http_config.proxy['url'] },
        notify:      ->(context) { Mailer.notify_to(context.options) },
        temp:        ->(_) { TempFileManager.instance.cleanup_on_exit }
      }

      # State, value in a preset, option of the command line (or environment) with the other form, value expected
      [
        [:interactive, {'interactive' => 'yes'},                     '--ui.interactive=no',                        false],
        [:interactive, {'ui' => {'interactive' => true}},            '--interactive=no',                           false],
        [:log_type,    {'logger' => 'stdout'},                       '--log.type=stderr',                          :stderr],
        [:log_type,    {'log' => {'type' => 'stdout'}},              '--logger=stderr',                            :stderr],
        [:log_level,   {'log_level' => 'error'},                     '--log.level=fatal',                          :fatal],
        [:log_level,   {'log' => {'level' => 'error'}},              '--log-level=fatal',                          :fatal],
        [:insecure,    {'insecure' => 'yes'},                        '--tls.insecure=no',                          false],
        [:insecure,    {'tls' => {'insecure' => true}},              '--insecure=no',                              false],
        [:ignore,      {'ignore_certificate' => 'https://a.example.com'}, '--tls.ignore=https://b.example.com',    %w[b.example.com]],
        [:ignore,      {'tls' => {'ignore' => 'https://a.example.com'}}, '--ignore-certificate=https://b.example.com', %w[b.example.com]],
        [:sdk,         {'sdk_folder' => '/preset'},                  '--sdk.folder=/line',                         %w[/line]],
        [:sdk,         {'sdk' => {'folder' => '/preset'}},           '--sdk-folder=/line',                         %w[/line]],
        [:retry_max,   {'http_options' => {'retry_max' => 5}},       '--http.retry_max=6',                         6],
        [:retry_max,   {'http' => {'retry_max' => 5}},               '--http-options.retry_max=6',                 6],
        [:proxy,       {'http_proxy' => 'http://a.example.com:3128'}, '--http.proxy.url=http://b.example.com:3128', 'http://b.example.com:3128'],
        [:proxy,       {'http' => {'proxy' => {'url' => 'http://a.example.com:3128'}}}, '--http-proxy=http://b.example.com:3128', 'http://b.example.com:3128'],
        [:notify,      {'notify_to' => 'a@example.com'},             '--notify.to=b@example.com',                  'b@example.com'],
        [:notify,      {'notify' => {'to' => 'a@example.com'}},      '--notify-to=b@example.com',                  'b@example.com'],
        [:temp,        {'clean_temp' => 'no'},                       '--temp.clean=yes',                           true],
        [:temp,        {'temp' => {'clean' => false}},               '--clean-temp=yes',                           true]
      ].each do |state, preset, option, expected|
        it "#{option} has priority over #{preset} in a preset" do
          expect(states.fetch(state).call(run_with(option, default: preset))).to(eq(expected))
          expect(states.fetch(state).call(run_with(option, named: preset))).to(eq(expected))
        end

        it "#{preset} in a preset applies without #{option}" do
          expect(states.fetch(state).call(run_with(default: preset))).not_to(eq(expected))
          expect(states.fetch(state).call(run_with(named: preset))).not_to(eq(expected))
        end
      end

      it 'gives priority to the environment over a preset: folder of the SDK of the portable packages' do
        expect(states[:sdk].call(run_with(env: {'ASCLI_SDK' => '/package/sdk'}, default: {'sdk_folder' => '/preset'}))).to(eq(%w[/package/sdk]))
        expect(states[:sdk].call(run_with(env: {'ASCLI_SDK_FOLDER' => '/package/sdk'}, default: {'sdk' => {'folder' => '/preset'}}))).to(eq(%w[/package/sdk]))
        expect(states[:sdk].call(run_with('--sdk-folder=/line', env: {'ASCLI_SDK' => '/package/sdk'}))).to(eq(%w[/line]))
      end

      it 'uses the key that replaces the deprecated option when the same source gives both, whatever the order' do
        expect(states[:notify].call(run_with('--notify.to=new@example.com', '--notify-to=old@example.com'))).to(eq('new@example.com'))
        expect(states[:notify].call(run_with('--notify-to=old@example.com', '--notify.to=new@example.com'))).to(eq('new@example.com'))
        # `log_level` is not deprecated: the last one
        expect(states[:log_level].call(run_with('--log.level=fatal', '--log-level=error'))).to(eq(:error))
        expect(states[:log_level].call(run_with('--log-level=error', '--log.level=fatal'))).to(eq(:fatal))
      end

      it 'keeps the other keys, of any source' do
        context = run_with('--tls.warn=no', env: {'ASCLI_HTTP_OPTIONS' => '@json:{"retry_max":7}'}, default: {'insecure' => 'yes', 'http' => {'retry_sleep' => 8}}, named: {'ignore_certificate' => ['https://a.example.com']})
        expect(context.http_config).to(have_attributes(insecure: true, warn_insecure: false, ignore_cert_host_port: [['a.example.com', 443]]))
        expect([Rest::Parameters.instance.retry_max, Rest::Parameters.instance.retry_sleep]).to(eq([7, 8]))
      end

      it 'merges the lists of a deprecated option' do
        context = run_with('--ignore-certificate=https://b.example.com', default: {'ignore_certificate' => ['https://a.example.com']})
        expect(states[:ignore].call(context)).to(eq(%w[a.example.com b.example.com]))
      end

      # Options that were separate in 4.30.0, now keys of one option: the preset of `-P` is read after the command line, and has priority over the default preset for each key
      describe 'preset loaded with -P, and another key in the command line or the environment' do
        # State, name of the option, values in the default preset and in the one of `-P`, another key of the same option, value expected
        [
          [:proxy,       'http_proxy', 'http://a.example.com:1', 'http://b.example.com:2', {'http_options' => '@json:{"read_timeout":5}'}, 'http://b.example.com:2'],
          [:proxy,       'http_proxy', 'http://a.example.com:1', 'http://b.example.com:2', {'http' => '@json:{"read_timeout":5}'}, 'http://b.example.com:2'],
          [:retry_max,   'http_options', {'retry_max' => 5}, {'retry_max' => 6}, {'http_options' => '@json:{"read_timeout":5}'}, 6],
          [:notify,      'notify_to', 'a@example.com', 'b@example.com', {'notify_template' => 'x'}, 'b@example.com'],
          [:insecure,    'insecure', true, false, {'warn_insecure' => 'no'}, false],
          [:insecure,    'insecure', true, false, {'tls' => '@json:{"warn":false}'}, false],
          [:interactive, 'interactive', true, false, {'ask_options' => 'no'}, false],
          [:log_type,    'logger', 'stdout', 'stderr', {'log_level' => 'fatal'}, :stderr],
          [:temp,        'clean_temp', false, true, {'temp_folder' => '/tmp'}, true]
        ].each do |state, name, default, named, other, expected|
          it "gives #{name} of the preset, with #{other.keys.first}" do
            presets = {default: {name => default}, named: {name => named}}
            expect(states[state].call(run_with(**presets))).to(eq(expected))
            option, value = other.first
            expect(states[state].call(run_with("--#{option.tr('_', '-')}=#{value}", **presets))).to(eq(expected))
            expect(states[state].call(run_with(env: {"ASCLI_#{option.upcase}" => value}, **presets))).to(eq(expected))
          end
        end

        it 'gives the last preset' do
          context = run_with('--warn-insecure=no', '--preset=@json:{"insecure":true}', default: {'insecure' => true}, named: {'insecure' => false})
          expect(states[:insecure].call(context)).to(be(false))
        end

        it 'gives the element changed on the command line, in the list of the preset' do
          context = run_with('--tls.ignore.1=https://x.example.com', default: {'tls' => {'ignore' => ['https://a.example.com']}},
            named: {'tls' => {'ignore' => ['https://b.example.com', 'https://c.example.com']}})
          expect(states[:ignore].call(context)).to(eq(%w[b.example.com x.example.com]))
        end

        it 'keeps the values without value (null) of a source with a higher priority' do
          context = run_with('--notify-to=@none:', '--http.read_timeout=@none:', default: {'notify_to' => 'a@example.com'}, named: {'notify_to' => 'b@example.com', 'http_options' => {'read_timeout' => 5}})
          expect(states[:notify].call(context)).to(be_nil)
          expect(context.http_config.session_options).to(eq({}))
        end
      end

      accepted = ['--http-options.read_timeout=5', '--http-options=@json:{"read_timeout":5}', '--http.read_timeout=5', '--preset=@json:{"http_options":{"read_timeout":5}}']
      refused = [
        '--http-options.ssl_options.0=x', '--http-options=@json:{"ssl_options":["x"]}', '--http-options.ca_file=x', '--insecure=no', '--http-proxy=http://a.example.com:1',
        '--preset=@json:{"http_options":{"ssl_options":["x"]}}'
      ]
      # The operator gives keys of level `low` with the name of the option in 4.30.0, the client gives another key
      %w[medium high].each do |level|
        describe "client at level #{level}, keys of level low in http_options of the configuration" do
          let(:configuration) { {'http_options' => {'ssl_options' => ['NO_TLSv1_1'], 'retry_max' => 5}, 'insecure' => true} }

          accepted.each do |arg|
            it "accepts #{arg}" do
              [{default: configuration}, {named: configuration}].each do |presets|
                context = run_with("--security.level=#{level}", arg, **presets)
                expect(states[:insecure].call(context)).to(be(true))
                # A second preset replaces the option of the first one, if it is not applied yet: as in 4.30.0
                expect(context.http_config.session_options).to(eq({'read_timeout' => 5})) unless arg.start_with?('--preset') && presets.key?(:named)
              end
            end
          end

          refused.each do |arg|
            it "refuses #{arg}" do
              # As above: the second preset replaces the first one, which is not used
              [{default: configuration}, *(arg.start_with?('--preset') ? [] : [{named: configuration}]), {}].each do |presets|
                expect { run_with("--security.level=#{level}", arg, **presets) }.to(raise_error(BadArgument, /disabled by security level #{level}/))
              end
            end
          end
        end
      end

      describe 'deprecated option http_proxy' do
        let(:password) { SecureRandom.hex(8) }
        let(:preset) { {'http_proxy' => "http://user1:#{password}@a.example.com:3128"} }
        let(:pac) { 'function FindProxyForURL(url, host){return "PROXY pac.example.com:8080"}' }

        it 'does not send the credentials of the proxy of a preset to the one of the command line' do
          expect(run_with(default: preset).http_config.proxy).to(eq('url' => 'http://a.example.com:3128', 'username' => 'user1', 'password' => password))
          expect(run_with('--http-proxy=http://b.example.com:3128', default: preset).http_config.proxy).to(eq('url' => 'http://b.example.com:3128'))
          expect(run_with('--http-proxy=http://b.example.com:3128', named: preset).http_config.proxy).to(eq('url' => 'http://b.example.com:3128'))
        end

        it 'is replaced by a PAC script, also its credentials' do
          expect(run_with("--fpac=#{pac}", default: preset).http_config.proxy).to(eq('pac' => pac))
          expect(run_with('--http-proxy=http://b.example.com:3128', default: {'fpac' => pac, 'proxy_credentials' => ['user2', password]}).http_config.proxy)
            .to(eq('pac' => pac, 'username' => 'user2', 'password' => password))
        end

        it 'is replaced by a PAC script of a preset loaded after the command line' do
          expect(run_with('--http-proxy=http://b.example.com:3128', named: {'fpac' => pac}).http_config.proxy).to(eq('pac' => pac))
          expect(run_with("--http-proxy=http://user1:#{password}@b.example.com:3128", named: {'fpac' => pac}).http_config.proxy).to(eq('pac' => pac))
        end

        it 'is used when the PAC script has no value, as without option fpac' do
          proxy = {'url' => 'http://a.example.com:3128', 'username' => 'user1', 'password' => password}
          expect(run_with(default: preset.merge('fpac' => nil)).http_config.proxy).to(eq(proxy))
          expect(run_with(default: {'fpac' => nil}.merge(preset)).http_config.proxy).to(eq(proxy))
          expect(run_with('--fpac=@none:', default: preset.merge('fpac' => pac)).http_config.proxy).to(eq(proxy))
          expect(run_with('--fpac=@none:', named: {'fpac' => pac}.merge(preset)).http_config.proxy).to(eq(proxy))
          expect(run_with('--fpac=@none:', default: {'fpac' => pac}).http_config.proxy).to(eq({}))
        end

        it 'does not use proxy_credentials, that are for the PAC script' do
          credentials = {'proxy_credentials' => ['user2', password]}
          proxy = {'http_proxy' => 'http://a.example.com:3128'}
          # Any order in a preset
          [proxy.merge(credentials), credentials.merge(proxy)].each do |values|
            expect(run_with(default: values).http_config.proxy).to(eq('url' => 'http://a.example.com:3128'))
          end
          [proxy, {'fpac' => pac}, credentials].permutation.each do |values|
            expect(run_with(default: values.reduce(:merge)).http_config.proxy).to(eq('pac' => pac, 'username' => 'user2', 'password' => password))
          end
          expect(run_with('--http-proxy=http://b.example.com:3128', named: credentials.merge('fpac' => pac)).http_config.proxy)
            .to(eq('pac' => pac, 'username' => 'user2', 'password' => password))
          expect(run_with('--http.proxy.username=user3', default: credentials.merge('http' => {'proxy' => {'pac' => pac}})).http_config.proxy)
            .to(eq('pac' => pac, 'username' => 'user3', 'password' => password))
        end

        it 'is replaced by the one of the preset of -P, whatever the options of the command line' do
          other = {'http_proxy' => 'http://b.example.com:3128'}
          ['--http-options.read_timeout=5', '--proxy-credentials=@json:["user2","x"]', '--fpac=@none:'].each do |arg|
            expect(run_with(arg, default: preset.merge('fpac' => (pac if arg.start_with?('--fpac'))), named: other).http_config.proxy).to(include('url' => 'http://b.example.com:3128'))
          end
          expect(run_with('--http-options.read_timeout=5', default: preset, named: other).http_config.proxy).to(eq('url' => 'http://b.example.com:3128'))
          expect(run_with('--http-options.read_timeout=5', default: preset, named: {'fpac' => pac}).http_config.proxy).to(eq('pac' => pac))
          expect(run_with('--http-options.read_timeout=5', default: preset.merge('fpac' => pac), named: other).http_config.proxy).to(eq('pac' => pac))
        end

        it 'does not keep the credentials of a proxy replaced as a whole' do
          proxy = {'http' => {'proxy' => {'url' => 'http://a.example.com:3128', 'username' => 'user1', 'password' => password}}}
          expect(run_with('--http.proxy=@json:{"url":"http://b.example.com:3128"}', default: proxy).http_config.proxy).to(eq('url' => 'http://b.example.com:3128'))
        end

        it 'does not send its credentials to the proxy of http.proxy.url' do
          [{default: preset}, {named: preset}].each do |presets|
            expect(run_with('--http.proxy.url=http://b.example.com:3128', **presets).http_config.proxy).to(eq('url' => 'http://b.example.com:3128'))
          end
        end

        it 'is a direct connection when empty or null, whatever the preset and the environment' do
          env = {'http_proxy' => 'http://c.example.com:3128'}
          %w[--http-proxy= --http-proxy=@none:].each do |arg|
            expect(run_with(arg, env: env, default: preset).http_config.proxies('https://server.example.com')).to(eq([]))
          end
          ['', nil].each do |value|
            expect(run_with(env: env, default: {'http_proxy' => value}).http_config.proxies('https://server.example.com')).to(eq([]))
          end
        end

        it 'accepts proxy_credentials without value in a preset' do
          [nil, []].each do |value|
            expect(run_with(default: {'http_proxy' => 'http://a.example.com:3128', 'proxy_credentials' => value}).http_config.proxy).to(eq('url' => 'http://a.example.com:3128'))
          end
        end
      end
    end
  end
end
