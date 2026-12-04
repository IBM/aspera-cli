# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Gem folder of the plugins (`lib/aspera/gem_folder.rb`): `ascli` in another process without Bundler (the specs run with it: the folder is not added),
# with a gem built by the spec (no network), installed with the command that `ascli` gives.

require_relative '../lib/aspera/gem_folder'
require_relative '../lib/aspera/environment'
require_relative '../lib/aspera/log'
require_relative '../lib/aspera/cli/error'
require_relative '../lib/aspera/cli/info'
require 'bundler'
require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'rubygems/package'
require 'tmpdir'
require 'yaml'

module Aspera
  RSpec.describe(GemFolder) do
    # Gem of the plugin of the examples
    gem_name = 'aspera_spec_folder_gem'

    it 'is a folder for each version of the ABI of Ruby, in the main folder' do
      expect(described_class.path('/main')).to(eq("/main/gems/#{RbConfig::CONFIG['ruby_version']}"))
    end

    it 'is not added with Bundler, with a warning if it has gems, and the message of a missing gem is gem install' do
      Dir.mktmpdir do |main|
        FileUtils.mkdir_p(File.join(described_class.path(main), 'gems'))
        allow(Log.log).to(receive(:warn))
        paths = Gem.path
        described_class.add(main)
        expect(Gem.path).to(eq(paths))
        expect(Log.log).to(have_received(:warn)) { |&block| expect(block.call).to(eq("Gems of #{described_class.path(main)} cannot be loaded with Bundler: add them to the Gemfile")) }
        expect(described_class.install_command(%w[one two])).to(eq('gem install one two'))
      end
    end

    describe 'used by a plugin, without Bundler' do
      around do |example|
        Dir.mktmpdir do |folder|
          @main = File.join(folder, 'home')
          @plugins = File.join(folder, 'plugins')
          @build = File.join(folder, 'build')
          example.run
        end
      end

      before do
        FileUtils.mkdir_p(File.join(@build, 'lib'))
        File.write(File.join(@build, 'lib', "#{gem_name}.rb"), "module AsperaSpecFolderGem\n  VALUE = 'from the gem folder'\nend\n")
        spec = Gem::Specification.new do |s|
          s.name = gem_name
          s.version = '1.0.0'
          s.summary = 'Gem of a spec of ascli'
          s.authors = ['spec']
          s.license = 'Apache-2.0'
          s.files = ["lib/#{gem_name}.rb"]
        end
        # Without the messages of the build
        @gem_file = File.join(@build, Gem::DefaultUserInteraction.use_ui(Gem::SilentUI.new) { Dir.chdir(@build) { Gem::Package.build(spec, true) } })
        bundle = File.join(@plugins, 'gem_user')
        FileUtils.mkdir_p(bundle)
        File.write(File.join(bundle, 'plugin.yaml'), {'name' => 'gem_user', 'title' => 'Gem user', 'commands' => true, 'gems' => [gem_name]}.to_yaml)
        File.write(File.join(bundle, 'commands.rb'), <<~RUBY)
          require 'aspera/cli/plugins/base'
          require '#{gem_name}'
          module Aspera
            module Plugins
              module GemUser
                class Commands < Cli::Plugins::Base
                  command :value, description: 'Value of the gem', read_only: true
                  def action_value(**) = Cli::Result::Text.new(AsperaSpecFolderGem::VALUE)
                end
              end
            end
          end
        RUBY
      end

      # @param command [Array<String>] Command, run without Bundler, with the gems of this process
      # @return [Array(String, String, Process::Status)] Standard output, error output, status
      def run(*command)
        Bundler.with_unbundled_env { Open3.capture3({'GEM_PATH' => Gem.path.join(File::PATH_SEPARATOR), 'ASCLI_HOME' => @main}, *command) }
      end

      # @return [Array(String, String, Integer)] Standard output, error output, exit status of `ascli` with the plugin folder
      def ascli(*args)
        root = File.expand_path('..', __dir__)
        output, error, status = run(RbConfig.ruby, "-I#{root}/lib", File.join(root, 'bin', Cli::Info::CMD_NAME), *args, "--plugin.folder=#{@plugins}", '--version-check-days=0', '--format=json')
        [output, error, status.exitstatus]
      end

      # @return [Array<String>] Command that installs the gem in the gem folder with the running Ruby, with the local file of the gem (no network)
      def install_gem = [RbConfig.ruby, File.join(RbConfig::CONFIG['bindir'], 'gem'), 'install', '--install-dir', described_class.path(@main), '--local', '--no-document', @gem_file]

      it 'gives the command that installs a missing gem in the gem folder, then the plugin loads the gem from it' do
        _, error, status = ascli('gem_user', 'value')
        expected = [RbConfig.ruby, File.join(RbConfig::CONFIG['bindir'], 'gem'), 'install', '--install-dir', described_class.path(@main), gem_name]
        expect([error[/requires gem #{gem_name}: (.*)$/, 1], status]).to(eq([expected.map { |arg| arg.match?(/\s/) ? "\"#{arg}\"" : arg }.join(' '), Cli::ExitCode::ERROR]))
        _, error, status = run(*install_gem)
        expect(status.success?).to(be(true), error)
        output, error, status = ascli('gem_user', 'value')
        expect([JSON.parse(output), status]).to(eq(['from the gem folder', Cli::ExitCode::SUCCESS]), error)
      end

      it 'does not use a gem folder that another user can write' do
        skip('no POSIX permissions on Windows: not checked') if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        _, error, status = run(*install_gem)
        expect(status.success?).to(be(true), error)
        folder = described_class.path(@main)
        File.chmod(0o775, folder)
        _, error, status = ascli('gem_user', 'value')
        expect(error).to(include("Gem folder #{folder} is not used: #{folder} is writable by group or others: execute: chmod -R go-w #{folder}"))
        expect([error[/ERRR (.*)$/, 1], status]).to(eq(["Tool: plugin gem_user requires gem #{gem_name}: gem install #{gem_name}", Cli::ExitCode::ERROR]))
      end
    end
  end
end
