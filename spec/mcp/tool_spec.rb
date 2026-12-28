# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Stub MCP::Tool and MCP::Tool::Response before loading mcp/tool.rb so that
# the file can be required even when the optional 'mcp' gem is not installed.
module MCP
  class Tool
    # DSL class methods used at class-body evaluation time in Mcp::Tool
    class << self
      def tool_name(_name); end unless method_defined?(:tool_name) || respond_to?(:tool_name)
      def description(_text); end unless method_defined?(:description) || respond_to?(:description)
      def input_schema(**_kwargs); end unless method_defined?(:input_schema) || respond_to?(:input_schema)
    end

    unless defined?(MCP::Tool::Response)
      class Response
        attr_reader :content, :structured_content

        def initialize(content, structured_content: nil, error: false)
          @content            = content
          @structured_content = structured_content
          @error              = error
        end

        def error?
          @error
        end
      end
    end
  end

  class Server
    unless defined?(MCP::Server::InputRequiredResult)
      class InputRequiredResult
        attr_reader :input_requests, :request_state

        def initialize(input_requests: nil, request_state: nil)
          @input_requests = input_requests
          @request_state  = request_state
        end
      end
    end
  end
end

require_relative '../../lib/aspera/cli/mcp/tool'
require_relative '../../lib/aspera/cli/result'
require_relative '../../lib/aspera/cli/process_settings'
require_relative '../process_settings_rows'
require 'securerandom'
require 'tmpdir'
require 'uri'

