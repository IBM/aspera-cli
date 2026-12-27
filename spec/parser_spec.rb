# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Cli::Parser — no server, no config file needed.
# cspell:ignore confg

require_relative '../lib/aspera/cli/parser'
require 'base64'
require 'stringio'

module Aspera
  module Cli
    RSpec.describe(Parser) do
      # Build a fresh Parser instance with the given argv each time
      def build_parser(argv)
        Parser.new('test', argv)
      end

      describe 'short option parsing' do
        it 'parses -X value when value is glued to flag (-Xvalue)' do
          opts = build_parser(['-Xhello', 'arg1'])
          nil
          opts.declare(:xenon, description: 'Xenon option', short: 'X')
          opts.parse_options!
          received = opts.get_option(:xenon)
          expect(received).to(eq('hello'))
        end

        it 'parses -X value when value is a separate token (after parse via set_option)' do
          opts = build_parser([])
          opts.declare(:xenon, description: 'Xenon option', short: 'X')
          opts.set_option(:xenon, 'world')
          expect(opts.get_option(:xenon)).to(eq('world'))
        end

        it 'parses -X value when value is a space-separated token (-X value)' do
          opts = build_parser(['-X', 'hello'])
          opts.declare(:xenon, description: 'Xenon option', short: 'X')
          opts.parse_options!
          expect(opts.get_option(:xenon)).to(eq('hello'))
          expect(opts.final_errors).to(be_empty)
        end

        it 'raises BadArgument for -X alone (no value)' do
          opts = build_parser(['-X'])
          opts.declare(:xenon, description: 'Xenon option', short: 'X')
          expect { opts.parse_options! }.to(raise_error(BadArgument, /requires a value/))
        end

        it 'does not consume the next token for flag options (TYPES_NONE) with -N syntax' do
          opts = build_parser(['-N', 'myarg'])
          opts.declare(:no_default, description: 'No default flag', short: 'N', allowed: Option::Type::NONE) do
            # flag callback — no-op
          end
          opts.parse_options!
          # The positional arg must still be available
          expect(opts.get_next_argument('arg')).to(eq('myarg'))
        end

        context 'with an on_set callback (like --preset / -P)' do
          it 'passes the glued value to the on_set callback when using -Pvalue syntax' do
            received = nil
            target = Object.new
            target.define_singleton_method(:my_preset=) { |v| received = v }

            opts = build_parser(['-Pmypreset'])
            opts.declare(
              :my_preset, description: 'Load preset', short: 'P',
              on_set: target.method(:my_preset=)
            )
            opts.parse_options!
            expect(received).to(eq('mypreset'))
          end

          it 'passes the space-separated value to the on_set callback when using -P value syntax' do
            received = nil
            target = Object.new
            target.define_singleton_method(:my_preset=) { |v| received = v }

            opts = build_parser(['-P', 'mypreset'])
            opts.declare(
              :my_preset, description: 'Load preset', short: 'P',
              on_set: target.method(:my_preset=)
            )
            opts.parse_options!
            expect(received).to(eq('mypreset'))
          end
        end
      end

      describe 'long option parsing' do
        it 'parses --option=value (inline = form)' do
          opts = build_parser(['--log-level=debug'])
          opts.declare(:log_level, description: 'Log level', allowed: %i[debug info warn error])
          opts.parse_options!
          expect(opts.get_option(:log_level)).to(eq(:debug))
        end

        it 'parses --option value (space-separated form)' do
          opts = build_parser(['--log-level', 'debug'])
          opts.declare(:log_level, description: 'Log level', allowed: %i[debug info warn error])
          opts.parse_options!
          expect(opts.get_option(:log_level)).to(eq(:debug))
          expect(opts.final_errors).to(be_empty)
        end

        it 'parses --query=@json:{"a":1} (inline = form, JSON value via extended value)' do
          opts = build_parser(['--query=@json:{"a":1}'])
          opts.declare(:query, description: 'Query filter', allowed: [Hash, NilClass])
          opts.parse_options!
          expect(opts.get_option(:query)).to(eq({'a' => 1}))
        end

        it 'parses --query @json:{"a":1} (space-separated form, JSON value via extended value)' do
          opts = build_parser(['--query', '@json:{"a":1}'])
          opts.declare(:query, description: 'Query filter', allowed: [Hash, NilClass])
          opts.parse_options!
          expect(opts.get_option(:query)).to(eq({'a' => 1}))
          expect(opts.final_errors).to(be_empty)
        end

        it 'does not consume next token for TYPES_NONE flags (--show-config style)' do
          opts = build_parser(['--no-flag', 'myarg'])
          opts.declare(:no_flag, description: 'No flag', allowed: Option::Type::NONE) do
            # flag callback — no-op
          end
          opts.parse_options!
          expect(opts.get_next_argument('arg')).to(eq('myarg'))
        end

        it 'leaves positional args intact when option has inline value' do
          opts = build_parser(['--level=info', 'cmd'])
          opts.declare(:level, description: 'Level', allowed: %i[debug info warn])
          opts.parse_options!
          expect(opts.get_option(:level)).to(eq(:info))
          expect(opts.get_next_argument('cmd')).to(eq('cmd'))
        end

        it 'leaves remaining positional args intact when option uses space-separated value' do
          opts = build_parser(['--level', 'info', 'cmd'])
          opts.declare(:level, description: 'Level', allowed: %i[debug info warn])
          opts.parse_options!
          expect(opts.get_option(:level)).to(eq(:info))
          expect(opts.get_next_argument('cmd')).to(eq('cmd'))
        end

        it 'respects -- stop marker: token after -- is not consumed as option value' do
          opts = build_parser(['--', '--level', 'info'])
          opts.declare(:level, description: 'Level', allowed: %i[debug info warn])
          opts.parse_options!
          expect(opts.get_option(:level)).to(be_nil)
          # Both tokens after -- are positional args
          expect(opts.get_next_argument('a')).to(eq('--level'))
          expect(opts.get_next_argument('b')).to(eq('info'))
        end

        describe 'dotted notation' do
          it 'supports --a.b.c=val (inline)' do
            opts = build_parser(['--custom.field=42'])
            opts.declare(:custom, description: 'Custom object', allowed: [Hash, NilClass])
            opts.parse_options!
            expect(opts.get_option(:custom)).to(eq({'field' => 42}))
          end

          it 'supports --a.b.c val (space-separated)' do
            opts = build_parser(['--custom.field', '42'])
            opts.declare(:custom, description: 'Custom object', allowed: [Hash, NilClass])
            opts.parse_options!
            expect(opts.get_option(:custom)).to(eq({'field' => 42}))
            expect(opts.final_errors).to(be_empty)
          end

          it 'fills an array nested in a Hash with successive indexes' do
            opts = build_parser(['--custom.fld.0=name', '--custom.fld.1=id', '--custom.opt=true'])
            opts.declare(:custom, description: 'Custom object', allowed: [Hash, NilClass])
            opts.parse_options!
            expect(opts.get_option(:custom)).to(eq({'fld' => %w[name id], 'opt' => true}))
          end

          it 'fills an Array option with successive indexes' do
            opts = build_parser(['--list.0=a', '--list.1=b'])
            opts.declare(:list, description: 'List', allowed: Array)
            opts.parse_options!
            expect(opts.get_option(:list)).to(eq(%w[a b]))
          end

          it 'keeps a Proc in the current value' do
            format = ->(s) { s }
            opts = build_parser(['--custom.level=debug'])
            opts.declare(:custom, description: 'Custom object', allowed: Hash)
            opts.set_option(:custom, {'format' => format})
            opts.parse_options!
            expect(opts.get_option(:custom)).to(eq({'format' => format, 'level' => 'debug'}))
          end
        end
      end

      describe 'args_as_extended (@:)' do
        # The @: extended value handler is normally registered by Runner, so we register it here for unit tests.
        before do
          ExtendedValue.instance.on(:'') { |v| @opts.args_as_extended(v) }
        end

        it 'collects key=value args after the option using @: (no leading positional args)' do
          @opts = build_parser(['--query', '@:', 'status=active', 'END'])
          @opts.declare(:query, description: 'Query filter', allowed: [Hash, NilClass])
          @opts.parse_options!
          expect(@opts.get_option(:query)).to(eq({'status' => 'active'}))
          expect(@opts.command_or_arg_empty?).to(be(true))
        end

        it 'skips leading positional args before the option when using @:' do
          # argv: cmd --query @: a=b END
          # "cmd" is a positional arg before --query; it must remain available after @: collection.
          @opts = build_parser(['cmd', '--query', '@:', 'a=b', 'END'])
          @opts.declare(:query, description: 'Query filter', allowed: [Hash, NilClass])
          @opts.parse_options!
          expect(@opts.get_option(:query)).to(eq({'a' => 'b'}))
          # "cmd" must still be reachable as a positional argument
          expect(@opts.get_next_argument('cmd')).to(eq('cmd'))
        end
      end

      describe 'edge cases' do
        it 'raises BadArgument for a long option at end of line with no following value' do
          opts = build_parser(['--level'])
          opts.declare(:level, description: 'Level', allowed: %i[debug info warn])
          expect { opts.parse_options! }.to(raise_error(BadArgument, /requires a value/))
        end

        it 'does not take a following option as value' do
          opts = build_parser(['--name', '--level=info'])
          opts.declare(:name, description: 'Name')
          opts.declare(:level, description: 'Level', allowed: %i[debug info warn])
          expect { opts.parse_options! }.to(raise_error(BadArgument, /requires a value/))
        end

        it 'accepts a negative number and a single dash as values' do
          opts = build_parser(['--count', '-5', '--name', '-'])
          opts.declare(:count, description: 'Count', allowed: Option::Type::INTEGER)
          opts.declare(:name, description: 'Name')
          opts.parse_options!
          expect(opts.get_option(:count)).to(eq(-5))
          expect(opts.get_option(:name)).to(eq('-'))
        end

        it 'converts a float option value' do
          opts = build_parser(['--ratio=0.25', '--whole=@json:2'])
          opts.declare(:ratio, description: 'Ratio', allowed: Option::Type::FLOAT)
          opts.declare(:whole, description: 'Whole', allowed: Option::Type::FLOAT)
          opts.parse_options!
          expect(opts.get_option(:ratio)).to(eq(0.25))
          expect(opts.get_option(:whole)).to(eql(2.0))
        end

        it 'raises for an invalid float option value' do
          opts = build_parser(['--ratio=abc'])
          opts.declare(:ratio, description: 'Ratio', allowed: Option::Type::FLOAT)
          expect { opts.parse_options! }.to(raise_error(BadArgument, /ratio: invalid number: abc/))
        end

        it 'converts a decimal integer option value, also with leading zero' do
          opts = build_parser(['--count=08'])
          opts.declare(:count, description: 'Count', allowed: Option::Type::INTEGER)
          expect(opts.get_option(:count)).to(eq(8))
        end

        it 'raises for an invalid integer option value' do
          opts = build_parser(['--count=abc'])
          opts.declare(:count, description: 'Count', allowed: Option::Type::INTEGER)
          expect { opts.parse_options! }.to(raise_error(BadArgument, /count: invalid integer: abc/))
        end

        it 'converts a String to a list for a list option' do
          opts = build_parser(['--folders=a'])
          opts.declare(:folders, description: 'Folders', allowed: Option::Type::STRING_ARRAY)
          expect(opts.get_option(:folders)).to(eq(['a']))
        end

        it 'raises for a list option with an element that is not a String' do
          opts = build_parser(['--folders=@json:["a",1]'])
          opts.declare(:folders, description: 'Folders', allowed: Option::Type::STRING_ARRAY)
          expect { opts.parse_options! }.to(raise_error(BadArgument, /Option folders: expecting all as String, but have \[String, Integer\]/))
        end

        it 'converts a decimal integer argument, also with leading zero' do
          expect(build_parser(['08']).get_next_argument('count', validation: Option::Type::INTEGER)).to(eq(8))
        end

        it 'raises BadArgument for a flag given a value' do
          opts = build_parser(['--flag=x'])
          opts.declare(:flag, description: 'Flag', allowed: Option::Type::NONE) { nil }
          expect { opts.parse_options! }.to(raise_error(BadArgument, /does not take a value/))
        end
      end

      describe 'incremental declaration' do
        it 'keeps unknown option with its space-separated value for a later parse' do
          opts = build_parser(['--late', 'val', 'cmd'])
          opts.parse_options!
          # value is claimed by the unknown option, not a positional argument
          expect(opts.get_next_argument('cmd')).to(eq('cmd'))
          opts.declare(:late, description: 'Late option')
          opts.parse_options!
          expect(opts.get_option(:late)).to(eq('val'))
          expect(opts.final_errors).to(be_empty)
        end

        it 'keeps positional order for unknown dotted option' do
          opts = build_parser(['cmd1', '--custom.x', 'val', 'cmd2'])
          opts.parse_options!
          expect(opts.get_next_argument('a', multiple: true)).to(eq(%w[cmd1 cmd2]))
          opts.declare(:custom, description: 'Custom object', allowed: [Hash, NilClass])
          opts.parse_options!
          expect(opts.get_option(:custom)).to(eq({'x' => 'val'}))
        end

        it 'gives back the token following a flag declared later' do
          opts = build_parser(['-N', 'cmd', '--help', 'sub'])
          opts.parse_options!
          count = 0
          opts.declare(:no_default, description: 'No default', short: 'N', allowed: Option::Type::NONE) { count += 1 }
          opts.declare(:help, description: 'Help', short: 'h', allowed: Option::Type::NONE) { count += 1 }
          opts.parse_options!
          expect(count).to(eq(2))
          expect(opts.get_next_argument('a', multiple: true)).to(eq(%w[cmd sub]))
        end

        it 'supports combined short flags' do
          opts = build_parser(['-hN'])
          called = []
          opts.declare(:help, description: 'Help', short: 'h', allowed: Option::Type::NONE) { called << :help }
          opts.declare(:no_default, description: 'No default', short: 'N', allowed: Option::Type::NONE) { called << :no_default }
          opts.parse_options!
          expect(called).to(eq(%i[help no_default]))
        end

        it 'calls on_set method of a flag' do
          opts = build_parser(['-N'])
          target = Struct.new(:called) { def flag_found = self.called = true }.new(false)
          opts.declare(:no_default, description: 'No default', short: 'N', allowed: Option::Type::NONE, on_set: target.method(:flag_found))
          opts.parse_options!
          expect(target.called).to(be(true))
        end

        it 'accepts unique abbreviation of long option' do
          opts = build_parser(['--form=json'])
          opts.declare(:format, description: 'Format')
          opts.parse_options!
          expect(opts.get_option(:format)).to(eq('json'))
        end

        it 'raises BadArgument for ambiguous abbreviation' do
          opts = build_parser(['--fo=json'])
          opts.declare(:format, description: 'Format')
          opts.declare(:folder, description: 'Folder')
          expect { opts.parse_options! }.to(raise_error(BadArgument, /Ambiguous option/))
        end

        it 'raises BadArgument when a later declaration makes a used abbreviation ambiguous' do
          opts = build_parser(['--fo=json'])
          opts.declare(:format, description: 'Format')
          opts.parse_options!
          expect { opts.declare(:folder, description: 'Folder') }.to(raise_error(BadArgument, /Ambiguous option/))
        end
      end

      describe 'value sources priority' do
        it 'does not override command line with a preset added later' do
          opts = build_parser(['--name=cli'])
          opts.declare(:name, description: 'Name')
          opts.parse_options!
          opts.add_option_preset({name: 'preset'}, 'test')
          opts.parse_options!
          expect(opts.get_option(:name)).to(eq('cli'))
        end

        it 'merges a preset added later under a Hash from command line' do
          opts = build_parser(['--vault.name=cli'])
          opts.declare(:vault, description: 'Vault', allowed: Hash)
          opts.parse_options!
          opts.add_option_preset({vault: {'type' => 'file', 'name' => 'preset'}}, 'test', override: false)
          opts.parse_options!
          expect(opts.get_option(:vault)).to(eq({'type' => 'file', 'name' => 'cli'}))
        end

        it 'does not fill a Hash emptied on command line with a preset added later' do
          opts = build_parser(['--vault=@none:'])
          opts.declare(:vault, description: 'Vault', allowed: Hash)
          opts.parse_options!
          opts.add_option_preset({vault: {'type' => 'file'}}, 'test')
          opts.parse_options!
          expect(opts.get_option(:vault)).to(eq({}))
        end

        it 'does not restore a value explicitly cleared on command line' do
          opts = build_parser(['--name=@none:'])
          opts.declare(:name, description: 'Name')
          opts.add_option_preset({name: 'preset'}, 'test')
          opts.parse_options!
          expect(opts.get_option(:name)).to(be_nil)
        end

        it 'does not override a preset with a plugin default preset added later' do
          opts = build_parser([])
          opts.declare(:name, description: 'Name')
          opts.add_option_preset({name: 'preset'}, 'test')
          opts.parse_options!
          opts.add_option_preset({name: 'default'}, 'test', override: false)
          opts.parse_options!
          expect(opts.get_option(:name)).to(eq('preset'))
        end
      end

      describe 'automatic parse' do
        it 'applies command line on read of option, without explicit parse' do
          opts = build_parser(['--name', 'val', 'cmd'])
          opts.declare(:name, description: 'Name')
          expect(opts.get_option(:name)).to(eq('val'))
          expect(opts.get_next_argument('cmd')).to(eq('cmd'))
        end

        it 'applies options declared after a first read' do
          opts = build_parser(['cmd', '--late=val'])
          expect(opts.get_next_argument('cmd')).to(eq('cmd'))
          opts.declare(:late, description: 'Late option')
          expect(opts.get_option(:late)).to(eq('val'))
          expect(opts.final_errors).to(be_empty)
        end
      end

      describe '#refuse_unknown_options' do
        # @return [Parser] Parser of argv, with option `known` declared
        def parser_with_known(argv)
          build_parser(argv).tap { |opts| opts.declare(:known, description: 'Known') }
        end

        it 'refuses a long option neither declared nor declarable, with its value' do
          opts = parser_with_known(['--known=1', '--to-foldr=/x', '--other', 'val', 'cmd'])
          expect { opts.refuse_unknown_options { Set[:to_folder] } }.to(raise_error(UnknownOptions, 'unprocessed options: ["--to-foldr=/x", "--other val"]'))
        end

        it 'is a command line error' do
          expect(UnknownOptions.ancestors).to(include(BadArgument))
        end

        it 'accepts an option declared later, then applied as before' do
          opts = parser_with_known(['--late=1'])
          expect { opts.refuse_unknown_options { Set[:late] } }.not_to(raise_error)
          opts.declare(:late, description: 'Late')
          expect(opts.get_option(:late)).to(eq('1'))
          expect(opts.final_errors).to(be_empty)
        end

        it 'accepts an abbreviation of an option declared later, not with dot-path notation' do
          opts = parser_with_known(['--lat=1'])
          expect { opts.refuse_unknown_options { Set[:late] } }.not_to(raise_error)
          opts = parser_with_known(['--lat.x=1'])
          expect { opts.refuse_unknown_options { Set[:late] } }.to(raise_error(UnknownOptions, /--lat\.x=1/))
        end

        it 'accepts dot-path notation of an option declared later' do
          opts = parser_with_known(['--late.x=1'])
          expect { opts.refuse_unknown_options { Set[:late] } }.not_to(raise_error)
        end

        it 'does not compute the names when all long options are declared, and does not check short options' do
          opts = parser_with_known(['--known=1', '-Z', 'cmd'])
          expect { opts.refuse_unknown_options { raise 'names computed' } }.not_to(raise_error)
          expect(opts.final_errors).to(eq(['unprocessed options: ["-Z cmd"]']))
        end

        it 'does not check values of environment variables' do
          stub_const('ENV', ENV.to_h.merge('TEST_UNKNOWN_OPT' => '1'))
          opts = parser_with_known([])
          expect { opts.refuse_unknown_options { raise 'names computed' } }.not_to(raise_error)
        end
      end

      describe 'option kinds' do
        it 'recognizes boolean whatever the order of classes' do
          opts = build_parser(['--flag=no'])
          opts.declare(:flag, description: 'Flag', allowed: [TrueClass, FalseClass])
          expect(opts.get_option(:flag)).to(be(false))
        end

        it 'accepts @none: on an integer option allowing nil' do
          opts = build_parser(['--count=@none:'])
          opts.declare(:count, description: 'Count', allowed: [Integer, NilClass])
          expect(opts.get_option(:count)).to(be_nil)
        end

        it 'accepts a boolean for an enum including yes and no' do
          opts = build_parser([])
          opts.declare(:reset, description: 'Reset', allowed: %i[no header read])
          opts.set_option(:reset, false)
          expect(opts.get_option(:reset)).to(eq(:no))
        end

        it 'rejects a boolean for an enum without yes and no' do
          opts = build_parser([])
          opts.declare(:level, description: 'Level', allowed: %i[debug info])
          expect { opts.set_option(:level, true) }.to(raise_error(BadArgument, /unknown value/))
        end

        it 'shows allowed values, or types when not plain String' do
          opts = build_parser([])
          opts.declare(:text, description: 'Text')
          opts.declare(:level, description: 'Level', allowed: %i[debug info])
          opts.declare(:count, description: 'Count', allowed: [Integer, NilClass])
          opts.declare(:params, description: 'Params', allowed: [Hash, String])
          info = opts.declared_options.slice(:text, :level, :count, :params).transform_values(&:allowed_info)
          expect(info).to(eq(text: nil, level: 'debug|info', count: 'Integer', params: 'Hash|String'))
        end
      end

      describe '.smart_convert' do
        # Text of a secret that looks like a number
        let(:digits) { "00#{SecureRandom.random_number(10**6)}" }

        it 'converts true, yes, false and no to Boolean' do
          expect(%w[true yes false no].map { |v| Parser.smart_convert(v) }).to(eq([true, true, false, false]))
        end

        it 'converts numbers, and keeps other strings' do
          expect(%w[1 1.5 yess].map { |v| Parser.smart_convert(v) }).to(eq([1, 1.5, 'yess']))
        end

        it 'converts integers in base 10, also with leading zero' do
          expect(%w[010 08].map { |v| Parser.smart_convert(v) }).to(eq([10, 8]))
        end

        it 'converts only to the expected types, and keeps the text otherwise: the check of the schema reports it' do
          given = %w[0012 yes 12E5 text]
          expected = {
            nil                => [12, true, 1_200_000.0, 'text'],
            %w[string]         => given,
            %w[integer]        => [12, 'yes', '12E5', 'text'],
            %w[number]         => [12, 'yes', 1_200_000.0, 'text'],
            %w[boolean]        => ['0012', true, '12E5', 'text'],
            %w[string integer] => [12, 'yes', '12E5', 'text'],
            %w[object]         => given
          }
          expect(expected.keys.to_h { |types| [types, given.map { |v| Parser.smart_convert(v, types: types) }] }).to(eq(expected))
        end

        it 'evaluates an extended value whatever the expected type' do
          expect(Parser.smart_convert('@json:[1]', types: %w[string])).to(eq([1]))
          expect(Parser.smart_convert('@val:0012', types: %w[integer])).to(eq('0012'))
        end

        it 'keeps the text of a number too large' do
          expect(Parser.smart_convert('12345E99999')).to(eq('12345E99999'))
          expect(Parser.smart_convert('-1E999', types: %w[number])).to(eq('-1E999'))
        end

        it 'uses the type of the key in the schema of the option' do
          opts = build_parser(['--smtp.username=0012', "--smtp.password=#{digits}", '--smtp.server=no', '--smtp.port=0025', '--smtp.tls=yes'])
          opts.declare(:smtp, schema: Aspera::Schema::Registry::SMTP_OPTIONS)
          expect(opts.get_option(:smtp)).to(eq({'username' => '0012', 'password' => digits, 'server' => 'no', 'port' => 25, 'tls' => true}))
        end

        it 'keeps the digits of a secret whose type is not known, not of other keys' do
          opts = build_parser(["--custom.password=#{digits}", '--custom.reset_password=yes', '--custom.count=0012', "a.client_secret=#{digits}", 'a.count=12'])
          opts.declare(:custom, description: 'Object', allowed: Hash)
          expect(opts.get_option(:custom)).to(eq({'password' => digits, 'reset_password' => true, 'count' => 12}))
          expect(opts.args_as_extended('')).to(eq({'a' => {'client_secret' => digits, 'count' => 12}}))
        end

        it 'keeps the digits of a secret in the options stored in a preset' do
          opts = build_parser(["--password=#{digits}", '--port=0012', '--smtp.username=0012'])
          opts.declare(:smtp, schema: Aspera::Schema::Registry::SMTP_OPTIONS)
          opts.parse_options!
          expect(opts.unprocessed_options_with_value).to(include('password' => digits, 'port' => 12))
        end

        it 'converts a dotted option value' do
          opts = build_parser(['--custom.a=yes', '--custom.b=no'])
          opts.declare(:custom, description: 'Custom object', allowed: Hash)
          expect(opts.get_option(:custom)).to(eq({'a' => true, 'b' => false}))
        end
      end

      describe 'misc' do
        it 'returns a boolean from get_from_list for exact and prefix match' do
          expect(Parser.get_from_list('yes', 'b', BoolValue::ALL)).to(be(true))
          expect(Parser.get_from_list('ye', 'b', BoolValue::ALL)).to(be(true))
          expect(Parser.get_from_list('no', 'b', BoolValue::ALL)).to(be(false))
        end

        it 'suggests the closest value on unknown value' do
          expect { Parser.get_from_list('confg', 'command', %i[config aoc faspex5]) }.to(raise_error(BadArgument, /unknown value for command: confg, did you mean: config\?\nUse:\n- aoc\n- config/))
        end

        it 'gives no suggestion when no value is close' do
          expect { Parser.get_from_list('zzzzzz', 'command', %i[config aoc]) }.to(raise_error(BadArgument) { |e| expect(e.message).not_to(include('did you mean')) })
        end

        it 'still accepts a prefix as abbreviation' do
          expect(Parser.get_from_list('conf', 'command', %i[config aoc])).to(eq(:config))
        end

        it 'checks the next argument without consuming it' do
          opts = build_parser(%w[a b])
          expect(opts.next_argument_in?(%w[a x])).to(be(true))
          expect(opts.next_argument_in?(%w[b])).to(be(false))
          expect(opts.get_next_argument('first')).to(eq('a'))
          expect(build_parser([]).next_argument_in?(%w[a])).to(be(false))
        end

        it 'does not evaluate an argument with evaluate: :none' do
          opts = build_parser(%w[@json:[1] @json:[1]])
          expect(opts.get_next_argument('raw', evaluate: :none)).to(eq('@json:[1]'))
          expect(opts.get_next_argument('evaluated', validation: nil)).to(eq([1]))
        end

        it 'converts an argument with evaluate: :smart, evaluating it once' do
          opts = build_parser(%w[yes 40000 @val:40000 @val:@json:[1] @json:[1]])
          expect(Array.new(5) { opts.get_next_argument('smart', validation: nil, evaluate: :smart) }).to(eq([true, 40_000, '40000', '@json:[1]', [1]]))
        end

        it 'checks the next arguments in order without consuming them' do
          opts = build_parser(%w[--x=1 a b c])
          expect(opts.next_arguments?(%w[a b])).to(be(true))
          expect(opts.next_arguments?(%w[b a])).to(be(false))
          expect(opts.next_arguments?(%w[a b c d])).to(be(false))
          expect(opts.get_next_argument('first')).to(eq('a'))
          expect(build_parser(%w[a]).next_arguments?([])).to(be(true))
          expect(build_parser(%w[pre upd name]).next_arguments?(%w[preset update])).to(be(false))
          expect(build_parser(%w[pre upd name]).next_arguments?(%w[preset update], abbreviated: true)).to(be(true))
          expect(build_parser(%w[pre set name]).next_arguments?(%w[preset update], abbreviated: true)).to(be(false))
          expect(build_parser(%w[pre]).next_arguments?(%w[preset update], abbreviated: true)).to(be(false))
        end

        it 'stores the value and calls the on_set callback with it' do
          target = Struct.new(:path).new
          opts = build_parser([])
          opts.declare(:path, description: 'Path', on_set: target.method(:path=))
          opts.add_option_preset({path: '/a'}, 'test')
          opts.parse_options!
          expect(target.path).to(eq('/a'))
          expect(opts.get_option(:path)).to(eq('/a'))
        end

        it 'calls the on_set callback with the merged value of a Hash option' do
          received = []
          opts = build_parser(['--opt.b=2'])
          opts.declare(:opt, description: 'Opt', allowed: Hash, on_set: ->(v) { received.push(v) })
          opts.add_option_preset({opt: {'a' => 1}}, 'test')
          opts.parse_options!
          expect(received.last).to(eq({'a' => 1, 'b' => 2}))
          # Previous value is not modified in place by dot notation
          expect(received[-2]).to(eq({'a' => 1}))
        end

        it 'stores a String as a Hash with shorthand' do
          opts = build_parser(['--transfer.url=u', '--transfer=node'])
          opts.declare(:transfer, description: 'Transfer', allowed: [Hash, String], shorthand: 'agent')
          opts.parse_options!
          expect(opts.get_option(:transfer)).to(eq({'url' => 'u', 'agent' => 'node'}))
        end

        it 'converts a Hash before merge' do
          opts = build_parser(['--opt=@json:{"old":1}', '--opt.new.b=2'])
          opts.declare(:opt, description: 'Opt', allowed: Hash, convert: ->(v) { v.key?('old') ? {'new' => {'a' => v['old']}} : v })
          opts.add_option_preset({opt: {'new' => {'c' => 3}}}, 'test')
          opts.parse_options!
          expect(opts.get_option(:opt)).to(eq({'new' => {'a' => 1, 'b' => 2, 'c' => 3}}))
        end

        it 'clears an option and calls its on_set callback' do
          target = Struct.new(:val).new('x')
          opts = build_parser([])
          opts.declare(:val, description: 'Val', on_set: target.method(:val=))
          opts.clear_option(:val)
          expect(opts.get_option(:val)).to(be_nil)
          expect(target.val).to(be_nil)
        end

        it 'unprocessed_options_with_value after_command: only options after the last command word' do
          opts = build_parser(['--before=1', 'preset', 'update', 'p1', '--url=https://x', '--user.name=me'])
          opts.parse_options!
          expect(opts.get_next_command(%i[preset])).to(eq(:preset))
          expect(opts.get_next_command(%i[update])).to(eq(:update))
          expect(opts.get_next_argument('name')).to(eq('p1'))
          expect(opts.unprocessed_options_with_value(after_command: true)).to(eq({'url' => 'https://x', 'user' => {'name' => 'me'}}))
        end

        it 'unprocessed_options_with_value consumes space-separated values' do
          opts = build_parser(['--url', 'https://x', '--user.name=me', 'cmd'])
          opts.parse_options!
          expect(opts.unprocessed_options_with_value).to(eq({'url' => 'https://x', 'user' => {'name' => 'me'}}))
          expect(opts.get_next_argument('a', multiple: true)).to(eq(%w[cmd]))
          expect(opts.final_errors).to(be_empty)
        end
      end

      describe 'secret values of options not declared yet' do
        # @return [Boolean] `true` if value is hidden in logs
        def hidden?(value)
          !Secret::Hider.instance.hidden_copy("text #{value} text").include?(value)
        end

        it 'hides a secret from env var, also in the pending value structure' do
          ENV['TEST_VAULT_PASSWORD'] = '<ENV_PASSWORD>'
          opts = build_parser([])
          expect(hidden?('<ENV_PASSWORD>')).to(be(true))
          expect(Secret::Hider.instance.hidden_copy({vault_password: [{value: '<ENV_PASSWORD>', source: :env}]}).to_s).not_to(include('<ENV_PASSWORD>'))
          opts.declare(:vault_password, description: 'Vault password')
          expect(opts.get_option(:vault_password)).to(eq('<ENV_PASSWORD>'))
        ensure
          ENV.delete('TEST_VAULT_PASSWORD')
        end

        it 'hides a secret from preset, also nested' do
          opts = build_parser([])
          opts.add_option_preset({password: '<PRESET_PASSWORD>', vault: {'secret' => 'pending-nested-value'}, name: 'pending-public-value'}, 'test')
          expect(hidden?('<PRESET_PASSWORD>')).to(be(true))
          expect(hidden?('pending-nested-value')).to(be(true))
          expect(hidden?('pending-public-value')).to(be(false))
        end

        it 'hides a secret of an unprocessed option' do
          opts = build_parser(['--user.password=<CLI_PASSWORD>'])
          opts.parse_options!
          expect(opts.unprocessed_options_with_value).to(eq({'user' => {'password' => '<CLI_PASSWORD>'}}))
          expect(hidden?('<CLI_PASSWORD>')).to(be(true))
        end

        describe 'command line, before options are declared' do
          # @return [Array<String>] messages logged at level trace1 while executing the block
          def trace1_messages
            messages = []
            allow(Log.log).to(receive(:trace1)) { |*args, &block| messages.push(block ? block.call : args.first) }
            yield
            messages
          end

          it 'hides the value of a secret option, also with dot notation, or as separate token' do
            CommandLine.new(['--password=<LONG_PASSWORD>', '--vault.password=<VAULT_PASSWORD>', '--secret', '<SEPARATE_SECRET>'])
            expect(hidden?('<LONG_PASSWORD>')).to(be(true))
            expect(hidden?('<VAULT_PASSWORD>')).to(be(true))
            expect(hidden?('<SEPARATE_SECRET>')).to(be(true))
          end

          it 'hides a short secret value in options shown in logs and messages' do
            cmd = nil
            messages = trace1_messages { cmd = CommandLine.new(['--password=<PW>', '--token', '<TK>', 'arg']) }
            marker = Secret::Hider.instance.hidden_copy('<PW>')
            expect(cmd.pending_options).to(eq(["--password=#{marker}", "--token #{marker}"]))
            expect(cmd.pending_options.join).not_to(include('<PW>', '<TK>'))
            expect(messages.join).not_to(include('<PW>', '<TK>'))
            expect(messages.join).to(include('--password='))
          end

          it 'hides a short secret value in logs of option evaluation' do
            opts = build_parser(['--password=<PW2>'])
            messages = trace1_messages do
              opts.declare(:password, description: 'Password')
              expect(opts.get_option(:password)).to(eq('<PW2>'))
            end
            expect(messages.join).to(include('password <-'))
            expect(messages.join).not_to(include('<PW2>'))
          end

          it 'hides a structured value with a secret key, as a whole' do
            raw_json = '@json:{"user":"public-json-value","password":"<JS>"}'
            raw_yaml = '@yaml:{user: public-yaml-value, passphrase: <YM>}'
            CommandLine.new(["--vault=#{raw_json}", "--other=#{raw_yaml}"])
            [raw_json, raw_yaml, raw_json.delete_prefix('@json:'), '<JS>', '<YM>'].each do |value|
              expect(Secret::Hider.instance.hidden_copy(value)).not_to(eq(value))
            end
          end

          it 'hides the context of a Faspex 5 public link (with the passcode) in the URL, not the rest of the URL' do
            # base64 with `+` and padding, not URL-encoded in the link
            context = Base64.strict_encode64(JSON.generate({'type' => 'received_package', 'passcode' => '<LINK_PASSCODE>'}))
            messages = trace1_messages { CommandLine.new(["--url=https://faspex.example.com/aspera/faspex/public/package?context=#{context}"]) }
            expect(messages.join).to(include('--url=https://faspex.example.com/aspera/faspex/public/package?context='))
            expect(messages.join).not_to(include(context, '<LINK_PASSCODE>'))
            expect(hidden?('<LINK_PASSCODE>')).to(be(true))
          end

          it 'does not hide a structured value without secret, or that cannot be decoded' do
            raw_values = ['@json:{"user":"public-json-only"}', '@json:{"password":', '@yaml:[public-yaml-only]']
            CommandLine.new(raw_values.map { |v| "--vault=#{v}" })
            raw_values.each do |value|
              expect(Secret::Hider.instance.hidden_copy(value)).to(eq(value))
            end
          end
        end
      end

      describe 'schema of an option' do
        smtp = Aspera::Schema::Registry::SMTP_OPTIONS

        it 'checks a declared default value' do
          expect { build_parser([]).declare(:smtp, description: 'Mail server', schema: smtp, default: {'port' => 'x'}) }
            .to(raise_error(BadArgument, %r{`/port` is not an integer}))
        end

        it 'does not check a value set by the program' do
          opts = build_parser([])
          opts.declare(:smtp, description: 'Mail server', schema: smtp)
          expect { opts.set_option(:smtp, {'port' => 'x'}) }.not_to(raise_error)
        end

        it 'enforces required properties of a complete value only' do
          opts = build_parser(['--smtp=@json:{"port":25}'])
          opts.declare(:smtp, description: 'Mail server', schema: smtp)
          opts.parse_options!
          expect(opts.get_option(:smtp)).to(eq({'port' => 25}))
          expect { opts.get_option(:smtp, complete: true) }.to(raise_error(BadArgument, /missing required properties: server/))
        end

        it 'takes a null value of a complete value as a removed key' do
          opts = build_parser(['--smtp=@json:{"server":"smtp.example.com","port":null}'])
          opts.declare(:smtp, description: 'Mail server', schema: smtp)
          opts.parse_options!
          expect(opts.get_option(:smtp, complete: true)).to(eq({'server' => 'smtp.example.com', 'port' => nil}))
        end
      end

      describe '#get_option with schema: contextual override' do
        def build_query_option(opts)
          opts.declare(:query, description: 'Query filter', allowed: [Hash, NilClass])
          opts
        end

        it 'set_option stores "help" without raising when option has no static schema' do
          opts = build_query_option(build_parser([]))
          expect { opts.set_option(:query, 'help') }.not_to(raise_error)
        end

        it 'raises SchemaRequest in get_option when value is "help" and schema: is provided' do
          opts = build_query_option(build_parser([]))
          opts.set_option(:query, 'help')
          expect do
            opts.get_option(:query, schema: 'faspex:paths./packages.get.parameters')
          end.to(raise_error(SchemaRequest) do |e|
            expect(e.path).to(eq('faspex:paths./packages.get.parameters'))
            expect(e.message).to(include('query'))
          end)
        end

        it 'returns the value normally when schema: is provided but value is not "help"' do
          opts = build_query_option(build_parser([]))
          opts.set_option(:query, {'status' => 'completed'})
          expect(opts.get_option(:query, schema: 'faspex:paths./packages.get.parameters')).to(eq({'status' => 'completed'}))
        end

        it 'does not raise SchemaRequest in get_option when schema: is nil and value is "help"' do
          opts = build_query_option(build_parser([]))
          opts.set_option(:query, 'help')
          expect { opts.get_option(:query) }.not_to(raise_error(SchemaRequest))
        end

        it 'returns nil normally when schema: is provided but no value is set' do
          opts = build_query_option(build_parser([]))
          expect(opts.get_option(:query, schema: 'faspex:paths./packages.get.parameters')).to(be_nil)
        end

        it 'set_option still raises SchemaRequest immediately for options with a static schema' do
          opts = build_parser([])
          opts.declare(
            :data, description: 'Data', allowed: [Hash],
            schema: 'faspex:paths./packages.post.requestBody.content.application/json.schema'
          )
          expect do
            opts.set_option(:data, 'help')
          end.to(raise_error(SchemaRequest) do |e|
            expect(e.path).to(include('requestBody'))
          end)
        end
      end

      describe '#help_text' do
        it 'displays semantic placeholders based on option type and schema' do
          opts = build_parser([])
          opts.declare(:bool_opt, description: 'Boolean option', allowed: Option::Type::BOOLEAN)
          opts.declare(:enum_opt, description: 'Enum option', allowed: %i[alpha beta])
          opts.declare(:int_opt, description: 'Integer option', allowed: Option::Type::INTEGER)
          opts.declare(:float_opt, description: 'Float option', allowed: Option::Type::FLOAT)
          opts.declare(:object_opt, description: 'Object option', allowed: Hash)
          opts.declare(:list_opt, description: 'List option', allowed: Option::Type::STRING_ARRAY)
          opts.declare(:str_opt, description: 'String option')
          help = opts.help_text
          expect(help).to(include('--bool-opt=yes|no'))
          expect(help).to(include('--enum-opt=alpha|beta'))
          expect(help).to(include('--int-opt=INT'))
          expect(help).to(include('--float-opt=FLOAT'))
          expect(help).to(include('--object-opt=HASH'))
          expect(help).to(include('--list-opt=LIST'))
          expect(help).to(include('--str-opt=VALUE'))
        end

        it 'lists one line per key of an option with a schema, with placeholder and description' do
          opts = build_parser([])
          opts.declare(:log, description: 'Logging options', schema: Schema::Registry::LOG_OPTIONS)
          opts.declare(:lock, description: 'Lock', allowed: [Hash, String], shorthand: 'port', schema: Schema::Registry::LOCK_OPTIONS)
          opts.declare(:ui, description: 'User interface', allowed: [Hash, String], shorthand: 'mode', schema: Schema::Registry::UI_OPTIONS)
          lines = opts.help_text.lines.map { |line| line.rstrip.squeeze(' ') }
          expect(lines).to(include(' --log=HASH Logging options'))
          expect(lines).to(include(' --log.level=ENUM Minimum log level displayed'))
          expect(lines).to(include(' --log.type=stderr|stdout|syslog Log output destination'))
          expect(lines).to(include(' --log.secrets=yes|no Show passwords and secrets in logs'))
          expect(lines).to(include(' --lock.port=INT Local TCP port opened (`127.0.0.1`) while the command runs: a second instance cannot open it'))
          expect(lines).to(include(' --ui.command=LIST Command that opens a URL, instead of the system default'))
          # Title of the key, when its description starts with a list
          expect(lines).to(include(' --ui.mode=ENUM Where URLs are opened and secrets are entered, terminal or browser'))
          # Keys follow their option
          expect(lines.index(' --log.level=ENUM Minimum log level displayed')).to(eq(lines.index(' --log=HASH Logging options') + 1))
        end

        it 'lists no key with help_depth 0, nor of an option without schema' do
          opts = build_parser([])
          opts.declare(:log, description: 'Logging options', schema: Schema::Registry::LOG_OPTIONS, help_depth: 0)
          opts.declare(:query, description: 'Query', allowed: [Hash])
          help = opts.help_text
          expect(help).to(include('--log=HASH'))
          expect(help).not_to(include('--log.'))
          expect(help).not_to(include('--query.'))
        end

        it 'gives the keys with their allowed values or type, as the options' do
          opts = build_parser([])
          opts.declare(:lock, description: 'Lock', allowed: [Hash, String], shorthand: 'port', schema: Schema::Registry::LOCK_OPTIONS)
          opts.declare(:log, description: 'Logging options', schema: Schema::Registry::LOG_OPTIONS)
          keys = (opts.help_keys(:lock) + opts.help_keys(:log)).to_h { |key| [key[:name], key[:allowed]] }
          expect(keys).to(eq({
            '--lock.port'   => 'Integer',
            '--lock.file'   => nil,
            '--log.level'   => 'trace2|trace1|debug|info|warn|error|fatal|unknown',
            '--log.type'    => 'stderr|stdout|syslog',
            '--log.format'  => 'default|caller|standard',
            '--log.secrets' => 'yes|true|no|false'
          }))
        end

        it 'does not list deprecated options, which are still accepted' do
          opts = build_parser(['--old-opt=1'])
          opts.declare(:new_opt, description: 'New option')
          opts.declare(:old_opt, description: 'Old option', deprecation: {last: '4.27.0', message: 'use --new-opt'})
          help = opts.help_text
          expect(help).to(include('--new-opt'))
          expect(help).not_to(include('--old-opt'))
          expect(help).not_to(include('deprecated'))
          expect(opts.get_option(:old_opt)).to(eq('1'))
        end
      end

      describe '#with_interactive' do
        it 'prompts for missing mandatory options in the block only' do
          opts = build_parser([])
          opts.declare(:username, description: 'User name')
          allow(opts).to(receive(:prompt_user_input).and_return('john'))
          expect(opts.with_interactive { opts.get_option(:username, mandatory: true) }).to(eq('john'))
          expect(opts.ask_missing_mandatory).to(be(false))
        end

        it 'displays the prompt on stderr, not on stdout' do
          opts = build_parser([])
          opts.declare(:username, description: 'User name')
          saved = [$stdin, $stdout, $stderr]
          $stdin = StringIO.new("john\n")
          $stdout = StringIO.new
          $stderr = StringIO.new
          value = opts.with_interactive { opts.get_option(:username, mandatory: true) }
          out, err = $stdout.string, $stderr.string
          $stdin, $stdout, $stderr = saved
          expect(value).to(eq('john'))
          expect(out).to(be_empty)
          expect(err).to(include('username> '))
        ensure
          $stdin, $stdout, $stderr = saved
        end

        it 'restores the previous state when the block raises' do
          opts = build_parser([])
          expect { opts.with_interactive { raise 'boom' } }.to(raise_error('boom'))
          expect(opts.ask_missing_mandatory).to(be(false))
        end

        it 'keeps interactive input enabled by --interactive' do
          opts = build_parser([])
          opts.ask_missing_mandatory = true
          opts.with_interactive { nil }
          expect(opts.ask_missing_mandatory).to(be(true))
        end

        it 'does not change state when not enabled' do
          opts = build_parser([])
          expect(opts.with_interactive(enabled: false) { opts.ask_missing_mandatory }).to(be(false))
        end
      end

      # A secret of a preset (the server's configuration) must not be sent to a `url` that is not in the configuration, e.g. given on the command line by a client.
      describe 'credential and host from different sources (security)' do
        after { Security.instance.reset }

        # @param argv       [Array<String>] command line
        # @param preset     [Hash]          values applied with source `preset`
        # @param configured [Boolean]       `true`: values read from the configuration, as by `PresetManager#by_name`, else a preset given by the client
        # @return [Parser] parser with options `url` and `password` declared and parsed
        def build_with_secret(argv, preset, configured: true)
          opts = build_parser(argv)
          opts.declare(:url, description: 'URL')
          opts.declare(:password, description: 'Password')
          Security.instance.add_configured(preset) if configured
          opts.add_option_preset(preset, 'myserver')
          opts.parse_options!
          opts
        end

        it 'refuses at level high a preset secret with a command-line url' do
          Security.instance.options = {'level' => 'high'}
          opts = build_with_secret(['--url=https://elsewhere.example.com'], {'password' => '<PASSWORD>'})
          expect { opts.get_option(:password) }.to(raise_error(BadArgument, /secret of the configuration cannot be sent/))
        end

        it 'refuses at level high a secret of the configuration given on the command line with a command-line url' do
          Security.instance.options = {'level' => 'high'}
          Security.instance.add_configured('<PASSWORD>')
          opts = build_with_secret(['--url=https://elsewhere.example.com', '--password=<PASSWORD>'], {}, configured: false)
          expect { opts.get_option(:password) }.to(raise_error(BadArgument, /secret of the configuration cannot be sent/))
        end

        it 'allows at level high the secret of a preset given by the client' do
          Security.instance.options = {'level' => 'high'}
          opts = build_with_secret([], {'url' => 'https://elsewhere.example.com', 'password' => '<PASSWORD>'}, configured: false)
          expect { opts.get_option(:password) }.not_to(raise_error)
        end

        it 'allows the preset secret with the url of the same preset' do
          Security.instance.options = {'level' => 'high'}
          opts = build_with_secret([], {'url' => 'https://server.example.com', 'password' => '<PASSWORD>'})
          expect { opts.get_option(:password) }.not_to(raise_error)
        end

        it 'allows at level low (the command line default)' do
          opts = build_with_secret(['--url=https://elsewhere.example.com'], {'password' => '<PASSWORD>'})
          expect { opts.get_option(:password) }.not_to(raise_error)
        end
      end

      # The configuration is read-only for a client at levels `medium` and `high`: the values of a preset read from it are the ones of the operator
      describe 'option of level low in a preset (security)' do
        before { Security.instance.options = {'level' => 'high'} }
        after { Security.instance.reset }

        # @param argv       [Array<String>] command line
        # @param configured [Boolean]       see Parser#add_option_preset
        # @return [Parser] parser with option `insecure` (level `low`) set by a preset, and parsed
        def build_with_preset(argv, configured:)
          opts = build_parser(argv)
          opts.declare(:insecure, description: 'Insecure', allowed: Option::Type::BOOLEAN, security: :low)
          opts.add_option_preset({'insecure' => true}, 'test', configured: configured)
          opts.parse_options!
          opts
        end

        it 'accepts at level high the value of a preset read from the configuration' do
          expect(build_with_preset([], configured: true).get_option(:insecure)).to(be(true))
        end

        it 'refuses at level high the value of a preset given by the client' do
          expect { build_with_preset([], configured: false) }.to(raise_error(BadArgument, /option insecure: disabled by security level high/))
        end

        it 'refuses at level high the value of the command line, also over a preset read from the configuration' do
          expect { build_with_preset(['--insecure=no'], configured: true) }.to(raise_error(BadArgument, /option insecure: disabled by security level high/))
        end
      end
    end
  end
end
