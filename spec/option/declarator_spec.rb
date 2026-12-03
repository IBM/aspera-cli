# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../../lib/aspera/cli/option/declarator'
require_relative '../../lib/aspera/cli/parser'

RSpec.describe(Aspera::Cli::Option::Declarator) do
  let(:dummy_class) do
    Class.new do
      extend Aspera::Cli::Option::Declarator

      option :opt_a, description: 'Option A', default: 'val_a'
      option :opt_b, description: 'Option B', allowed: %i[one two]
    end
  end

  describe '.option' do
    it 'registers option specs' do
      expect(dummy_class.option_specs.keys).to(contain_exactly(:opt_a, :opt_b))
      expect(dummy_class.option_specs[:opt_a].description).to(eq('Option A'))
      expect(dummy_class.option_specs[:opt_a].default).to(eq('val_a'))
      expect(dummy_class.option_specs[:opt_b].allowed).to(eq(%i[one two]))
    end

    it 'raises on duplicate option' do
      expect do
        dummy_class.option(:opt_a, description: 'Duplicate')
      end.to(raise_error(ArgumentError, /Duplicate option/))
    end

    it 'refuses a placement: only for the options of plugins' do
      expect { dummy_class.option(:opt_c, description: 'C', before: :opt_a) }.to(raise_error(ArgumentError, /placement is only for options of plugins/))
    end
  end

  describe '.declare_options' do
    it 'declares options onto a parser' do
      parser = instance_double(Aspera::Cli::Parser)
      allow(parser).to(receive(:option_declared?).and_return(false))
      allow(parser).to(receive(:declare))

      dummy_class.declare_options(parser)

      expect(parser).to(have_received(:declare).with(:opt_a, hash_including(description: 'Option A', default: 'val_a')))
      expect(parser).to(have_received(:declare).with(:opt_b, hash_including(description: 'Option B', allowed: %i[one two])))
    end

    it 'forwards help_depth, the default one when not given' do
      parser = Aspera::Cli::Parser.new('test', [])
      dummy_class.declare_options(parser)
      expect(parser.option_def(:opt_a).help_depth).to(eq(Aspera::Cli::Option::Value::DEFAULT_HELP_DEPTH))
      klass = Class.new { extend Aspera::Cli::Option::Declarator }
      klass.option(:opt_h, description: 'Option H', allowed: [Hash], help_depth: 0)
      klass.declare_options(parser)
      expect(parser.option_def(:opt_h).help_depth).to(eq(0))
    end

    it 'does not declare again an option declared with the same definition, whatever its description' do
      parser = Aspera::Cli::Parser.new('test', [])
      parser.declare(:opt_a, description: 'Option A of the engine', default: 'val_a')
      dummy_class.declare_options(parser)
      expect(parser.option_def(:opt_a).description).to(eq('Option A of the engine'))
      expect(parser.option_def(:opt_b).description).to(eq('Option B'))
    end

    it 'refuses an option declared with another definition, with the differences' do
      parser = Aspera::Cli::Parser.new('test', [])
      parser.declare(:opt_b, description: 'Option B', allowed: %i[one three], default: :one)
      expect { dummy_class.declare_options(parser) }
        .to(raise_error(Aspera::Cli::Error, 'option --opt-b declared by ascli and by ascli with different definitions: values one|three / one|two, default one / none'))
    end
  end

  describe 'Proc on_set' do
    let(:flag_class) do
      Class.new do
        extend Aspera::Cli::Option::Declarator

        option :flag, description: 'Flag', allowed: Aspera::Cli::Option::Type::NONE, short: 'F', on_set: -> { @flag_found = true }
      end
    end

    it 'executes a flag on_set callback on the target' do
      parser = Aspera::Cli::Parser.new('test', ['-F'])
      target = Object.new
      flag_class.declare_options(parser, target: target)
      parser.parse_options!
      expect(target.instance_variable_get(:@flag_found)).to(be(true))
    end

    it 'executes a value on_set callback on the target with the new value' do
      value_class = Class.new do
        extend Aspera::Cli::Option::Declarator

        option :val, description: 'Value', on_set: ->(v) { @received = v }
      end
      parser = Aspera::Cli::Parser.new('test', ['--val=abc'])
      target = Object.new
      value_class.declare_options(parser, target: target)
      parser.parse_options!
      expect(target.instance_variable_get(:@received)).to(eq('abc'))
      expect(parser.get_option(:val)).to(eq('abc'))
    end

    it 'calls a Symbol on_set method of the target' do
      value_class = Class.new do
        extend Aspera::Cli::Option::Declarator

        option :val, description: 'Value', on_set: :load_val
      end
      parser = Aspera::Cli::Parser.new('test', ['--val=abc'])
      target = Struct.new(:received) { def load_val(v) = self.received = v }.new
      value_class.declare_options(parser, target: target)
      parser.parse_options!
      expect(target.received).to(eq('abc'))
    end
  end
end
