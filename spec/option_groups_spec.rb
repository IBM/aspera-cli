# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/cli/process_settings'
require_relative '../lib/aspera/cli/mailer'
require_relative '../lib/aspera/plugins/xfer/ascp_actions'
require_relative '../lib/aspera/ascp/installation'
require_relative '../lib/aspera/products/transferd'
require_relative '../lib/aspera/schema/registry'
require 'socket'
require 'tmpdir'
require 'yaml'

# Options that group former flat options (`sdk`, `notify`, `ui`, `log`): a deprecated option still works, with a warning, and sets the same value as the key of the new option.
# Option `tls` is in `http_spec.rb`, option `skip` of `preview` in its plugin spec.
module Aspera
  module Cli
    RSpec.describe('Options grouping former options') do
      # State of the process that the options change: not restored by `ProcessSettings` (set at level `low` only, or by each run)
      around do |example|
        installation = Ascp::Installation.instance
        urls = installation.transferd_urls
        # The reader fails when it is not set
        sdk_directory = Products::Transferd.instance_variable_get(:@sdk_dir)
        ProcessSettings.preserve { example.run }
      ensure
        installation.transferd_urls = urls
        Products::Transferd.instance_variable_set(:@sdk_dir, sdk_directory)
        Security.instance.reset
      end

      let(:home) { Dir.mktmpdir }

      after { FileUtils.rm_rf(home) }

      # @param argv [Array<String>] Options of the command
      # @return [Runner] Runner after `config echo x`, without configuration file
      def run_with(*argv)
        Runner.new(['config', 'echo', 'x', '--version-check-days=0', *argv], main_folder: home, config_file: nil).tap(&:run_with_result)
      end

      # @return [Parser] Options of the run
      def options_of(*argv) = run_with(*argv).context.options

      describe 'deprecation' do
        it 'marks the former options deprecated, not the shorthands' do
          options = options_of
          {
            insecure:        'use --tls.insecure',
            ignore_certificate: 'use --tls.ignore',
            warn_insecure:   'use --tls.warn',
            cert_stores:     'use --tls.trusted_certs',
            logger:          'use --log.type',
            log_format:      'use --log.format',
            log_secrets:     'use --log.secrets',
            sdk_url:         'use --sdk.url',
            locations_url:   'use --sdk.locations',
            sdk_folder:      'use --sdk.folder',
            notify_to:       'use --notify.to',
            notify_template: 'use --notify.template',
            interactive:     'use --ui.interactive',
            ask_options:     'use --ui.ask_optional'
          }.each do |name, message|
            expect(options.option_def(name).deprecation&.message).to(eq(message), name.to_s)
          end
          %i[log_level tls sdk notify ui log].each { |name| expect(options.option_def(name).deprecation).to(be_nil, name.to_s) }
        end

        it 'warns when a deprecated option is used' do
          allow(Log.log).to(receive(:warn))
          options_of('--notify-to=a@example.com')
          expect(Log.log).to(have_received(:warn).with('Option notify_to is deprecated after 4.30.0: use --notify.to'))
        end
      end

      describe 'option sdk' do
        let(:folder) { File.join(home, 'sdk') }

        it 'has the default list of locations of the SDK in its schema' do
          default = Schema::Registry.instance.reader(Aspera::Plugins::Xfer::AscpActions::SDK_OPTIONS).dig('properties', 'locations').current['default']
          expect(default).to(eq(Ascp::Installation.const_get(:TRANSFERD_ARCHIVE_LOCATION_URLS)))
        end

        it 'gives the URL of the SDK, also of the deprecated option' do
          expect(Aspera::Plugins::Xfer::AscpActions.sdk_value(options_of('--sdk.url=file:///sdk.zip'), 'url')).to(eq('file:///sdk.zip'))
          expect(Aspera::Plugins::Xfer::AscpActions.sdk_value(options_of('--sdk-url=file:///sdk.zip'), 'url')).to(eq('file:///sdk.zip'))
          expect(Aspera::Plugins::Xfer::AscpActions.sdk_value(options_of, 'url')).to(be_nil)
        end

        it 'sets the locations of the SDK, also with the deprecated option' do
          options_of('--sdk.locations=@list:,https://a.example.com/sdk.yaml')
          expect(Ascp::Installation.instance.transferd_urls).to(eq(['https://a.example.com/sdk.yaml']))
          options_of('--locations-url=@list:,https://b.example.com/sdk.yaml')
          expect(Ascp::Installation.instance.transferd_urls).to(eq(['https://b.example.com/sdk.yaml']))
        end

        ['--sdk.folder=%s', '--sdk=%s', '--sdk-folder=%s'].each do |form|
          it "sets the folder of the SDK with #{form.delete_suffix('=%s')}" do
            options = options_of(format(form, folder))
            expect(Aspera::Plugins::Xfer::AscpActions.sdk_value(options, 'folder')).to(eq(folder))
            expect(Products::Transferd.sdk_directory).to(eq(folder))
          end
        end

        it 'sets the default folder when not given' do
          expect(Aspera::Plugins::Xfer::AscpActions.sdk_value(options_of, 'folder')).to(be_a(String))
        end

        # Keys of option `sdk`, and the deprecated options
        sdk_options = ['--sdk.url=file:///sdk.zip', '--sdk.locations=@list:,https://a.example.com', '--sdk.folder=/x', '--sdk=/x', '--sdk-url=file:///sdk.zip', '--locations-url=https://a.example.com', '--sdk-folder=/x'].freeze
        %w[medium high].each do |level|
          sdk_options.each do |option|
            it "refuses #{option} at level #{level}" do
              expect { options_of("--security.level=#{level}", option) }.to(raise_error(BadArgument, /disabled by security level #{level}/))
            end
          end
        end
      end

      describe 'option notify' do
        it 'gives the recipient and the template, also of the deprecated options' do
          options = options_of('--notify.to=a@example.com', '--notify.template=x')
          expect([Mailer.notify_to(options), Mailer.notify_value(options, 'template')]).to(eq(%w[a@example.com x]))
          options = options_of('--notify-to=a@example.com', '--notify-template=x')
          expect([Mailer.notify_to(options), Mailer.notify_value(options, 'template')]).to(eq(%w[a@example.com x]))
          expect(Mailer.notify_to(options_of)).to(be_nil)
        end

        it 'prefers the key of the new option' do
          expect(Mailer.notify_to(options_of('--notify.to=new@example.com', '--notify-to=old@example.com'))).to(eq('new@example.com'))
        end

        it 'refuses the template at level high, not the recipient' do
          expect { options_of('--security.level=high', '--notify.template=x') }.to(raise_error(BadArgument, /option notify.template: disabled by security level high/))
          expect { options_of('--security.level=high', '--notify-template=x') }.to(raise_error(BadArgument, /option notify_template: disabled by security level high/))
          expect { options_of('--security.level=high', '--notify.to=a@example.com') }.not_to(raise_error)
        end
      end

      describe 'option ui' do
        it 'does not ask missing values by default' do
          options = options_of
          expect([options.interactive?, options.ask_missing_optional]).to(eq([false, false]))
        end

        ['--ui.interactive=yes', '--interactive=yes', '--ui=@json:{"interactive":true}'].each do |option|
          it "asks missing values with #{option}" do
            expect(options_of(option).interactive?).to(be(true))
          end
        end

        ['--ui.ask_optional=yes', '--ask-options=yes'].each do |option|
          it "asks optional values with #{option}" do
            expect(options_of(option).ask_missing_optional).to(be(true))
          end
        end

        it 'keeps the mode as plain value' do
          options_of('--ui=text', '--ui.interactive=no')
          expect(Environment.instance.url_method).to(eq(:text))
        end

        # The operator sets a key of level `low` in the environment (e.g. `mcp server`), a client sets another key with a dot path (e.g. `--ui.interactive=no` of each MCP call)
        context 'with key command (level low) set by the environment, at level high' do
          before { stub_const('ENV', ENV.to_h.merge('ASCLI_UI' => '@json:{"command":["spec_browser"]}')) }

          it 'accepts another key with a dot path, and keeps the key of the environment' do
            options = options_of('--security.level=high', '--ui.interactive=no')
            expect(options.interactive?).to(be(false))
            expect(options.get_option(:ui).transform_keys(&:to_s)['command']).to(eq(['spec_browser']))
          end

          ['--ui.command.0=spec_other', '--ui.command=@json:["spec_other"]', '--ui=@json:{"command":["spec_other"]}'].each do |option|
            it "refuses the key of level low from the command line: #{option}" do
              expect { options_of('--security.level=high', option) }.to(raise_error(BadArgument, /option ui.command: disabled by security level high/))
            end
          end
        end
      end

      # A plain value is the one of the shorthand key: it has the level of this key
      describe 'option temp' do
        folder_forms = ['--temp.folder=%s', '--temp=%s', '--temp=@json:{"folder":"%s"}', '--temp-folder=%s'].freeze
        %w[medium high].each do |level|
          folder_forms.each do |form|
            it "refuses the folder at level #{level}: #{form.sub('%s', '<FOLDER>')}" do
              expect { options_of("--security.level=#{level}", format(form, home)) }.to(raise_error(BadArgument, /option temp[._]folder: disabled by security level #{level}/))
            end
          end
        end

        it 'accepts the other keys at level high' do
          expect { options_of('--security.level=high', '--temp.clean=no') }.not_to(raise_error)
        end

        it 'takes a plain value as the folder at level low' do
          expect(options_of("--temp=#{home}").get_option(:temp).transform_keys(&:to_s)['folder']).to(eq(home))
        end
      end

      # The port is opened on the local host while the command runs
      describe 'option lock' do
        # @return [Integer] a local TCP port free at the time of the call
        def free_port
          server = TCPServer.new('127.0.0.1', 0)
          server.addr[1]
        ensure
          server&.close
        end

        port_forms = ['--lock.port=%s', '--lock=%s', '--lock=@json:{"port":%s}', '--lock-port=%s'].freeze
        %w[medium high].each do |level|
          port_forms.each do |form|
            it "refuses the port at level #{level}: #{form.sub('%s', '<PORT>')}" do
              expect { options_of("--security.level=#{level}", format(form, free_port)) }.to(raise_error(BadArgument, /option lock[._]port: disabled by security level #{level}/))
            end
          end
        end

        it 'takes the port of the configuration at level high' do
          port = free_port
          File.write(File.join(home, 'config.yaml'), {'config' => {'version' => VERSION}, 'default' => {'config' => 'glob'}, 'glob' => {'lock' => {'port' => port}}}.to_yaml)
          runner = Runner.new(['config', 'echo', 'x', '--version-check-days=0', '--security.level=high'], main_folder: home).tap(&:run_with_result)
          expect(runner.context.options.get_option(:lock).transform_keys(&:to_s)).to(eq('port' => port))
        end
      end

      describe 'option log' do
        it 'sets the type of the logger, also with the deprecated option' do
          options_of('--log.type=stdout')
          expect(Log.instance.logger_type).to(eq(:stdout))
          options_of('--log.type=stderr')
          expect(Log.instance.logger_type).to(eq(:stderr))
          options_of('--logger=stdout')
          expect(Log.instance.logger_type).to(eq(:stdout))
        end
      end
    end
  end
end
