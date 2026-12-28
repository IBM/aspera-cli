# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Cli::Formatter option handling — no server, no config file needed.

require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/cli/formatter'
require_relative '../lib/aspera/cli/result'
require 'securerandom'
require 'stringio'

module Aspera
  module Cli
    RSpec.describe(Formatter) do
      # @return [Formatter] formatter bound to a parser with the given command line and preset
      def build_formatter(argv, preset: nil)
        parser = Parser.new('test', argv)
        formatter = described_class.new
        formatter.declare_options(parser)
        parser.add_option_preset(preset, 'test') unless preset.nil?
        parser.parse_options!
        formatter
      end

      describe 'option out' do
        it 'dispatches sub-options to individual options' do
          formatter = build_formatter(['--out.format=json', '--out.level=error', '--out.flat=no'])
          expect(formatter.format_type).to(eq(:json))
          expect(formatter.flat_hash?).to(be(false))
          expect(formatter.instance_variable_get(:@options)[:display]).to(eq(:error))
        end

        it 'does not dispatch again unchanged sub-options' do
          # `--format` is not overridden by the previous `--out.format` when `--out.level` is added
          formatter = build_formatter(['--out.format=json', '--format=yaml', '--out.level=info'])
          expect(formatter.format_type).to(eq(:yaml))
        end

        it 'sets the default output level from the format' do
          expect(build_formatter([]).instance_variable_get(:@options)[:display]).to(eq(:info))
          expect(build_formatter(['--format=json']).instance_variable_get(:@options)[:display]).to(eq(:data))
        end

        it 'keeps an explicit output level, whatever the order of options' do
          [
            ['--out.level=error', '--format=json'],
            ['--format=json', '--out.level=error'],
            ['--out=@json:{"level":"error","format":"json"}']
          ].each do |argv|
            expect(build_formatter(argv).instance_variable_get(:@options)[:display]).to(eq(:error), argv.join(' '))
          end
        end

        it 'gives priority to command line over preset' do
          formatter = build_formatter(['--out.format=json'], preset: {out: {'format' => 'csv', 'flat' => false}})
          expect(formatter.format_type).to(eq(:json))
          expect(formatter.flat_hash?).to(be(false))
        end

        it 'does not override an individual option given on command line' do
          formatter = build_formatter(['--format=json'], preset: {out: {'format' => 'csv'}})
          expect(formatter.format_type).to(eq(:json))
        end

        it 'sets individual options with the priority of the source of `out`' do
          # Default preset of a plugin < preset
          parser = Parser.new('test', [])
          formatter = described_class.new
          formatter.declare_options(parser)
          parser.add_option_preset({out: {'format' => 'yaml'}}, 'plugin', override: false)
          parser.add_option_preset({format: 'csv'}, 'test')
          parser.parse_options!
          expect(formatter.format_type).to(eq(:csv))
          # Preset loaded after the command line is read (option `preset`) < command line
          formatter = build_formatter(['--format=json'])
          formatter.instance_variable_get(:@parser).tap do |p|
            p.add_option_preset({out: {'format' => 'csv', 'flat' => false}}, 'late')
            p.parse_options!
          end
          expect(formatter.format_type).to(eq(:json))
          expect(formatter.flat_hash?).to(be(false))
        end

        it 'uses the last value of the command line, also if it is the same as a previous one' do
          expect(build_formatter(['--out.format=json', '--format=yaml', '--out.format=json']).format_type).to(eq(:json))
        end

        it 'dispatches table pivot to multi_single' do
          expect(build_formatter(['--out.table.pivot=yes']).instance_variable_get(:@options)[:multi_single]).to(eq(:yes))
          expect(build_formatter(['--out.table.pivot=no']).instance_variable_get(:@options)[:multi_single]).to(eq(:no))
          expect(build_formatter(['--out.table.pivot=single']).instance_variable_get(:@options)[:multi_single]).to(eq(:single))
        end

        it 'rejects an unknown sub-option, with the schema of the option' do
          expect { build_formatter(['--out.foo=bar']) }.to(raise_error(BadArgument, %r{`/foo` is a disallowed additional property}))
        end

        it 'accepts a Ruby lambda for select' do
          expect(build_formatter(['--out.select=@ruby:->(i){true}']).instance_variable_get(:@options)[:select]).to(be_a(Proc))
        end
      end

      describe 'option out colors and utf8' do
        # Rainbow and Environment settings are global: restore them after each test
        around do |example|
          colors = Rainbow.enabled
          example.run
        ensure
          Rainbow.enabled = colors
          Environment.unicode = nil
        end

        it 'overrides colors detection' do
          Rainbow.enabled = false
          build_formatter(['--out.colors=yes'])
          expect(Rainbow.enabled).to(be(true))
          build_formatter(['--out.colors=no'])
          expect(Rainbow.enabled).to(be(false))
        end

        it 'restores detected colors when reset' do
          Rainbow.enabled = false
          build_formatter(['--out.colors=yes', '--out.colors=@none:'])
          expect(Rainbow.enabled).to(be(false))
        end

        it 'disables detected colors when results go to a file, unless forced' do
          Dir.mktmpdir do |dir|
            file = File.join(dir, 'result.txt')
            {
              ["--out.file=#{file}"]                     => false,
              ['--out.colors=yes', "--out.file=#{file}"] => true,
              ['--out.file=-']                           => true
            }.each do |argv, colors|
              Rainbow.enabled = true
              build_formatter(argv)
              expect(Rainbow.enabled).to(be(colors), argv.join(' '))
            ensure
              $stdout.close unless $stdout.equal?(STDOUT)
              $stdout = STDOUT
            end
          end
        end

        it 'overrides Unicode detection' do
          allow($stdout).to(receive(:tty?).and_return(false))
          expect(Environment.terminal_supports_unicode?).to(be(false))
          build_formatter(['--out.utf8=yes'])
          expect(Environment.terminal_supports_unicode?).to(be(true))
          expect(TerminalFormatter.tick(true)).to(include('✓'))
          build_formatter(['--out.utf8=no'])
          expect(Environment.terminal_supports_unicode?).to(be(false))
          build_formatter(['--out.utf8=@none:'])
          expect(Environment.terminal_supports_unicode?).to(be(false))
        end
      end

      describe 'structured formats' do
        # @return [String] standard output of the display of result
        def output_of(result, format)
          formatter = build_formatter(["--format=#{format}"])
          saved = $stdout
          $stdout = StringIO.new
          formatter.display_results(result)
          $stdout.string
        ensure
          $stdout = saved
        end

        {
          Result::Status.new('modified') => 'modified',
          Result::Empty.new              => [],
          Result::Nothing.new            => nil,
          Result::Null.new               => nil
        }.each do |result, expected|
          it "renders #{result.class.name.split('::').last} as valid JSON and YAML" do
            expect(JSON.parse(output_of(result, :json))).to(eq(expected))
            expect(YAML.safe_load(output_of(result, :yaml))).to(eq(expected))
          end

          it "renders #{result.class.name.split('::').last} as text" do
            expect(output_of(result, :text).chomp).to(eq(result.data.to_s))
          end
        end
      end

      describe 'declared secret value' do
        # @return [String] standard output of the display of result
        def output_of(result, *argv)
          formatter = build_formatter(argv)
          saved = $stdout
          $stdout = StringIO.new
          formatter.display_results(result)
          $stdout.string
        ensure
          $stdout = saved
        end

        # Values of secrets are generated, none in source
        let(:secret) { SecureRandom.alphanumeric(12) }
        let(:result) { Result::Text.new(secret) }

        before { Secret::Hider.instance.add_secret_values(secret) }

        it 'is hidden by default' do
          Environment.unicode = false
          expect(output_of(result).chomp).to(eq('***'))
        end

        it 'is shown with --show-secrets=yes' do
          expect(output_of(result, '--show-secrets=yes').chomp).to(eq(secret))
        end

        it 'is shown with --out.secrets=yes' do
          expect(output_of(result, '--out.secrets=yes').chomp).to(eq(secret))
        end

        it 'is not shown at security levels medium and high: the option is refused' do
          %w[medium high].each do |level|
            Security.instance.options = {'level' => level}
            expect { build_formatter(['--show-secrets=yes']) }.to(raise_error(BadArgument, /option show_secrets: disabled by security level #{level}/))
            expect { build_formatter(['--out.secrets=yes']) }.to(raise_error(BadArgument, /option out.secrets: disabled by security level #{level}/))
          ensure
            Security.instance.reset
          end
        end

        it 'is hidden with --out.level=data' do
          Environment.unicode = false
          expect(output_of(result, '--out.level=data').chomp).to(eq('***'))
        end

        it 'is hidden with --format=json' do
          Environment.unicode = false
          expect(output_of(result, '--format=json').chomp).to(eq('"***"'))
        end

        it 'is hidden inside a string, and in an object' do
          Environment.unicode = false
          expect(output_of(Result::Text.new("Bearer #{secret}")).chomp).to(eq('Bearer ***'))
          expect(output_of(Result::SingleObject.new({'info' => "x #{secret} y"}), '--format=json').chomp).to(eq('{"info":"x *** y"}'))
        end

        it 'is shown when not declared' do
          expect(output_of(Result::Text.new('RAW_VALUE')).chomp).to(eq('RAW_VALUE'))
        end
      end

      describe 'display of results' do
        # @return [String] standard output of the display of result
        def output_of(result, *argv)
          formatter = build_formatter(argv)
          saved = $stdout
          $stdout = StringIO.new
          formatter.display_results(result)
          $stdout.string
        ensure
          $stdout = saved
        end

        let(:object) { {'name' => 'a', 'none' => nil, 'tags' => %w[x y], 'sub' => {'list' => [{'v' => nil}], 'empty' => {}}} }
        let(:list) { [object, object.merge('name' => 'b')] }

        it 'does not modify the data, whatever the format and options' do
          original = Marshal.load(Marshal.dump(list))
          [%w[--format=table --out.flat=no], %w[--format=table], %w[--format=csv --out.flat=no], %w[--format=json]].each do |argv|
            output_of(Result::SingleObject.new(list.first), *argv, '--out.secrets=yes')
            output_of(Result::ObjectList.new(list), *argv, '--out.secrets=yes', '--out.select=@json:{"name":"a"}')
          end
          expect(list).to(eq(original))
        end

        it 'selects items' do
          output = output_of(Result::ObjectList.new(list), '--format=json', '--out.select=@json:{"name":"b"}')
          expect(output).to(include('"name":"b"'))
          expect(output).not_to(include('"name":"a"'))
        end

        it 'selects items whose value is a Symbol, with the String of the command line (e.g. column plugin of config plugins list)' do
          plugins = [{plugin: :aoc, source: 'builtin'}, {plugin: :slack, source: 'local'}]
          expect(JSON.parse(output_of(Result::ObjectList.new(plugins), '--format=json', '--out.select=@json:{"plugin":"slack"}'))).to(eq([{'plugin' => 'slack', 'source' => 'local'}]))
          expect(output_of(Result::ObjectList.new(plugins), '--format=csv', '--select.plugin=aoc', '--out.fields=source').split).to(eq(['builtin']))
          expect(JSON.parse(output_of(Result::ObjectList.new(plugins), '--format=json', '--out.select=@json:{"plugin":"none"}'))).to(eq([]))
        end

        it 'selects items on a dot-path key with all formats' do
          users = [{'name' => 'ann', 'dir' => {'type' => 'ad'}}, {'name' => 'bob', 'dir' => nil}, {'name' => 'cid'}]
          select = '--out.select=@json:{"dir.type":"ad"}'
          expect(JSON.parse(output_of(Result::ObjectList.new(users), '--format=json', select))).to(eq([users.first]))
          expect(YAML.safe_load(output_of(Result::ObjectList.new(users), '--format=yaml', select))).to(eq([users.first]))
          expect(output_of(Result::ObjectList.new(users), '--format=csv', select, '--out.fields=name').split).to(eq(['ann']))
          expect(JSON.parse(output_of(Result::ObjectList.new(users), '--format=json', '--out.select=@json:{"dir":{"type":"ad"}}'))).to(eq([users.first]))
        end

        it 'displays a null field as <null> in a table, with and without flattening' do
          Environment.unicode = false
          [[], %w[--out.flat=no]].each do |argv|
            single = output_of(Result::SingleObject.new({'ni' => nil, 'x' => 1}), *argv)
            expect(single).to(match(/ni\s*\|\s*<null>/), argv.join(' '))
            expect(single).to(match(/x\s*\|\s*1/), argv.join(' '))
            rows = output_of(Result::ObjectList.new([{'ni' => nil, 'x' => 1}, {'x' => 2}]), *argv).lines.grep(/\d/)
            expect(rows.first).to(include('<null>'), argv.join(' '))
            expect(rows.last).not_to(include('<null>'), argv.join(' '))
          end
        end

        describe 'option fields' do
          let(:abc) { {'a' => 1, 'b' => 2, 'c' => 3} }

          # @return [Array<String>] fields computed for a list of one item
          def fields_of(fields, default = nil)
            build_formatter(["--fields=#{fields}"]).compute_fields([abc], default)
          end

          it 'places a field named explicitly at its position, once' do
            expect(fields_of('b,DEF,-a')).to(eq(%w[b c]))
            expect(fields_of('DEF,b')).to(eq(%w[a c b]))
            expect(fields_of('b,ALL')).to(eq(%w[b a c]))
            expect(fields_of('a,b,a')).to(eq(%w[b a]))
            expect(fields_of('DEF,-b,b')).to(eq(%w[a c b]))
          end

          it 'expands DEF with the default fields of the result' do
            expect(fields_of('DEF,a', %w[c b])).to(eq(%w[c b a]))
            expect(fields_of('c,DEF', %w[c b])).to(eq(%w[c b]))
          end

          it 'applies to a single object with structured formats' do
            object = Result::SingleObject.new(abc)
            expect(JSON.parse(output_of(object, '--format=json', '--fields=c,a'))).to(eq({'c' => 3, 'a' => 1}))
            expect(JSON.parse(output_of(object, '--format=json', '--fields=a'))).to(eq(1))
            expect(YAML.safe_load(output_of(object, '--format=yaml', '--fields=DEF,-b'))).to(eq({'a' => 1, 'c' => 3}))
            expect(JSON.parse(output_of(object, '--format=json'))).to(eq(abc))
          end

          it 'takes all fields as DEF of a list with structured formats' do
            list = Result::ObjectList.new([abc], fields: %w[a])
            expect(JSON.parse(output_of(list, '--format=json', '--fields=b,DEF'))).to(eq([{'b' => 2, 'a' => 1, 'c' => 3}]))
            expect(JSON.parse(output_of(list, '--format=json', '--fields=DEF,-a'))).to(eq([{'b' => 2, 'c' => 3}]))
            expect(JSON.parse(output_of(list, '--format=json', '--fields=a'))).to(eq([1]))
          end

          it 'names a Symbol key by its String, with all formats (e.g. config plugins show)' do
            plugin = {plugin: :node, source: 'builtin', path: '/x'}
            object = Result::SingleObject.new(plugin)
            expect(JSON.parse(output_of(object, '--format=json', '--fields=source,plugin'))).to(eq({'source' => 'builtin', 'plugin' => 'node'}))
            expect(YAML.safe_load(output_of(object, '--format=yaml', '--fields=DEF,-path'), permitted_classes: [Symbol])).to(eq({'plugin' => :node, 'source' => 'builtin'}))
            expect(output_of(object, '--format=table', '--fields=source', '--out.flat=no').strip).to(eq('builtin'))
            list = Result::ObjectList.new([plugin])
            expect(JSON.parse(output_of(list, '--format=json', '--fields=source'))).to(eq(['builtin']))
            expect(output_of(list, '--format=csv', '--fields=source,plugin', '--out.flat=no').split).to(eq(['builtin,node']))
          end
        end

        it 'shows empty when select matches no item' do
          output = output_of(Result::ObjectList.new(list), '--format=table', '--out.select=@json:{"name":"z"}')
          expect(output).to(include('<empty>'))
          expect(output).not_to(include('name'))
        end
      end

      describe 'option out query' do
        let(:users) do
          [
            {'name' => 'alice', 'size' => 10, 'tags' => ['a']},
            {'name' => 'bob', 'size' => 2000, 'tags' => []},
            {'name' => 'carol', 'size' => 500, 'tags' => %w[a b]}
          ]
        end

        # @return [String] standard output of the display of result
        def output_of(result, *argv)
          formatter = build_formatter(argv)
          saved = $stdout
          $stdout = StringIO.new
          formatter.display_results(result)
          $stdout.string
        ensure
          $stdout = saved
        end

        it 'filters and reshapes a list of objects' do
          output = output_of(Result::ObjectList.new(users), '--format=json', '--out.query=[?size > `100`].{who: name, count: length(tags)}')
          expect(JSON.parse(output)).to(eq([{'who' => 'bob', 'count' => 0}, {'who' => 'carol', 'count' => 2}]))
        end

        it 'displays a list of values, one per line' do
          expect(output_of(Result::ObjectList.new(users), '--format=text', '--out.query=[].name')).to(eq("alice\nbob\ncarol\n"))
        end

        it 'displays a single value' do
          expect(output_of(Result::ObjectList.new(users), '--format=text', '--out.query=length(@)')).to(eq("3\n"))
          expect(output_of(Result::Empty.new, '--format=text', '--out.query=length(@)')).to(eq("0\n"))
        end

        it 'applies select and fields to the result of the expression' do
          output = output_of(Result::ObjectList.new(users), '--format=json', '--out.query=[?size > `100`]', '--select=@json:{"name":"bob"}', '--fields=name')
          expect(JSON.parse(output)).to(eq(['bob']))
        end

        it 'displays a list of lists only in a structured format' do
          expect(JSON.parse(output_of(Result::ObjectList.new(users), '--format=json', '--out.query=[].[name, size]'))).to(eq([['alice', 10], ['bob', 2000], ['carol', 500]]))
          expect { output_of(Result::ObjectList.new(users), '--format=table', '--out.query=[].[name, size]') }.to(raise_error(BadArgument, /multi-select hash/))
        end

        it 'leaves other results unchanged' do
          expect(output_of(Result::Status.new('complete'), '--format=text', '--out.query=length(@)')).to(eq("complete\n"))
        end

        it 'hides secrets before the expression renames their key' do
          hidden = SecureRandom.hex(8)
          output = output_of(Result::SingleObject.new({'password' => hidden}), '--format=table', '--out.query={p: password}')
          expect(output).not_to(include(hidden))
        end

        it 'rejects an invalid expression before the command is executed' do
          expect { build_formatter(['--out.query=[?']) }.to(raise_error(BadArgument, /JMESPath/))
        end

        it 'reports an error of evaluation as a bad argument' do
          expect { output_of(Result::ObjectList.new(users), '--out.query=length(size)') }.to(raise_error(BadArgument, /JMESPath/))
        end

        it 'calls a Ruby lambda with the data, and converts its result to JSON data' do
          output = output_of(Result::ObjectList.new(users), '--format=yaml', '--out.query=@ruby:->(u){{count: u.size, by_tags: u.group_by{|i|i["tags"].size}.transform_values(&:count)}}')
          expect(YAML.safe_load(output)).to(eq({'count' => 3, 'by_tags' => {'1' => 1, '0' => 1, '2' => 1}}))
        end

        it 'reports an error of a Ruby lambda as a bad argument' do
          expect { output_of(Result::ObjectList.new(users), '--out.query=@ruby:->(u){u.foo}') }.to(raise_error(BadArgument, /ruby lambda/))
        end
      end

      describe 'table width' do
        let(:result) { Result::ObjectList.new([{'name' => 'identifier', 'description' => 'word ' * 30}]) }

        # @return [Array<String>] lines of the table display of result
        def table_lines(argv)
          formatter = build_formatter(argv)
          saved = $stdout
          $stdout = StringIO.new
          formatter.display_results(result)
          $stdout.string.lines.map(&:chomp)
        ensure
          $stdout = saved
        end

        it 'fits in the terminal' do
          allow(Environment).to(receive(:terminal_columns).and_return(50))
          expect(table_lines([]).map(&:length).max).to(be_between(40, 50))
        end

        it 'fits in the width of option out.table' do
          expect(table_lines(['--out.table.width=60']).map(&:length).max).to(be_between(50, 60))
        end

        it 'does not fail when width is too small' do
          expect(table_lines(['--out.table.width=10']).map(&:length).max).to(be > 10)
        end
      end
    end
  end
end
