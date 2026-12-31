# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Shared context of the specs of commands `config plugins ...` that use a market, with `ascli` in another process:
# a folder market with 2 plugins, an empty plugin folder, a home folder.
# In several spec files, run at the same time by CI: many processes, slow to start with JRuby.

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
  RSpec.shared_context('with a folder market') do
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
  end
end