RSpec.describe(Aspera::Cli::Mcp::Tool) do
  # Options of the command line for the output of the command; individual examples may re-define this
  let(:output_options) { [] }

  # Formatter of the command line, with these options
  let(:formatter_stub) do
    parser = Aspera::Cli::Parser.new('test', output_options)
    Aspera::Cli::Formatter.new.tap do |formatter|
      formatter.declare_options(parser)
      parser.parse_options!
    end
  end

  let(:context_stub) { instance_double(Aspera::Cli::Context, formatter: formatter_stub) }

  # @return [Boolean] `true` if another thread can execute a command: the lock of the commands is free. The thread of the main one would not tell: the lock is reentrant
  def lock_free?
    !Thread.new { described_class.execute(%w[config echo x]) }.join(5).nil?
  end

  # Helper: stub Runner so Mcp::Tool.call never spawns a real CLI execution.
  # @param result [Aspera::Cli::Result] the result to return from run_with_result
  def call_with_result(result)
    runner = instance_double(Aspera::Cli::Runner, run_with_result: result, context: context_stub, unused_errors: [])
    allow(Aspera::Cli::Runner).to(receive(:new).and_return(runner))
    described_class.call(args: %w[config gem version])
  end

  before { described_class.max_text_bytes = nil } # reset between examples

  # -----------------------------------------------------------------------
  # Main folder of the server
  # -----------------------------------------------------------------------
  describe 'main folder of the server' do
    after do
      described_class.main_folder = nil
      described_class.config_file = nil
      described_class.vault = nil
      described_class.vault_password = nil
    end

    it 'is given to the runner of each call' do
      described_class.main_folder = '/server/home'
      described_class.config_file = '/server/home/config.yaml'
      described_class.vault = {'default' => 'f'}
      described_class.vault_password = '<PASSWORD>'
      runner = instance_double(Aspera::Cli::Runner, run_with_result: Aspera::Cli::Result::Nothing.new, context: context_stub, unused_errors: [])
      allow(Aspera::Cli::Runner).to(receive(:new).and_return(runner))
      described_class.call(args: %w[config gem version])
      expect(Aspera::Cli::Runner).to(have_received(:new).with(array_including('config', 'gem', 'version'), main_folder: '/server/home', config_file: '/server/home/config.yaml', vault: {'default' => 'f'}, vault_password: '<PASSWORD>'))
    end

    it 'gives the configuration file of the server to the commands, and a value of the client is refused' do
      Dir.mktmpdir do |server_home|
        Dir.mktmpdir do |client_home|
          server_file = File.join(server_home, 'config.yaml')
          client_file = File.join(client_home, 'config.yaml')
          File.write(server_file, {'config' => {'version' => Aspera::Cli::VERSION}, 'p1' => {'username' => 'val'}}.to_yaml)
          Aspera::Cli::Security.instance.reset
          Aspera::Cli::Security.instance.lock('spec', default: :high)
          described_class.main_folder = server_home
          described_class.config_file = server_file
          resp = described_class.call(args: %w[config preset get p1 username])
          expect(resp.error?).to(be(false))
          expect(resp.content.first[:text]).to(eq('val'))
          resp = described_class.call(args: ['config', 'preset', 'get', 'p1', 'username', "--config-file=#{client_file}"])
          expect(resp.error?).to(be(true))
          expect(resp.content.first[:text]).to(include('option config_file: disabled by security level high'))
          expect(File.exist?(client_file)).to(be(false))
          # The configuration of the server is read-only for the client
          resp = described_class.call(args: %w[config preset set p1 username other])
          expect(resp.error?).to(be(true))
          expect(resp.content.first[:text]).to(include('command preset set: disabled by security level high'))
          expect(Aspera::Yaml.safe_load(File.read(server_file))['p1']).to(eq({'username' => 'val'}))
        ensure
          Aspera::Cli::Security.instance.reset
        end
      end
    end

    it 'resolves @vault: with the vault of the server, and a vault of the client is refused' do
      Dir.mktmpdir do |server_home|
        Dir.mktmpdir do |client_home|
          pw = SecureRandom.hex(8)
          vault = {'default' => 'f', 'stores' => {'f' => {'type' => 'file', 'file' => File.join(server_home, 'v.vault')}}}
          client_vault = {'default' => 'f', 'stores' => {'f' => {'type' => 'file', 'file' => File.join(client_home, 'v.vault')}}}
          # The server creates its vault, at level low
          Aspera::Cli::Security.instance.reset
          described_class.main_folder = server_home
          described_class.vault = vault
          described_class.vault_password = pw
          resp = described_class.call(args: ['config', 'vault', 'create', '@json:{"label":"lbl","password":"<SECRET>"}'])
          expect(resp.error?).to(be(false))
          Aspera::Cli::Security.instance.lock('spec', default: :high)
          resp = described_class.call(args: %w[config vault show lbl])
          expect(resp.error?).to(be(false))
          expect(resp.content.first[:text]).to(include('"label":"lbl"'))
          resp = described_class.call(args: ['config', 'vault', 'create', '@json:{"label":"x","password":"<SECRET>"}', "--vault=@json:#{client_vault.to_json}", "--vault-password=#{pw}"])
          expect(resp.error?).to(be(true))
          expect(resp.content.first[:text]).to(include('option vault: disabled by security level high'))
          resp = described_class.call(args: %w[config vault show lbl --vault-password=<PASSWORD>])
          expect(resp.error?).to(be(true))
          expect(resp.content.first[:text]).to(include('option vault_password', 'disabled by security level high'))
          expect(Dir.children(client_home)).to(be_empty)
        ensure
          Aspera::Cli::Security.instance.reset
        end
      end
    end

    it 'keeps the vault of the server when the client gives a vault in a preset (option preset)' do
      Dir.mktmpdir do |server_home|
        Dir.mktmpdir do |client_home|
          pw = SecureRandom.hex(8)
          client_file = File.join(client_home, 'x.vault')
          # Store of the server without file: vault.bin in its main folder
          described_class.main_folder = server_home
          described_class.vault = {'default' => 'f', 'stores' => {'f' => {'type' => 'file'}}}
          described_class.vault_password = pw
          # The server creates its vault, at level low
          Aspera::Cli::Security.instance.reset
          resp = described_class.call(args: ['config', 'vault', 'create', '@json:{"label":"a","password":"<SECRET>"}'])
          expect(resp.error?).to(be(false))
          expect(File.exist?(File.join(server_home, 'vault.bin'))).to(be(true))
          Aspera::Cli::Security.instance.lock('spec', default: :high)
          client_vault = {'stores' => {'f' => {'file' => client_file, 'password' => SecureRandom.hex(8)}}}
          resp = described_class.call(args: ['config', 'vault', 'show', 'a', '-P', "@json:#{{'vault' => client_vault}.to_json}"])
          expect(resp.error?).to(be(false))
          expect(resp.content.first[:text]).to(include('"label":"a"'))
          expect(File.exist?(client_file)).to(be(false))
        ensure
          Aspera::Cli::Security.instance.reset
        end
      end
    end

    it 'uses the vault of the server given by a preset of its configuration file' do
      Dir.mktmpdir do |server_home|
        pw = SecureRandom.hex(8)
        vault = {'default' => 'f', 'stores' => {'f' => {'type' => 'file'}}}
        config_file = File.join(server_home, 'config.yaml')
        # The server owner writes the preset at level low, and sets it as global default
        Aspera::Cli::Security.instance.reset
        described_class.main_folder = server_home
        described_class.config_file = config_file
        expect(described_class.call(args: ['config', 'preset', 'update', 'cfg', "--vault=@json:#{vault.to_json}", "--vault-password=#{pw}"]).error?).to(be(false))
        expect(described_class.call(args: %w[config preset set default config cfg]).error?).to(be(false))
        expect(described_class.call(args: ['config', 'vault', 'create', '@json:{"label":"lbl","password":"<SECRET>"}']).error?).to(be(false))
        # The server read its vault from the preset at startup (level low), and gives it to the calls: the preset is read again by each call at level high
        described_class.vault = vault
        described_class.vault_password = pw
        Aspera::Cli::Security.instance.lock('spec', default: :high)
        resp = described_class.call(args: %w[config vault show lbl])
        expect(resp.error?).to(be(false))
        expect(resp.content.first[:text]).to(include('"label":"lbl"'))
      ensure
        Aspera::Cli::Security.instance.reset
      end
    end

    it 'is the home of the command, at security level high, and a value of the client is refused' do
      Dir.mktmpdir do |server_home|
        Dir.mktmpdir do |client_home|
          Aspera::Cli::Security.instance.reset
          Aspera::Cli::Security.instance.lock('spec', default: :high)
          described_class.main_folder = server_home
          resp = described_class.call(args: %w[config folder])
          expect(resp.error?).to(be(false))
          expect(resp.content.first[:text]).to(include(File.realpath(server_home)).or(include(server_home)))
          resp = described_class.call(args: ['config', 'folder', "--home=#{client_home}"])
          expect(resp.error?).to(be(true))
          expect(resp.content.first[:text]).to(include('option home: disabled by security level high'))
        ensure
          Aspera::Cli::Security.instance.reset
        end
      end
    end

    it 'refuses an unknown option before the command, which is not executed' do
      Dir.mktmpdir do |server_home|
        server_file = File.join(server_home, 'config.yaml')
        File.write(server_file, {'config' => {'version' => Aspera::Cli::VERSION}, 'p1' => {'key' => 'val'}}.to_yaml)
        Aspera::Cli::Security.instance.reset
        described_class.main_folder = server_home
        described_class.config_file = server_file
        resp = described_class.call(args: %w[config preset set p1 key other --foo-bar=1])
        expect(resp.error?).to(be(true))
        expect(resp.content.first[:text]).to(eq('Aspera::Cli::UnknownOptions: unprocessed options: ["--foo-bar=1"]'))
        expect(Aspera::Yaml.safe_load(File.read(server_file))['p1']).to(eq({'key' => 'val'}))
        expect(described_class.call(args: %w[config preset set p1 key other]).error?).to(be(false))
        expect(Aspera::Yaml.safe_load(File.read(server_file))['p1']).to(eq({'key' => 'other'}))
      end
    end
  end

  # -----------------------------------------------------------------------
  # Result::Nothing / Result::Empty  →  empty text content, no structured
  # -----------------------------------------------------------------------
  describe 'Result::Nothing' do
    it 'returns a single empty text content block' do
      resp = call_with_result(Aspera::Cli::Result::Nothing.new)
      expect(resp.content).to(eq([{type: 'text', text: ''}]))
      expect(resp.structured_content).to(be_nil)
    end
  end

  describe 'Result::Poll' do
    it 'refuses option poll: the command would display its results' do
      resp = call_with_result(Aspera::Cli::Result::Poll.new({'max' => 2}))
      expect(resp.error?).to(be(true))
      expect(resp.content.first[:text]).to(include('Option poll: not available in MCP server mode'))
    end
  end

  describe 'Result::Empty' do
    it 'returns a single empty text content block' do
      resp = call_with_result(Aspera::Cli::Result::Empty.new)
      expect(resp.content).to(eq([{type: 'text', text: ''}]))
    end
  end

  # -----------------------------------------------------------------------
  # Result::SingleObject  →  JSON object, also in structuredContent
  # -----------------------------------------------------------------------
  describe 'Result::SingleObject' do
    it 'returns JSON text and the object as structuredContent' do
      data = {'key' => 'value'}
      resp = call_with_result(Aspera::Cli::Result::SingleObject.new(data))
      expect(resp.content.size).to(eq(1))
      expect(JSON.parse(resp.content.first[:text])).to(eq(data))
      expect(resp.structured_content).to(eq(data))
    end

    it 'hides secrets in both text and structuredContent' do
      secret = SecureRandom.alphanumeric(12)
      data = {'username' => 'john', 'password' => secret} # HashiCorpIgnore
      resp = call_with_result(Aspera::Cli::Result::SingleObject.new(data))
      expect(resp.content.first[:text]).not_to(include(secret))
      expect(resp.structured_content['password']).not_to(eq(secret))
      expect(resp.structured_content['username']).to(eq('john'))
    end

    it 'hides a declared secret used as key name, in both text and structuredContent' do
      secret = SecureRandom.alphanumeric(12)
      Aspera::Secret::Hider.instance.add_secret_values(secret)
      resp = call_with_result(Aspera::Cli::Result::SingleObject.new({secret => 'value'}))
      expect(resp.content.first[:text]).not_to(include(secret))
      expect(resp.structured_content.keys.join).not_to(include(secret))
      expect(resp.structured_content.values).to(eq(['value']))
    end
  end

  # -----------------------------------------------------------------------
  # Result::ObjectList — short list (no truncation)
  # -----------------------------------------------------------------------
  describe 'Result::ObjectList below limit' do
    it 'returns one content block with all items, wrapped in structuredContent' do
      data = [{'a' => 1}, {'a' => 2}]
      described_class.max_text_bytes = 10_000
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      expect(resp.content.size).to(eq(1))
      expect(JSON.parse(resp.content.first[:text])).to(eq(data))
      expect(resp.structured_content).to(eq({items: data}))
    end
  end

  # -----------------------------------------------------------------------
  # Result::ObjectList — truncation by byte size
  # -----------------------------------------------------------------------
  describe 'Result::ObjectList above byte limit' do
    # Each item serializes to ~10 bytes: {"n":1} = 7 bytes + separator.
    # Setting max_text_bytes to 20 fits at most 2 items.
    let(:data) { [{'n' => 1}, {'n' => 2}, {'n' => 3}, {'n' => 4}] }
    before { described_class.max_text_bytes = 20 }

    it 'returns two content blocks' do
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      expect(resp.content.size).to(eq(2))
    end

    it 'first block contains only the items that fit within the byte limit' do
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      parsed = JSON.parse(resp.content.first[:text])
      expect(parsed.size).to(be < data.size)
      expect(JSON.generate(parsed).bytesize).to(be <= 20)
    end

    it 'second block is a WARNING mentioning the counts' do
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      warning = resp.content.last[:text]
      expect(warning).to(match(/WARNING/))
      expect(warning).to(include('of 4'))
    end

    it 'structuredContent contains all items' do
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      expect(resp.structured_content[:items].size).to(eq(4))
    end
  end

  # -----------------------------------------------------------------------
  # --select filter applied before truncation
  # -----------------------------------------------------------------------
  describe '--select filter applied before byte truncation' do
    let(:data) { [{'n' => 1, 'keep' => true}, {'n' => 2, 'keep' => false}, {'n' => 3, 'keep' => true}] }

    let(:output_options) { ['--out.select=@json:{"keep":true}'] }

    it 'only matching items appear in text content' do
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      parsed = JSON.parse(resp.content.first[:text])
      expect(parsed.all? { |i| i['keep'] }).to(be(true))
      expect(parsed.size).to(eq(2))
    end

    it 'structuredContent also contains only the filtered items' do
      resp = call_with_result(Aspera::Cli::Result::ObjectList.new(data))
      expect(resp.structured_content[:items].size).to(eq(2))
      expect(resp.structured_content[:items].all? { |i| i['keep'] }).to(be(true))
    end
  end

  # -----------------------------------------------------------------------
  # --out.query (JMESPath) applied as on the command line
  # -----------------------------------------------------------------------
  describe '--out.query' do
    let(:output_options) { ['--out.query={s: status}'] }

    it 'returns the value of the query in text and structuredContent' do
      resp = call_with_result(Aspera::Cli::Result::SingleObject.new({'id' => '3910', 'status' => 'completed'}))
      expect(resp.structured_content).to(eq({'s' => 'completed'}))
      expect(JSON.parse(resp.content.first[:text])).to(eq({'s' => 'completed'}))
    end
  end

  # -----------------------------------------------------------------------
  # --out.fields applied as on the command line with format json
  # -----------------------------------------------------------------------
  describe '--out.fields' do
    let(:list) { [{'id' => 1, 'name' => 'a', 'keep' => true}, {'id' => 2, 'name' => 'b', 'keep' => false}] }
    let(:object) { {'id' => 1, 'name' => 'a', 'size' => 5, 'sub' => {'x' => 1}} }

    # @return [Array(Object, Hash)] JSON of the text, and structuredContent
    def output(result)
      resp = call_with_result(result)
      expect(resp.error?).to(be_falsey, resp.content.inspect)
      [JSON.parse(resp.content.first[:text]), resp.structured_content]
    end

    context 'with several fields' do
      let(:output_options) { ['--out.fields=id,name'] }

      it 'selects the fields of each item of a list, and of a single object' do
        expected = [{'id' => 1, 'name' => 'a'}, {'id' => 2, 'name' => 'b'}]
        expect(output(Aspera::Cli::Result::ObjectList.new(list))).to(eq([expected, {items: expected}]))
        expect(output(Aspera::Cli::Result::SingleObject.new(object))).to(eq([expected.first, expected.first]))
      end
    end

    context 'with fields removed, and a selection on another field' do
      let(:output_options) { ['--out.fields=DEF,-keep', '--out.select=@json:{"keep":true}'] }

      it 'selects the items before the fields' do
        expect(output(Aspera::Cli::Result::ObjectList.new(list)).last).to(eq({items: [{'id' => 1, 'name' => 'a'}]}))
      end
    end

    context 'with a single field' do
      let(:output_options) { ['--out.fields=name'] }

      it 'gives the list of the values, or the value' do
        expect(output(Aspera::Cli::Result::ObjectList.new(list))).to(eq([%w[a b], {items: %w[a b]}]))
        resp = call_with_result(Aspera::Cli::Result::SingleObject.new(object))
        expect(resp.content).to(eq([{type: 'text', text: 'a'}]))
      end

      it 'does not give a secret' do
        secret = SecureRandom.alphanumeric(12)
        Aspera::Secret::Hider.instance.add_secret_values(secret)
        resp = call_with_result(Aspera::Cli::Result::SingleObject.new({'name' => secret}))
        expect(resp.content.first[:text]).not_to(include(secret))
      end
    end

    context 'with a field that is an object' do
      let(:output_options) { ['--out.fields=sub'] }

      it 'gives the object' do
        expect(output(Aspera::Cli::Result::SingleObject.new(object))).to(eq([{'x' => 1}, {'x' => 1}]))
      end
    end
  end

  # -----------------------------------------------------------------------
  # Result::ValueList — treated as array (same truncation logic)
  # -----------------------------------------------------------------------
  describe 'Result::ValueList truncation' do
    it 'also emits a WARNING when truncated' do
      data = %w[a b c d e]
      described_class.max_text_bytes = 10 # too small for all 5 items
      resp = call_with_result(Aspera::Cli::Result::ValueList.new(data, name: 'item'))
      expect(resp.content.size).to(eq(2))
      expect(resp.content.last[:text]).to(match(/WARNING/))
    end
  end

  # -----------------------------------------------------------------------
  # Result::Text  →  plain text passthrough (else branch)
  # -----------------------------------------------------------------------
  describe 'Result::Text' do
    it 'returns the raw text without structuredContent' do
      resp = call_with_result(Aspera::Cli::Result::Text.new('hello'))
      expect(resp.content).to(eq([{type: 'text', text: 'hello'}]))
      expect(resp.structured_content).to(be_nil)
    end

    it 'hides a declared secret value, even without key name' do
      Aspera::Environment.unicode = true
      secret = SecureRandom.alphanumeric(12)
      Aspera::Secret::Hider.instance.add_secret_values(secret)
      resp = call_with_result(Aspera::Cli::Result::Text.new("Bearer #{secret}"))
      expect(resp.content).to(eq([{type: 'text', text: 'Bearer 🔑'}]))
    ensure
      Aspera::Environment.unicode = nil
    end
  end

  # -----------------------------------------------------------------------
  # Error handling — StandardError
  # -----------------------------------------------------------------------
  describe 'when Runner raises a StandardError' do
    it 'returns an error response with the message' do
      allow(Aspera::Cli::Runner).to(receive(:new).and_raise(RuntimeError, 'boom'))
      resp = described_class.call(args: ['bad'])
      expect(resp.error?).to(be(true))
      expect(resp.content.first[:text]).to(include('boom'))
    end

    it 'hides a declared short secret in the message' do
      short = SecureRandom.alphanumeric(6)
      Aspera::Secret::Hider.instance.add_secret_values(short)
      allow(Aspera::Cli::Runner).to(receive(:new).and_raise(RuntimeError, "no such preset: #{short}"))
      resp = described_class.call(args: ['bad'])
      expect(resp.content.first[:text]).to(start_with('RuntimeError: no such preset: '))
      expect(resp.content.first[:text]).not_to(include(short))
    end
  end

  # -----------------------------------------------------------------------
  # Error handling — SystemExit with non-zero status
  # -----------------------------------------------------------------------
  describe 'when Runner raises SystemExit with non-zero status' do
    it 'returns an error response' do
      allow(Aspera::Cli::Runner).to(receive(:new).and_raise(SystemExit.new(1)))
      resp = described_class.call(args: ['bad'])
      expect(resp.error?).to(be(true))
      expect(resp.content.first[:text]).to(include('1'))
    end
  end

  # -----------------------------------------------------------------------
  # Error handling — SystemExit with status 0
  # -----------------------------------------------------------------------
  describe 'when Runner raises SystemExit with status 0' do
    it 'returns a non-error response' do
      allow(Aspera::Cli::Runner).to(receive(:new).and_raise(SystemExit.new(0)))
      resp = described_class.call(args: ['help'])
      expect(resp.error?).to(be(false))
    end
  end

  # -----------------------------------------------------------------------
  # Commands run with a real runner, in a temporary home, without configuration file
  # -----------------------------------------------------------------------
  describe 'command executed in the process of the server' do
    around do |example|
      Dir.mktmpdir do |home|
        described_class.main_folder = home
        described_class.config_file = nil
        Aspera::Cli::Security.instance.reset
        example.run
      ensure
        described_class.main_folder = nil
      end
    end

    # @return [Array(Boolean, Array<String>)] Error or not, and texts of the response
    def texts_of(*args)
      resp = described_class.call(args: args)
      [resp.error?, resp.content.map { |block| block[:text] }]
    end

    # An error that is not a `StandardError` would end the server
    %w[LoadError NotImplementedError NoMemoryError SecurityError SystemStackError].each do |name|
      it "returns an error for #{name}" do
        expect(texts_of('config', 'test', 'throw', name, 'failure')).to(eq([true, ["#{name}: failure"]]))
      end
    end

    it 'does not keep the interruption of the server (Ctrl-C)' do
      expect { texts_of('config', 'test', 'throw', 'Interrupt', 'failure') }.to(raise_error(Interrupt))
    end

    it 'returns what the command prints, and nothing goes to the standard output of the server' do
      expect do
        expect(texts_of('config', 'echo', 'x', '--version')).to(eq([false, [Aspera::Cli::VERSION]]))
        error, texts = texts_of('config', 'completion', 'bash')
        expect(error).to(be(false))
        expect(texts.first).to(start_with('# Bash completion for ascli').and(include("\n_ascli_complete()")))
      end.to(output('').to_stdout.and(output(/^#{Regexp.escape(Aspera::Cli::VERSION)}$/o).to_stderr))
    end

    it 'returns what the command prints after its result, or after its error, without secret, and displays it at once on the standard error' do
      secret = SecureRandom.alphanumeric(12)
      Aspera::Secret::Hider.instance.add_secret_values(secret)
      allow(described_class).to(receive(:run_command)) do |args|
        $stdout.puts("open \e[31m<this>\e[0m: #{secret}")
        MCP::Tool::Response.new([{type: 'text', text: args.first}], structured_content: {'a' => 1}, error: args.first.eql?('failed'))
      end
      hidden = Aspera::Secret::Hider.instance.hidden_marker
      %w[done failed].each do |text|
        resp = nil
        expect { resp = described_class.call(args: [text]) }.to(output("open \e[31m<this>\e[0m: #{hidden}\n").to_stderr.and(output('').to_stdout))
        expect(resp.content).to(eq([{type: 'text', text: text}, {type: 'text', text: "open <this>: #{hidden}"}]))
        expect(resp.structured_content).to(eq({'a' => 1}))
        expect(resp.error?).to(be(text.eql?('failed')))
      end
    end

    it 'gives back the standard streams of the server, also after a failure, and with option out.file' do
      streams = [$stdin, $stdout]
      texts_of('config', 'echo', 'x', '--version')
      texts_of('config', 'test', 'throw', 'LoadError', 'failure')
      expect(texts_of('config', 'echo', 'x', '--out.file=-', '--version')).to(eq([false, [Aspera::Cli::VERSION]]))
      expect([$stdin, $stdout]).to(match([equal(streams.first), equal(streams.last)]))
    end

    it 'closes the file of option out.file when the command ends, also after a failure: what the command printed is in it' do
      Dir.mktmpdir do |folder|
        opened = []
        allow(File).to(receive(:open).and_wrap_original) { |original, *args, **options, &block| original.call(*args, **options, &block).tap { |file| opened.push(file) if args.first.to_s.start_with?(folder) } }
        printed = File.join(folder, 'version')
        expect(texts_of('config', 'echo', 'x', "--out.file=#{printed}", '--version')).to(eq([false, ['']]))
        expect(File.read(printed)).to(eq("#{Aspera::Cli::VERSION}\n"))
        texts_of('config', 'test', 'throw', 'LoadError', 'failure', "--out.file=#{File.join(folder, 'failure')}")
        texts_of('config', 'echo', 'x', "--out.file=#{File.join(folder, 'first')}", "--output=#{File.join(folder, 'second')}")
        expect(opened.map { |file| File.basename(file.path) }).to(eq(%w[version failure first second]))
        expect(opened).to(all(be_closed))
      end
    end

    it 'has no standard input: with transport stdio, it is the stream of the protocol' do
      server_input = $stdin
      $stdin = StringIO.new("next message\n")
      error, texts = texts_of('config', 'echo', '--ui.interactive=yes')
      expect(error).to(be(true))
      expect(texts.first).to(include('Unexpected end of standard input'))
      expect($stdin.read).to(eq("next message\n"))
    ensure
      $stdin = server_input
    end

    it 'returns an error, with the result, when arguments or options were not used' do
      executed = 'The command was executed without them, its result:'
      expect(texts_of('config', 'echo', 'a', 'b', 'c')).to(eq([true, [%Q{Aspera::Cli::BadArgument: unprocessed values: ["b", "c"]. #{executed}}, 'a']]))
      expect(texts_of('config', 'echo', 'a', '-Z')).to(eq([true, [%Q{Aspera::Cli::BadArgument: unprocessed options: ["-Z"]. #{executed}}, 'a']]))
      resp = described_class.call(args: ['config', 'echo', '@json:{"a":1}', 'b'])
      expect([resp.error?, resp.structured_content]).to(eq([true, {'a' => 1}]))
    end

    it 'does not report the arguments that help does not use' do
      error, texts = texts_of('config', 'preset', 'set', '-h')
      expect([error, texts.length]).to(eq([false, 1]))
      expect(texts.first).to(include('preset'))
    end
  end

  # -----------------------------------------------------------------------
  # @secret: entered by the user on a web page (URL mode elicitation)
  # -----------------------------------------------------------------------
  describe '@secret: in arguments' do
    let(:web_secret) { Aspera::Cli::Mcp::Secrets.web_secret(base_url: 'http://localhost:3000') }
    # Minimal stand-in for MCP::ServerContext of a 2026-07-28 client
    let(:context_class) do
      Struct.new(:request_state, :input_responses, :client_capabilities, keyword_init: true) do
        def input_response(key) = input_responses&.[](key)
        def modern? = true
      end
    end
    let(:capabilities) { {elicitation: {url: {}}} }

    before do
      described_class.web_secret = web_secret
      # The command displays the secret
      runner = instance_double(Aspera::Cli::Runner, context: context_stub, unused_errors: [])
      allow(runner).to(receive(:run_with_result) { Aspera::Cli::Result::Text.new("pw=#{Aspera::Cli::Mcp::Secrets.value('pw')}") })
      allow(Aspera::Cli::Runner).to(receive(:new).and_return(runner))
    end

    after { described_class.web_secret = nil }

    it 'asks the client to open the page, then executes the command with the secret, hidden in result' do
      # Placeholder of hidden secret depends on Unicode support
      Aspera::Environment.unicode = true
      args = %w[config echo @secret:pw]
      first = described_class.call(args: args, server_context: context_class.new(client_capabilities: capabilities))
      expect(first).to(be_a(MCP::Server::InputRequiredResult))
      request_id, request = first.input_requests.first
      expect(request[:params][:url]).to(eq(web_secret.url(request_id)))
      # The user enters the secret on the page
      page_request = Struct.new(:request_method, :path, :body).new('POST', "/secret/#{request_id}", URI.encode_www_form(secret: SecureRandom.alphanumeric(12), decision: 'submit'))
      web_secret.handle(page_request, Struct.new(:status, :body) { def []=(*); end }.new)
      retry_context = context_class.new(client_capabilities: capabilities, request_state: first.request_state, input_responses: {request_id => {action: 'accept'}})
      resp = described_class.call(args: args, server_context: retry_context)
      expect(resp.error?).to(be(false))
      expect(resp.content).to(eq([{type: 'text', text: 'pw=🔑'}]))
      expect(web_secret.prompt(request_id)).to(be_nil)
    ensure
      Aspera::Environment.unicode = nil
    end

    it 'returns an error if the client does not support URL mode elicitation' do
      resp = described_class.call(args: %w[config echo @secret:pw], server_context: context_class.new(client_capabilities: {elicitation: {}}))
      expect(resp.error?).to(be(true))
      expect(resp.content.first[:text]).to(include('requires an MCP client supporting URL mode elicitation'))
    end

    it 'frees the lock of the commands when the command needs a secret not requested yet (throw)' do
      first = described_class.call(args: %w[config echo @secret:pw], server_context: context_class.new(client_capabilities: capabilities))
      expect(first).to(be_a(MCP::Server::InputRequiredResult))
      expect(lock_free?).to(be(true))
    end

    it 'does not keep the other commands waiting for the page of the secret: it is not served by a command' do
      first = described_class.call(args: %w[config echo @secret:pw], server_context: context_class.new(client_capabilities: capabilities))
      request_id = first.input_requests.keys.first
      retry_context = context_class.new(client_capabilities: capabilities, request_state: first.request_state, input_responses: {request_id => {action: 'accept'}})
      # The second round of the command waits for the user, holding the lock; the progress is reported to the client while waiting
      retry_context.define_singleton_method(:report_progress) { |*, **| nil }
      round = Thread.new { described_class.call(args: %w[config echo @secret:pw], server_context: retry_context) }
      Thread.pass until round.status.eql?('sleep')
      # Another command waits meanwhile
      other = Thread.new { described_class.execute(%w[config echo x]) }
      expect(other.join(0.3)).to(be_nil)
      page = Thread.new do
        page_request = Struct.new(:request_method, :path, :body).new('POST', "/secret/#{request_id}", URI.encode_www_form(secret: SecureRandom.alphanumeric(12), decision: 'submit'))
        web_secret.handle(page_request, Struct.new(:status, :body) { def []=(*); end }.new)
      end
      expect(page.join(5)).not_to(be_nil)
      expect(round.join(10)).not_to(be_nil)
      expect(round.value.error?).to(be(false), round.value.content.first[:text])
      expect(other.join(5)).not_to(be_nil)
    ensure
      [round, other].each { |thread| thread&.kill }
    end
  end

  # -----------------------------------------------------------------------
  # Settings of the process: the options of a call apply to this call only
  # -----------------------------------------------------------------------
  describe 'settings of the process' do
    let(:settings) { Aspera::Cli::ProcessSettings }
    let(:hider) { Aspera::Secret::Hider.instance }

    # Commands run with a real runner, in a temporary home, without configuration file; the settings changed by the example are set back
    around do |example|
      Dir.mktmpdir do |home|
        saved = settings.capture
        described_class.main_folder = home
        described_class.config_file = nil
        begin
          example.run
        ensure
          settings.restore(saved)
          described_class.main_folder = nil
          described_class.config_file = nil
        end
      end
    end

    # @param level [Symbol] Security level of the server
    def server_at(level)
      Aspera::Cli::Security.instance.reset
      Aspera::Cli::Security.instance.lock('spec', default: level) unless level.eql?(:low)
    end

    %i[low high].each do |level|
      describe "at security level #{level}" do
        before { server_at(level) }

        ProcessSettingsRows.rows.each_index do |index|
          it "leaves the settings of the process as they were after a call with option #{ProcessSettingsRows.rows[index].option} (#{index})" do
            before = settings.capture
            resp = described_class.call(args: ProcessSettingsRows.argv(ProcessSettingsRows.rows[index]))
            # Also when the option is refused (level high, option of level low)
            expect(resp.error?).to(be(false), resp.content.first[:text]) if level.eql?(:low)
            expect(settings.capture).to(eq(before))
          end
        end
      end
    end

    it 'does not refuse the options at level low, which change the settings during the call' do
      server_at(:low)
      resp = described_class.call(args: %w[config echo x --http.retry_max=7 --log.secrets=yes])
      expect(resp.error?).to(be(false), resp.content.first[:text])
    end

    it 'leaves the settings of the process as they were after a call that fails' do
      before = settings.capture
      level = (Aspera::Log::LEVELS - [Aspera::Log.instance.level]).last
      resp = described_class.call(args: ['config', 'test', 'throw', 'StandardError', 'failure of the spec', "--log-level=#{level}", '--http.retry_max=7', '--ui.hidden_silent=yes'])
      expect(resp.error?).to(be(true))
      expect(resp.content.first[:text]).to(include('failure of the spec'))
      expect(settings.capture).to(eq(before))
    end

    it 'hides a secret value given in a call in the result of this call only, and in all the logs' do
      # A password that is a common word: as a value, and as the name of a field
      ['name', 'transfer', SecureRandom.alphanumeric(12)].each do |secret|
        resp = described_class.call(args: ['config', 'echo', "the #{secret} is here", "--secret=#{secret}"])
        expect(resp.content).to(eq([{type: 'text', text: "the #{hider.hidden_marker} is here"}]))
        resp = described_class.call(args: ['config', 'echo', "@json:#{JSON.generate({secret => 'a', 'x' => "the #{secret} is here"})}"])
        expect([resp.error?, resp.structured_content]).to(eq([false, {secret => 'a', 'x' => "the #{secret} is here"}]))
        expect(hider.hidden_copy(secret, log: true)).to(eq(hider.hidden_marker))
      end
    end

    it 'hides a secret value in the error of the call' do
      secret = SecureRandom.alphanumeric(5)
      resp = described_class.call(args: ['config', 'test', 'throw', 'RuntimeError', "bad: #{secret}", "--secret=#{secret}"])
      expect(resp.content).to(eq([{type: 'text', text: "RuntimeError: bad: #{hider.hidden_marker}"}]))
    end

    it 'hides the secret values of the server in the results of all calls' do
      secret = SecureRandom.alphanumeric(12)
      hider.add_secret_values(secret)
      2.times do
        resp = described_class.call(args: ['config', 'echo', "the #{secret} is here"])
        expect(resp.content).to(eq([{type: 'text', text: "the #{hider.hidden_marker} is here"}]))
      end
    end

    log_secrets_options = ['--log-secrets=yes', '--log-secrets=no', '--log.secrets=yes'].freeze
    %i[medium high].each do |level|
      it "refuses options log_secrets and log.secrets at level #{level}" do
        server_at(level)
        log_secrets_options.each do |option|
          resp = described_class.call(args: ['config', 'echo', 'x', option])
          expect(resp.error?).to(be(true))
          expect(resp.content.first[:text]).to(match(/option log.secrets?: disabled by security level #{level}/))
        end
        expect(hider.log_secrets).to(be(false))
      end
    end

    it 'accepts options log_secrets and log.secrets at level low, for the call only' do
      server_at(:low)
      log_secrets_options.reject { |option| option.end_with?('=no') }.each do |option|
        resp = described_class.call(args: ['config', 'echo', 'x', option])
        expect(resp.error?).to(be(false), resp.content.first[:text])
        expect(hider.log_secrets).to(be(false))
      end
    end

    it 'keeps the value of the server for option log_secrets: it is not refused, nor changed by a call' do
      server_at(:high)
      # Set by the operator when starting the server
      hider.log_secrets = true
      resp = described_class.call(args: %w[config echo x])
      expect(resp.error?).to(be(false), resp.content.first[:text])
      expect(hider.log_secrets).to(be(true))
    end
  end

  # -----------------------------------------------------------------------
  # Commands run one at a time: the settings of the process are shared
  # -----------------------------------------------------------------------
  describe 'commands run one at a time' do
    let(:settings) { Aspera::Cli::ProcessSettings }
    let(:response) { MCP::Tool::Response.new([{type: 'text', text: ''}]) }

    around do |example|
      Dir.mktmpdir do |home|
        saved = settings.capture
        described_class.main_folder = home
        described_class.config_file = nil
        Aspera::Cli::Security.instance.reset
        begin
          example.run
        ensure
          settings.restore(saved)
          described_class.main_folder = nil
          described_class.config_file = nil
        end
      end
    end

    it 'never runs two commands at the same time' do
      mutex = Mutex.new
      running = 0
      most = 0
      allow(described_class).to(receive(:run_command)) do
        mutex.synchronize do
          running += 1
          most = [most, running].max
        end
        sleep(0.05)
        mutex.synchronize { running -= 1 }
        response
      end
      Array.new(5) { Thread.new { described_class.execute(%w[config echo x]) } }.each { |thread| expect(thread.join(10)).not_to(be_nil) }
      expect(most).to(eq(1))
      expect(running).to(eq(0))
    end

    it 'leaves the settings of the server when a command starts while another one, that changed a setting, runs' do
      server_retry_max = Aspera::Rest::Parameters.instance.retry_max
      before = settings.capture
      changed = Queue.new
      started = Queue.new
      first = nil
      allow(described_class).to(receive(:run_command).and_wrap_original) do |original, args|
        result = original.call(args)
        if args.include?('--http.retry_max=5')
          # The setting is changed: the second command starts, and has time to read the settings
          changed.push(true)
          started.pop(timeout: 5)
          sleep(0.2)
        else
          # Ends after the first one
          first.join(5)
        end
        result
      end
      first = Thread.new { described_class.call(args: %w[config echo x --http.retry_max=5]) }
      expect(changed.pop(timeout: 5)).to(be(true))
      second = Thread.new do
        started.push(true)
        described_class.call(args: %w[config echo x])
      end
      [first, second].each { |thread| expect(thread.join(10)).not_to(be_nil) }
      expect(first.value.error?).to(be(false), first.value.content.first[:text])
      expect(second.value.error?).to(be(false), second.value.content.first[:text])
      expect(Aspera::Rest::Parameters.instance.retry_max).to(eq(server_retry_max))
      expect(settings.capture).to(eq(before))
    end

    it 'frees the lock after a command that fails' do
      resp = described_class.call(args: %w[config test throw StandardError failure])
      expect(resp.error?).to(be(true))
      expect(lock_free?).to(be(true))
    end

    it 'frees the lock after an exception that is not handled by the command' do
      failure = Class.new(Exception)
      allow(described_class).to(receive(:run_command).and_raise(failure))
      expect { described_class.execute(%w[config echo x]) }.to(raise_error(failure))
      allow(described_class).to(receive(:run_command).and_call_original)
      expect(lock_free?).to(be(true))
    end

    it 'frees the lock after a throw out of the command' do
      allow(described_class).to(receive(:run_command)) { throw(Aspera::Cli::Mcp::Secrets::THROW_TAG, 'pw') }
      expect(catch(Aspera::Cli::Mcp::Secrets::THROW_TAG) { described_class.execute(%w[config echo x]) }).to(eq('pw'))
      allow(described_class).to(receive(:run_command).and_call_original)
      expect(lock_free?).to(be(true))
    end

    it 'does not wait for itself: a command executed by a command of the same thread' do
      calls = 0
      allow(described_class).to(receive(:run_command)) do |args|
        calls += 1
        calls.eql?(1) ? described_class.execute(args) : response
      end
      expect(Thread.new { described_class.execute(%w[config echo x]) }.join(5)).not_to(be_nil)
      expect(calls).to(eq(2))
    end
  end
end
