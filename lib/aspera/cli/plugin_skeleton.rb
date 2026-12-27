# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'info'
require_relative '../bundle_registry'
require_relative '../string_ext'
using Aspera::StringExt

module Aspera
  module Cli
    # Files of a new plugin bundle, created by `config plugins create`: manifest, commands, spec written with the test kit (`TestKit`)
    module PluginSkeleton
      # Version of a new plugin
      VERSION = '0.1.0'

      class << self
        # @param name [String] Name of the plugin: lower case letters, digits and underscores
        # @return [Hash{String => String}] Content of each file, by path in the folder of the bundle
        def files(name)
          {
            BundleRegistry::MANIFEST => manifest(name),
            'commands.rb'            => commands(name),
            "spec/#{name}_spec.rb"   => spec(name)
          }
        end

        private

        def manifest(name)
          <<~END_OF_MANIFEST
            name: #{name}
            title: #{name.snake_to_capital}
            version: #{VERSION}
            engine: '~> #{Info::PLUGIN_API_VERSION}'
            commands: true
          END_OF_MANIFEST
        end

        def commands(name)
          <<~END_OF_COMMANDS
            # frozen_string_literal: true

            require 'aspera/cli/plugins/base'

            module Aspera
              module Plugins
                module #{name.snake_to_capital}
                  # Commands of plugin #{name}
                  class Commands < Cli::Plugins::Base
                    command :example, description: 'Example command', read_only: true

                    def action_example(**) = Cli::Result::Status.new('You called plugin #{name}')
                  end
                end
              end
            end
          END_OF_COMMANDS
        end

        def spec(name)
          <<~END_OF_SPEC
            # frozen_string_literal: true

            # Specs of plugin #{name}, with the test kit of #{Info::CMD_NAME}: commands run in this process,
            # `http_answers { |request| ... }` answers the HTTP requests of the plugin (no network).
            # Run: rspec #{name}/spec

            require 'aspera/cli/test_kit'

            RSpec.describe('Plugin #{name}') do
              include Aspera::Cli::TestKit

              it 'runs command example' do
                expect(ascli('#{name}', 'example').data).to(eq('You called plugin #{name}'))
              end
            end
          END_OF_SPEC
        end
      end
    end
  end
end
