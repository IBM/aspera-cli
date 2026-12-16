# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Conditions to start command `preview server`: security level, key of the API, folder of the videos.
# Full command line in a temporary home: the web server is not started.

require 'spec_helper'
require_relative '../../../cli/runner'
require_relative '../../../web_server_simple'
require_relative '../commands'
require 'securerandom'
require 'fileutils'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Preview::Commands) do
      let(:home) { Dir.mktmpdir }

      before do
        stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
        allow(Aspera::Plugins::Preview::Utils).to(receive_messages(silent_execute: nil, available_h264_encoder: 'libx264'))
        allow(WebServerSimple).to(receive(:new).and_raise('web server started'))
      end

      after do
        Security.instance.reset
        FileUtils.rm_rf(home)
      end

      def run(level, **parameters)
        Runner.new(['preview', 'server', "@json:#{JSON.generate(parameters)}", "--security.level=#{level}", '--version-check-days=0']).run_with_result
      end

      it 'is refused at security level high' do
        expect { run('high') }.to(raise_error(BadArgument, /command (preview )?server: disabled by security level high/))
      end

      it 'starts on a loopback address without key' do
        expect { run('low') }.to(raise_error('web server started'))
      end

      it 'requires a key on another address' do
        expect { run('low', url: 'http://0.0.0.0:8080') }.to(raise_error(BadArgument, /api_key is required/))
        expect { run('low', url: 'http://0.0.0.0:8080', api_key: SecureRandom.hex(32)) }.to(raise_error('web server started'))
      end

      it 'refuses a weak key' do
        expect { run('low', api_key: 'abcd') }.to(raise_error(BadArgument, /api_key/))
      end

      it 'refuses a folder that does not exist' do
        expect { run('low', docroot: File.join(home, 'absent')) }.to(raise_error(BadArgument, /docroot: no such folder/))
      end
    end
  end
end
