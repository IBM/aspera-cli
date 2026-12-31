# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `config plugins market doc`: generated part of the `README.md` of the bundles of a market.

require_relative 'bundle_registry_helper'
require_relative '../lib/aspera/cli/test_kit'
require_relative '../lib/aspera/cli/plugins/factory'
require_relative '../lib/aspera/cli/runner'
require 'fileutils'
require 'tmpdir'

module Aspera
  RSpec.describe('config plugins market doc') do
    include Cli::TestKit
    include BundleRegistrySpecHelper

    # Another folder for each example, but the registry keeps the plugins: another name of bundle for each example
    let(:folder) { Dir.mktmpdir }
    let(:name) { "spec_bundle_doc#{self.class.object_id}#{rand(1_000_000)}" }
    let(:readme) { File.join(folder, name, 'README.md') }
    let(:markers) { "<!-- BEGIN GENERATED: do not edit -->\n<!-- END GENERATED -->\n" }
    let(:commands) do
      <<~RUBY
        class Commands < Aspera::Cli::Plugins::Base
          include Aspera::Cli::Plugins::BasicAuth
          option :page_size, description: 'Items per *page*', allowed: Integer, default: 100
          option :place, description: 'Place', default: File.join(Dir.home, 'place')
          option :mode, description: 'Mode (default: fast)', allowed: %i[fast slow], default: :fast
          option :old, description: 'Old', deprecation: {last: '0.1.0', message: 'use --mode'}
          commands_under :item, description: 'Items' do
            command :show, description: 'Item <ID> or `a|<b>`', arguments: [{name: :id, description: 'Identifier'}]
          end
          def action_item_show(**) = nil
        end
      RUBY
    end

    def plugin_folders = [folder]

    def doc(*args) = ascli('config', 'plugins', 'market', 'doc', folder, *args)

    before do
      bundle = write_bundle(folder, name, manifest: {'version' => '1.2.3', 'engine' => '~> 1.0'}, code: nil)
      write_bundle_file(bundle, 'commands.rb', commands, code: "require 'aspera/cli/plugins/basic_auth'")
    end

    after do
      FileUtils.rm_rf(folder)
      remove_spec_constants
    end

    it 'writes the reference between the markers, and keeps the rest' do
      File.write(readme, "# Été\n\n#{markers}\nAfter\n")
      expect(doc.data).to(eq([{file: readme, status: 'written'}]))
      text = File.read(readme, encoding: 'UTF-8')
      expect(text).to(start_with("# Été\n\n<!-- BEGIN GENERATED: do not edit -->\n\nVersion 1.2.3, plugin API `~> 1.0`.\n"))
      expect(text).to(end_with("|\n\n<!-- END GENERATED -->\n\nAfter\n"))
      expect(text).to(include("| `item show <id>` | Item \\<ID> or `a\\|<b>` |\n"))
      expect(doc.data).to(eq([{file: readme, status: 'up to date'}]))
      expect(File.read(readme, encoding: 'UTF-8')).to(eq(text))
    end

    it 'lists the options of the plugin and of its modules, not the common nor the deprecated ones' do
      File.write(readme, markers)
      doc
      lines = File.readlines(readme, chomp: true, encoding: 'UTF-8')
      expect(lines).to(include('| `--page-size` | Integer | Items per \\*page\\* (default: `100`) |', '| `--mode` | fast\\|slow | Mode (default: fast) |'))
      # Default value that depends on the computer
      expect(lines).to(include('| `--place` | String | Place |'))
      expect(lines.filter_map { |line| line[/^\| `(--[^`]+)`/, 1] }).to(match_array(%w[--url --username --password --page-size --place --mode]))
    end

    it 'does not depend on the options of the command line' do
      File.write(readme, markers)
      doc
      expect(doc('check', '--expand-mounts=yes', '--url=https://app.example.com').data).to(eq([{file: readme, status: 'up to date'}]))
    end

    it 'checks without writing' do
      File.write(readme, markers)
      expect { doc('check') }.to(raise_error(Cli::Error, /not up to date:\n- #{Regexp.escape(readme)}/))
      expect(File.read(readme)).to(eq(markers))
    end

    it 'leaves a bundle without README.md or markers' do
      expect(doc.data).to(eq([{file: readme, status: 'no generated part'}]))
      expect(File.exist?(readme)).to(be(false))
      File.write(readme, "# By hand\n")
      expect(doc('check').data).to(eq([{file: readme, status: 'no generated part'}]))
      expect(File.read(readme)).to(eq("# By hand\n"))
    end

    it 'loads only the bundles with markers: a missing gem of another one is not an error' do
      File.write(readme, markers)
      other = write_bundle(folder, "#{name}_gem", manifest: {'gems' => ['spec-bundle-no-such-gem']})
      expect(doc.data).to(eq([{file: readme, status: 'written'}, {file: File.join(other, 'README.md'), status: 'no generated part'}]))
      File.write(File.join(other, 'README.md'), markers)
      expect { doc }.to(raise_error(Cli::Error, /requires gem spec-bundle-no-such-gem/))
    end

    it 'refuses markers that are not a pair' do
      ["<!-- BEGIN GENERATED -->\n", "<!-- END GENERATED -->\n<!-- BEGIN GENERATED -->\n", markers * 2].each do |text|
        File.write(readme, text)
        expect { doc }.to(raise_error(Cli::Error, /BEGIN GENERATED.*END GENERATED.*expected/))
        expect(File.read(readme)).to(eq(text))
      end
    end

    it 'does not load the code of a folder that is not a plugin folder' do
      Dir.mktmpdir do |other|
        write_bundle(other, 'spec_bundle_doc_other', code: "raise 'loaded'")
        expect { ascli('config', 'plugins', 'market', 'doc', other) }.to(raise_error(Cli::BadArgument, /Not a plugin folder/))
      end
    end

    it 'is refused at security level medium' do
      File.write(readme, markers)
      expect { doc('--security.level=medium') }.to(raise_error(Cli::Error, /security/i))
      expect(File.read(readme)).to(eq(markers))
    end
  end
end
