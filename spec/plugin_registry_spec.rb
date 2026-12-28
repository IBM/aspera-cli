# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Validates that the Command::Registry of each plugin is internally consistent:
# every leaf command has either an explicit action or a matching action_* method,
# and every action accepts any keyword (the dispatch context), see `Command::Registry#validate!`.
# Also checks that the test command displayed by the wizard of each plugin exists,
# and that each declared argument has a description (shown by `--help` and in the manual).
# Plugins: single files of the gem and commands of the bundles of the gem.
# This spec does NOT require spec_helper (no live server config needed).

require_relative '../lib/aspera/cli/runner'
require_relative '../lib/aspera/bundle_registry'
require 'bundler/setup'
Dir[File.join(__dir__, '../lib/aspera/cli/plugins/*.rb')].each { |f| require f }
Dir[File.join(Aspera::BundleRegistry::GEM_FOLDER, '*', 'commands.rb')].each { |f| require f }

module Aspera
  module Cli
    RSpec.describe(Plugins::Base) do
      plugins = ObjectSpace.each_object(Class).select { |c| c < described_class && c.command_registry.any? }.sort_by(&:plugin_name)

      it 'finds plugins with commands' do
        expect(plugins).to(include(Aspera::Plugins::Aoc::Commands, Aspera::Plugins::Node::Commands, Plugins::Config))
      end

      plugins.each do |plugin|
        it "#{plugin.plugin_name}: passes validate! with plugin_class" do
          expect { plugin.command_registry.validate!(plugin_class: plugin) }.not_to(raise_error)
        end
      end

      # Classes of the gem: other specs may define plugins of their own
      lib_folder = "#{File.expand_path('../lib', __dir__)}/"
      gem_plugins = plugins.select { |plugin| plugin.name && Object.const_source_location(plugin.name).first.start_with?(lib_folder) }

      gem_plugins.each do |plugin|
        it "#{plugin.plugin_name}: each argument has a description" do
          registry = plugin.command_registry
          missing = []
          walk = lambda do |path|
            registry.own_children_of(path).each do |id, command|
              arguments = Array(command.arguments) + Array(command.mount&.arguments)
              arguments.each { |argument| missing.push("#{[*path, id].join(' ')}: #{argument.name}") if argument.description.to_s.strip.empty? }
              walk.call([*path, id])
            end
          end
          walk.call([])
          expect(missing).to(be_empty)
        end
      end

      # The wizard displays a test command: `<plugin> <test_args>`
      plugins.select { |plugin| plugin.method_defined?(:wizard) && plugin.instance_method(:wizard).owner.eql?(plugin) }.each do |plugin|
        it "#{plugin.plugin_name}: wizard test_args designate a command" do
          source = File.read(plugin.instance_method(:wizard).source_location.first, encoding: Encoding::UTF_8)
          test_args = source.scan(/test_args:\s*'([^']*)'/).flatten
          expect(test_args).not_to(be_empty)
          test_args.each do |args|
            path, unknown = plugin.command_registry.command_path(args.split.map(&:to_sym))
            expect(unknown).to(be_nil, "#{args}: unknown word #{unknown}")
            expect(plugin.command_registry.children_of(path)).to(be_empty, "#{args}: not a leaf command")
          end
        end
      end
    end
  end
end
