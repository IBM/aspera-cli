# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/cli/deprecation'
require 'bundler/setup'

module Aspera
  module Cli
    RSpec.describe(Deprecation) do
      describe '.create' do
        it 'builds from a Hash' do
          dep = described_class.create({last: '4.27.0', message: 'use --out.level'})
          expect(dep.last).to(eq('4.27.0'))
          expect(dep.to_s).to(eq('deprecated after 4.27.0: use --out.level'))
        end

        it 'returns nil for nil' do
          expect(described_class.create(nil)).to(be_nil)
        end

        it 'rejects a String' do
          expect { described_class.create('use --out.level') }.to(raise_error(InternalError))
        end

        it 'rejects a missing or invalid version' do
          expect { described_class.create({message: 'use x'}) }.to(raise_error(AssertError))
          expect { described_class.create({last: 'next', message: 'use x'}) }.to(raise_error(AssertError))
        end

        it 'rejects a version not released yet' do
          expect { described_class.create({last: VERSION, message: 'use x'}) }.to(raise_error(AssertError))
        end
      end

      describe 'of a plugin released apart from the gem' do
        it 'gives the name of the plugin with its version' do
          dep = described_class.create({last: '1.3.0', message: 'use --channel', plugin: 'slack', version: '1.4.0'})
          expect(dep.after).to(eq('slack 1.3.0'))
          expect(dep.to_s).to(eq('deprecated after slack 1.3.0: use --channel'))
        end

        it 'checks last against the version of the plugin, not of the gem' do
          expect { described_class.create({last: '1.4.0', message: 'use x', plugin: 'slack', version: '1.4.0'}) }
            .to(raise_error(AssertError, /last \(1.4.0\) must be a released version of plugin slack, before 1.4.0/))
          next_major = "#{Gem::Version.new(VERSION).segments.first + 1}.0.0"
          expect(described_class.create({last: VERSION, message: 'use x', plugin: 'slack', version: next_major}).after).to(eq("slack #{VERSION}"))
        end

        it 'requires the plugin and its version together' do
          expect { described_class.create({last: '1.0.0', message: 'use x', plugin: 'slack'}) }.to(raise_error(AssertError, /plugin and version go together/))
        end
      end
    end
  end
end
