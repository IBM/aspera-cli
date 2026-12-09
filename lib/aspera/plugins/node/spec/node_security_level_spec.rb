# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `node asperabrowser` starts a browser and gives the credentials to a web application: level low only.

require 'spec_helper'
require_relative '../../../cli/runner'
require_relative '../commands'
require 'securerandom'
require 'fileutils'
require 'tmpdir'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Node::Commands) do
      let(:home) { Dir.mktmpdir }

      before do
        File.write(File.join(home, 'config.yaml'), {'config' => {'version' => VERSION}}.to_yaml)
        stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home))
      end

      after do
        Security.instance.reset
        FileUtils.rm_rf(home)
      end

      it 'is declared for level low' do
        expect(described_class.command_registry[[:asperabrowser]].security).to(eq(:low))
      end

      %w[medium high].each do |level|
        it "is refused at level #{level}" do
          argv = ['node', 'asperabrowser', '--url=https://node.example.com', '--username=user1', "--password=#{SecureRandom.hex(8)}", "--security.level=#{level}", '--version-check-days=0']
          expect { Runner.new(argv).run_with_result }.to(raise_error(BadArgument, /command asperabrowser: disabled by security level #{level}/))
        end
      end
    end
  end
end
