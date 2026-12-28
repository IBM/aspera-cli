# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::Command — the tool of the vault is a Ruby script.

require_relative '../../../lib/aspera/environment'
require_relative '../../../lib/aspera/secret/resolver'
require_relative '../../../lib/aspera/secret/store/command'
require 'json'
require 'rbconfig'
require 'securerandom'
require 'tmpdir'

RSpec.describe(Aspera::Secret::Store::Command) do
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(16) }
  let(:folder) { Dir.mktmpdir }
  let(:secret_file) { File.join(folder, 'secret').tap { |path| File.binwrite(path, secret) } }
  # Writes its arguments (JSON)
  let(:show_arguments) { 'require "json"; print JSON.generate(ARGV)' }

  after { FileUtils.rm_rf(folder) }

  # @param code [String] Ruby code of the tool
  # @return [Array<String>] Program and its first arguments
  def tool(code)
    path = File.join(folder, "tool_#{SecureRandom.hex(4)}.rb")
    File.write(path, code)
    [RbConfig.ruby, '--disable=gems', path]
  end

  # Tool that writes the generated secret, or a text made with it
  def secret_tool(expression = 'secret') = tool("secret = File.binread(#{secret_file.dump}); $stdout.binmode; print(#{expression})")

  def create(get, **params) = Aspera::Secret::Store::Factory.create({type: 'command', get: get, **params})

  def ref(path, field = nil) = Aspera::Secret.parse_reference(Aspera::Secret.reference_text(store: 's', path: path, field: field))

  def value(store, path = 'p', field = nil) = store.read_reference(ref(path, field))[:value]

  describe 'parameters' do
    it 'refuses invalid values' do
      {
        {}                                                 => /\Aget: expecting an array of strings/,
        {get: 'pass show {path}'}                          => /\Aget: expecting an array of strings/,
        {get: []}                                          => /\Aget: expecting an array of strings/,
        {get: ['pass', 1, '{path}']}                       => /\Aget: expecting an array of strings/,
        {get: ['', '{path}']}                              => /\Aget: expecting an array of strings/,
        {get: %w[pass show]}                               => 'get: {path} is required in the arguments',
        {get: ['{path}', '{path}']}                        => 'get: no placeholder in the program',
        {get: ['pass', '{path}', '{name}']}                => 'get: unknown placeholder: {name}, use: {path}, {field}',
        {get: ['pass', '--{field}={path}']}                => 'get: a placeholder cannot be the name of an option',
        {get: ['pass', '{path}'], format: 'xml'}           => 'format: unknown xml, use one of: text, line, json',
        {get: ['pass', '{path}', '{field}'], format: 'json'} => /\Aget: \{field\} cannot be used with format json/,
        {get: ['pass', '{path}'], timeout: 0}              => /\Atimeout: /,
        {get: ['pass', '{path}'], timeout: '5'}            => /\Atimeout: /,
        {get: ['pass', '{path}'], set: []}                 => 'unsupported keys: set'
      }.each do |params, message|
        expect { Aspera::Secret::Store::Factory.create({type: 'command', **params}) }.to(raise_error(Aspera::Secret::Error, message), params.to_s)
      end
    end

    it 'gives information without the arguments' do
      expect(create(['pass', 'show', '{path}']).info).to(eq({program: 'pass', format: 'text', timeout: 30}))
    end
  end

  describe 'arguments of the tool' do
    def arguments(template, path, field = nil) = JSON.parse(value(create(tool(show_arguments) + template), path, field))

    it 'replaces placeholders once, without shell' do
      expect(arguments(['--secret={path}', '{"a": 1}', '{path}/{path}'], 'a b;$(id)`id`&|"\'')).to(
        eq(['--secret=a b;$(id)`id`&|"\'', '{"a": 1}', 'a b;$(id)`id`&|"\'/a b;$(id)`id`&|"\''])
      )
      expect(arguments(['{path}', '{field}'], '{field}', '{path}')).to(eq(['{field}', '{path}']))
      expect(arguments(['{field}', '{path}'], 'é/ü')).to(eq(['password', 'é/ü']))
    end

    it 'refuses a value that would be an option, and accepts it after the name of an option' do
      ['-x', '--config=x', '–x', "\u2212x"].each do |path|
        expect { arguments(['{path}'], path) }.to(raise_error(Aspera::Secret::Error, /\Athe argument would be an option of /), path)
        expect(arguments(['--name={path}'], path)).to(eq(["--name=#{path}"]))
      end
      expect { arguments(['{path}', '{field}'], 'p', '-x') }.to(raise_error(Aspera::Secret::Error, /\Athe argument would be an option of /))
    end

    it 'refuses control characters, NUL, and invalid UTF-8, before the execution of the tool' do
      store = create(tool(show_arguments) + ['{path}', '{field}'])
      expect(Aspera::Environment).not_to(receive(:secure_execute))
      ["a\nb", "a\0b", "a\eb", "a\u0085b"].each do |text|
        expect { value(store, text) }.to(raise_error(Aspera::Secret::Error, 'path: control characters are refused'))
        expect { value(store, 'p', text) }.to(raise_error(Aspera::Secret::Error, 'field: control characters are refused'))
        expect { store.check_reference(ref(text)) }.to(raise_error(Aspera::Secret::Error, 'path: control characters are refused'))
      end
      expect { store.read_reference(Aspera::Secret.parse_reference('secret://s/%ff')) }.to(raise_error(Aspera::Secret::Error, 'path: not valid UTF-8'))
      expect { store.get(label: '') }.to(raise_error(Aspera::Secret::Error, 'path: empty'))
    end

    it 'refuses options in references' do
      store = create(tool(show_arguments) + ['{path}'])
      expect { store.check_reference(Aspera::Secret.parse_reference('secret://s/p?version=1')) }.to(raise_error(Aspera::Secret::Error, 'unsupported options: version'))
    end
  end

  describe 'format' do
    it 'text: whole output without the last end of line only' do
      expect(value(create(secret_tool('secret + "\n"') + ['{path}']))).to(eq(secret))
      expect(value(create(secret_tool('secret + "\r\n"') + ['{path}']))).to(eq(secret))
      expect(value(create(secret_tool('" a\n" + secret + "\n\n"') + ['{path}']))).to(eq(" a\n#{secret}\n"))
    end

    it 'line: first line' do
      expect(value(create(secret_tool('secret + "\r\nlogin: me\n"') + ['{path}'], format: 'line'))).to(eq(secret))
      expect { value(create(secret_tool('"\n" + secret') + ['{path}'], format: 'line')) }.to(raise_error(Aspera::Secret::Error, /: the value is empty\z/))
    end

    it 'text and line: only field password when the tool does not get the field' do
      store = create(secret_tool + ['{path}'])
      expect(value(store, 'p', 'password')).to(eq(secret))
      expect(store.get_field(label: 'p', field: 'password')).to(eq(secret))
      expect(store.read_fields(ref('p'))[:fields]).to(eq(['password']))
      expect(store.get(label: 'p')).to(eq({label: 'p', password: secret}))
      expect { value(store, 'p', 'username') }.to(raise_error(Aspera::Secret::NotFound, 'no field: username, only password'))
      expect { store.get_field(label: 'p', field: 'username') }.to(raise_error(Aspera::Secret::NotFound))
    end

    it 'gives the field to the tool' do
      store = create(tool(show_arguments) + ['{path}', '{field}'])
      expect(store.get_field(label: 'p', field: 'username')).to(eq('["p","username"]'))
      expect(value(store)).to(eq('["p","password"]'))
      expect { store.read_fields(ref('p')) }.to(raise_error(Aspera::Secret::Error, /names are not known/))
    end

    it 'json: field of the object' do
      code = "require 'json'; print(JSON.generate({password: File.binread(#{secret_file.dump}), port: 22, none: '', login: {}}))"
      store = create(tool(code) + ['{path}'], format: 'json')
      expect(value(store)).to(eq(secret))
      expect(value(store, 'p', 'port')).to(eq('22'))
      expect(store.get_field(label: 'p', field: 'password')).to(eq(secret))
      expect(store.get(label: 'p')).to(include(label: 'p', password: secret))
      expect(store.read_fields(ref('p'))[:fields]).to(eq(%w[password port]))
      expect { value(store, 'p', 'other') }.to(raise_error(Aspera::Secret::NotFound, 'no field: other'))
      expect { value(store, 'p', 'none') }.to(raise_error(Aspera::Secret::Error, 'field none is empty'))
      expect { value(store, 'p', 'login') }.to(raise_error(Aspera::Secret::Error, 'field login is not a string'))
    end

    it 'json: refuses another output, without it in the error nor in its cause' do
      expect { value(create(secret_tool + ['{path}'], format: 'json')) }.to(raise_error(Aspera::Secret::Error, /: the output is not JSON\z/) { |e| expect(e.cause).to(be_nil) })
      expect { value(create(tool('print "[1]"') + ['{path}'], format: 'json')) }.to(raise_error(Aspera::Secret::Error, /: the output is not a JSON object\z/))
    end

    it 'refuses an output that is not UTF-8' do
      expect { value(create(tool('$stdout.binmode; print "\xff\xfe".b') + ['{path}'])) }.to(raise_error(Aspera::Secret::Error, /: the output is not UTF-8 text\z/))
    end
  end

  describe 'failure' do
    it 'gives the status and the beginning of stderr on one line, never stdout' do
      store = create(secret_tool('secret); $stderr.print("not\nlogged in\e " + "x" * 1000); exit(3') + ['{path}'])
      expect { value(store) }.to(raise_error(Aspera::Secret::Error, / failed: exit status 3: not logged in x+\.\.\.\z/) do |e|
        expect(e.message).not_to(include(secret))
        expect(e.message.length).to(be < 400)
      end)
    end

    it 'hides known secrets in stderr' do
      Aspera::Secret::Hider.instance.add_secret_values(secret)
      store = create(secret_tool('""); $stderr.print("bad token " + secret); exit(1') + ['{path}'])
      expect { value(store) }.to(raise_error(Aspera::Secret::Error, /bad token/) { |e| expect(e.message).not_to(include(secret)) })
    end

    it 'does not write the output in the logs' do
      lines = []
      allow(Aspera::Log.log).to(receive(:add).and_wrap_original { |_, *args, &block| lines << [*args, block&.call].join(' ') })
      expect(value(create(secret_tool + ['{path}']))).to(eq(secret))
      expect(lines.join).not_to(include(secret))
    end

    it 'refuses an empty output' do
      expect { value(create(tool('') + ['{path}'])) }.to(raise_error(Aspera::Secret::Error, /: no output\z/))
      expect { value(create(tool('puts') + ['{path}'])) }.to(raise_error(Aspera::Secret::Error, /: the value is empty\z/))
    end

    it 'tells that the program is not found' do
      name = "none_#{SecureRandom.hex(4)}"
      expect { value(create([name, '{path}'])) }.to(raise_error(Aspera::Secret::Error, "program not found: #{name}"))
    end

    it 'gives an empty standard input' do
      expect(value(create(tool('print $stdin.read.inspect') + ['{path}']))).to(eq('""'))
    end

    it 'stops the tool, and the processes that it started, after the maximum time' do
      pids = File.join(folder, 'pids')
      child = tool("File.write(#{pids.dump}, Process.pid.to_s); sleep(60)")
      store = create(tool("system(*#{child.inspect}); sleep(60)") + ['{path}'], timeout: 3)
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { value(store) }.to(raise_error(Aspera::Secret::Error, /: stopped, not finished in 3 seconds\z/))
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - start).to(be < 20)
      pid = Integer(File.read(pids))
      # The child is adopted, then removed, by the system
      alive = 50.times.all? do
        Process.kill(0, pid)
        sleep(0.1)
      rescue Errno::ESRCH, Errno::EPERM, Errno::EINVAL
        false
      end
      expect(alive).to(be(false))
    end
  end

  describe 'read only' do
    it 'refuses other operations' do
      store = create(['pass', '{path}'])
      expect(store.read_only?).to(be(true))
      [-> { store.all }, -> { store.ids }, -> { store.list_folder('') }, -> { store.set({label: 'p'}) }, -> { store.delete(label: 'p') }].each do |operation|
        expect(&operation).to(raise_error(Aspera::Secret::Error, /\Atype command: read only, /))
      end
      expect { store.write_reference(ref('p'), {}) }.to(raise_error(Aspera::Secret::Error, /writing not supported/))
    end
  end

  it 'is read by the resolver, with the reference in errors' do
    resolver = Aspera::Secret::Resolver.new({'stores' => {'s' => {'type' => 'command', 'get' => secret_tool + ['{path}']}}})
    expect(resolver.resolve('secret://s/a/b#password')).to(eq(secret))
    expect(resolver.metadata('secret://s/a/b')).to(eq({store: 's', version: nil, updated_time: nil}))
    expect { resolver.resolve('secret://s/-a') }.to(raise_error(Aspera::Secret::Error, %r{\Asecret reference secret://s/-a: the argument would be an option}))
    expect { resolver.list('s') }.to(raise_error(Aspera::Secret::Error, /\Asecret store s: type command: read only/))
  end

  # The program is found in `PATH`, and its extension tells if `cmd.exe` interprets the arguments: checked on all systems
  describe 'on Windows' do
    let(:unsafe) { ['a&b', 'a|b', 'a"b', 'a%PATH%', 'a^b', 'a!b', 'a<b', 'a>b', 'a(b', 'a)b', 'a;b', 'a,b', 'a=b', "a'b", 'é'] }

    before do
      allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_WINDOWS))
      %w[native.exe script.cmd both.cmd both.exe other.ps1].each { |name| File.write(File.join(folder, name), '') }
      stub_const('ENV', ENV.to_h.merge('PATH' => ['', '"/none"', folder].join(File::PATH_SEPARATOR)))
    end

    def command_line(program, path) = create([program, '--name={path}']).send(:command_line, path, 'password')

    it 'refuses the characters that cmd.exe or a batch file interprets' do
      ['script', 'script.cmd', File.join(folder, 'script')].each do |program|
        unsafe.each do |path|
          expect { command_line(program, path) }.to(raise_error(Aspera::Secret::Error, /\Apath: characters refused, as script\S* is a batch file on Windows: /), "#{program} #{path}")
        end
        expect(command_line(program, 'team/my app-1.x\y@z').last).to(eq('--name=team/my app-1.x\y@z'))
      end
    end

    it 'gives the full path of the program, .exe first, and accepts these characters for a native program' do
      expect(command_line('script', 'p').first).to(eq(File.join(File.expand_path(folder), 'script.cmd')))
      expect(command_line('both', 'p').first).to(eq(File.join(File.expand_path(folder), 'both.exe')))
      unsafe.each { |path| expect(command_line('native', path)).to(eq([File.join(File.expand_path(folder), 'native.exe'), "--name=#{path}"])) }
    end

    it 'refuses an argument that Ruby would not protect: with a space or a quote, and a final \\' do
      %w[script native].product(['a b\\', 'a b\\\\']).each do |program, path|
        expect { command_line(program, path) }.to(raise_error(Aspera::Secret::Error, /\Athe argument cannot have a space or a quote, and end with/), "#{program} #{path}")
      end
      expect { command_line('native', 'a"b\\') }.to(raise_error(Aspera::Secret::Error, /\Athe argument cannot/))
      %w[script native].each { |program| expect(command_line(program, 'a\\b\\').last).to(eq('--name=a\\b\\')) }
    end

    it 'does not find another type of program, nor a program of the current folder' do
      expect { command_line('other', 'p') }.to(raise_error(Aspera::Secret::Error, 'program not found: other'))
      ENV['PATH'] = File.join(folder, 'none')
      Dir.chdir(folder) { expect { command_line('script', 'p') }.to(raise_error(Aspera::Secret::Error, 'program not found: script')) }
    end
  end

  describe 'batch file', skip: Gem.win_platform? ? false : 'only on Windows' do
    it 'gets the arguments unchanged, also with a space in the path of the program and in a value' do
      Dir.mkdir(File.join(folder, 'my tools'))
      script = File.join(folder, 'my tools', 'tool.cmd')
      File.write(script, "@echo off\r\n\"#{RbConfig.ruby.tr('/', '\\')}\" --disable=gems \"#{tool(show_arguments).last.tr('/', '\\')}\" %*\r\n")
      store = create([script, 'get', '--name={path}', '{path}'])
      ['a/b', 'my app/key-1', 'a\\b', 'app\\'].each { |path| expect(JSON.parse(value(store, path))).to(eq(['get', "--name=#{path}", path])) }
      expect { value(store, 'a&calc') }.to(raise_error(Aspera::Secret::Error, /batch file on Windows: &\z/))
    end
  end
end
