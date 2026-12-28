# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/cli/runner'

module Aspera
  module Cli
    # The path of a schema is checked only when it is used: a wrong one stops the help of the command
    RSpec.describe('Schemas shown in the help') do
      factory = Plugins::Factory.instance
      (factory.plugin_list & BundleRegistry.builtin_names.map(&:to_sym)).each do |name|
        it "exist for each command and option of plugin #{name}" do
          registry = factory.plugin_class(name).command_registry
          # A schema is used by several commands (e.g. mounted ones): rendered once
          schemas = registry.leaf_paths.each_with_object({}) do |path, result|
            registry.arguments_at(path).each { |argument| result[argument.schema] ||= "#{path.join(' ')} <#{argument.name}>" }
            result[registry[path].query_schema] ||= "#{path.join(' ')} --query"
          end
          registry.option_specs.each { |option_name, option| schemas[option.schema] ||= "--#{option_name}" }
          runner = Runner.new([])
          errors = schemas.except(nil).filter_map do |schema, use|
            runner.send(:free_form_description, schema) || runner.send(:schema_documentation, schema)
            nil
          rescue StandardError => e
            "#{use}: #{e.message}"
          end
          expect(errors).to(be_empty)
        end
      end
    end
  end
end
