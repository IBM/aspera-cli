# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# `config plugins create`: skeleton of a plugin bundle (`lib/aspera/cli/plugin_skeleton.rb`), created and used with `ascli` in another process
# (a plugin folder added in this process would stay in the registry of the other specs), and its spec run as `rake test:plugins` does.

require_relative '../lib/aspera/cli/error'
require_relative '../lib/aspera/cli/info'
require_relative '../lib/aspera/cli/plugin_skeleton'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'yaml'

module Aspera
  module Cli
    RSpec.describe(PluginSkeleton) do
      let(:source_root) { File.expand_path('..', __dir__) }

      it 'has a valid manifest, with a version and a requirement met by the engine' do
        manifest = YAML.safe_load(described_class.files('my_app')[BundleRegistry::MANIFEST])
        expect(BundleRegistry.manifest_errors(manifest)).to(be_empty)
        expect(manifest).to(include('name' => 'my_app', 'version' => '0.1.0', 'commands' => true))
        expect(BundleRegistry.requirement(manifest['engine'])).to(be_satisfied_by(Gem::Version.new(Info::PLUGIN_API_VERSION)))
      end

      describe 'config plugins create' do
        around do |example|
          Dir.mktmpdir do |folder|
            @home = File.join(folder, 'home')
            @plugins = File.join(folder, 'plugins')
            example.run
          end
        end

        # @param args [Array<String>] Arguments of `ascli`
        # @return [Array(String, String, Integer)] Standard output, error output, exit status
        def ascli(*args)
          output, error, status = Open3.capture3({'ASCLI_HOME' => @home}, RbConfig.ruby, "-I#{source_root}/lib", File.join(source_root, 'bin', Info::CMD_NAME),
            *args, '--version-check-days=0', '--format=json')
          [output, error, status.exitstatus]
        end

        it 'creates a bundle that is available, whose command runs, and whose spec runs' do
          output, error, status = ascli('config', 'plugins', 'create', 'my_app', @plugins)
          expect(status).to(eq(ExitCode::SUCCESS), error)
          expect(JSON.parse(output)).to(eq("Created #{@plugins}/my_app: plugin.yaml, commands.rb, spec/my_app_spec.rb"))
          output, error, status = ascli('config', 'plugins', 'show', 'my_app', "--plugin-folder=#{@plugins}")
          expect(status).to(eq(ExitCode::SUCCESS), error)
          expect(JSON.parse(output)).to(include('status' => 'available', 'form' => 'bundle', 'version' => '0.1.0'))
          output, error, status = ascli('my_app', 'example', "--plugin-folder=#{@plugins}")
          expect([JSON.parse(output), status]).to(eq(['You called plugin my_app', ExitCode::SUCCESS]), error)
          report = File.join(@home, 'report.json')
          _, error, status = Open3.capture3(RbConfig.ruby, "-I#{source_root}/lib", Gem.bin_path('rspec-core', 'rspec'),
            '--options', File::NULL, '--format', 'json', '--out', report, File.join(@plugins, 'my_app', 'spec'))
          expect(status.success?).to(be(true), error)
          expect(JSON.parse(File.read(report))['summary']).to(include('example_count' => 1, 'failure_count' => 0, 'errors_outside_of_examples_count' => 0))
        end

        it 'creates it in folder plugins of the main folder by default, and refuses an existing bundle or an invalid name' do
          _, error, status = ascli('config', 'plugins', 'create', 'my_app')
          expect(status).to(eq(ExitCode::SUCCESS), error)
          expect(File.file?(File.join(@home, 'plugins', 'my_app', 'plugin.yaml'))).to(be(true))
          _, error, status = ascli('config', 'plugins', 'create', 'my_app')
          expect([error[/ERRR (.*)$/, 1], status]).to(eq(["Argument: Already exists: #{File.join(@home, 'plugins', 'my_app')}", ExitCode::USAGE]))
          _, error, status = ascli('config', 'plugins', 'create', 'my-app')
          expect([error[/ERRR (.*)$/, 1], status]).to(eq(['Argument: plugin name must be lowercase letters, digits and underscores: my-app', ExitCode::USAGE]))
        end
      end
    end
  end
end
