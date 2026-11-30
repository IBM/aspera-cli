# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# cspell:ignore packges

require_relative 'spec_helper'
require_relative '../lib/aspera/cli/plugins/config'
require_relative '../lib/aspera/cli/plugins/factory'

module Aspera
  module Cli
    RSpec.describe(Plugins::Config) do
      describe '#listed_command_path' do
        let(:registry) { Plugins::Factory.instance.plugin_class(:aoc).command_registry }
        let(:config) { described_class.allocate }

        it 'suggests the closest command for an unknown word' do
          expect { config.send(:listed_command_path, :aoc, registry, %i[packges]) }
            .to(raise_error(BadArgument, /\Ano such command: aoc packges, did you mean: packages\?\nUse:\n/))
        end

        it 'gives the list without suggestion if no command is close' do
          expect { config.send(:listed_command_path, :aoc, registry, %i[zzzzzzzz]) }
            .to(raise_error(BadArgument, /\Ano such command: aoc zzzzzzzz\nUse:\n/))
        end

        it 'returns the path of valid commands' do
          expect(config.send(:listed_command_path, :aoc, registry, %i[packages])).to(eq(%i[packages]))
        end
      end
    end
  end
end
