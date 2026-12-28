# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# cspell:ignore ligne accentuée

# Unit tests for Aspera::Secret::Store::Keepass: with a fake `keepassxc-cli`, and with the real one if it is installed.

require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/keepass'
require_relative '../../../lib/aspera/secret/resolver'
require 'cgi'
require 'fileutils'
require 'json'
require 'open3'
require 'securerandom'
require 'tmpdir'

RSpec.describe(Aspera::Secret::Store::Keepass) do
  let(:folder) { Dir.mktmpdir('keepass_spec') }
  let(:master) { "#{SecureRandom.alphanumeric(12)} é" }
  # Values that a text format would change
  let(:site_password) { "  #{SecureRandom.alphanumeric(12)} <&>\"é' " }
  let(:root_password) { SecureRandom.alphanumeric(12) }
  let(:notes) { "  first line\n\n\tthird: ligne accentuée \n" }
  # Protected attribute: not changed by XML in the database
  let(:custom) { "#{SecureRandom.alphanumeric(12)}\r\n#{SecureRandom.alphanumeric(12)}" }
  let(:database) { File.join(folder, 'base é.kdbx') }
  let(:key_file) { File.join(folder, 'base.key') }
  let(:ids) { Hash.new { |hash, name| hash[name] = SecureRandom.uuid } }

  after { FileUtils.rm_rf(folder) }

  def base64_id(name) = [[ids[name].delete('-')].pack('H*')].pack('m0')

  # @param id         [Symbol] Name of id in `ids`
  # @param title      [String] Title
  # @param attributes [Hash]   Other attributes, `Array`: protected value
  def entry(id, title, attributes = {}, history: '')
    strings = {'Title' => title, 'UserName' => '', 'Password' => '', 'URL' => '', 'Notes' => ''}.merge(attributes).map do |name, value|
      protection = ' ProtectInMemory="True"' if value.is_a?(Array)
      text = CGI.escapeHTML([value].flatten.first).gsub("\r", '&#13;')
      "<String><Key>#{CGI.escapeHTML(name)}</Key><Value#{protection}>#{text}</Value></String>"
    end
    times = "<Times>#{%w[LastModificationTime CreationTime LastAccessTime ExpiryTime LocationChanged].map { |t| "<#{t}>2024-01-02T03:04:05Z</#{t}>" }.join}<Expires>False</Expires><UsageCount>0</UsageCount></Times>"
    "<Entry><UUID>#{base64_id(id)}</UUID>#{times}#{strings.join}#{"<History>#{history}</History>" unless history.empty?}</Entry>"
  end

  def group(id, name, *content) = "<Group><UUID>#{base64_id(id)}</UUID><Name>#{CGI.escapeHTML(name)}</Name>#{content.join}</Group>"

  let(:xml) do
    old = entry(:site, 'old title', {'Password' => [root_password]})
    <<~XML
      <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
      <KeePassFile><Meta><Generator>spec</Generator><RecycleBinEnabled>True</RecycleBinEnabled><RecycleBinUUID>#{base64_id(:bin)}</RecycleBinUUID></Meta><Root>
      #{group(
        :root, 'Root',
        entry(:top, 'top', {'Password' => [root_password], 'UserName' => 'root_user'}),
        entry(:option, '--help', {'Password' => [root_password]}),
        entry(:empty, 'empty'),
        group(
          :net, 'Réseau & co',
          entry(:site, 'my site', {'UserName' => 'me', 'Password' => [site_password], 'URL' => 'https://example.com/?a=1&b=2', 'Notes' => notes, 'API Key' => [custom], 'region' => 'eu'}, history: old),
          entry(:slash, 'a/b', {'Password' => [root_password]}),
          entry(:dup1, 'twice', {'UserName' => 'u1'}),
          entry(:dup2, 'twice', {'UserName' => 'u2'}),
          entry(:untitled, '', {'UserName' => 'u3'}),
          group(:sub, 'sub', entry(:top2, 'top same', {'UserName' => 'u4'}), entry(:copy, 'copy', {'Password' => ["{REF:P@I:#{ids[:site].delete('-').upcase}}"], 'UserName' => '{REF:U@T:my site}', 'URL' => "{REF:A@I:#{SecureRandom.hex(16)}}"}))
        ),
        group(:other, 'other', entry(:same, 'top same', {'UserName' => 'u5'})),
        group(:bin, 'Recycle Bin', entry(:deleted, 'deleted', {'Password' => [root_password]}), group(:bin_sub, 'old', entry(:deleted2, 'deleted2')))
      )}
      </Root></KeePassFile>
    XML
  end

  def ref(path, field = nil) = Aspera::Secret.parse_reference(Aspera::Secret.reference_text(store: 's', path: path, field: field))

  def new_store(**params) = Aspera::Secret::Store::Factory.create({'type' => 'keepass', 'file' => database, 'password' => master}.merge(params.transform_keys(&:to_s)))

  shared_examples('a reader of database') do
    it 'lists entries with their path, not those of the recycle bin nor former versions' do
      expected = {
        top: 'top', option: '--help', empty: 'empty', site: 'Réseau & co/my site', slash: 'Réseau & co/a/b',
        dup1: "Réseau & co/twice/#{ids[:dup1]}", dup2: "Réseau & co/twice/#{ids[:dup2]}", untitled: "Réseau & co/#{ids[:untitled]}",
        top2: 'Réseau & co/sub/top same', copy: 'Réseau & co/sub/copy', same: 'other/top same'
      }
      expect(store.ids).to(match_array(expected.map { |name, label| {id: ids[name], label: label} }))
      # A label of the list is found
      store.ids.each { |item| expect(store.read_fields(ref(item[:label]))[:fields]).to(be_a(Array)) }
    end

    it 'gets an entry by path, id or title, with exact values' do
      expected = {
        label: 'Réseau & co/my site', id: ids[:site], username: 'me', password: site_password, url: 'https://example.com/?a=1&b=2',
        notes: notes, description: notes, 'API Key': custom, region: 'eu'
      }
      expect(store.get(label: 'Réseau & co/my site')).to(eq(expected))
      expect(store.get(label: 'my site')).to(eq(expected))
      expect(store.get(label: ids[:site])).to(eq(expected))
      expect(store.get(label: "{#{ids[:site].upcase}}")).to(eq(expected))
      expect(store.get(label: 'other', id: ids[:site])).to(eq(expected))
    end

    it 'reads references: password by default, and other fields' do
      expect(store.read_reference(ref('Réseau & co/my site'))).to(eq({value: site_password, version: nil, updated_time: Time.utc(2024, 1, 2, 3, 4, 5)}))
      values = {'username' => 'me', 'url' => 'https://example.com/?a=1&b=2', 'notes' => notes, 'description' => notes, 'API Key' => custom, 'region' => 'eu'}
      values.each { |field, value| expect(store.read_reference(ref('Réseau & co/my site', field))[:value]).to(eq(value)) }
      expect(store.read_fields(ref('my site'))[:fields]).to(match_array(values.keys + ['password']))
      expect(store.read_reference(ref('Réseau & co/a/b'))[:value]).to(eq(root_password))
      # Same as an option of the tool
      expect(store.read_reference(ref('--help'))[:value]).to(eq(root_password))
      expect { store.read_reference(ref('my site', 'none')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: none'))
      expect { store.read_reference(ref('empty')) }.to(raise_error(Aspera::Secret::NotFound, 'no field: password'))
    end

    it 'refuses an unknown, deleted or ambiguous entry, and control characters' do
      ['none', 'deleted', 'Recycle Bin/deleted', ids[:deleted], 'deleted2', 'old title', '', 'Réseau & co'].each do |label|
        expect(store.get(label: label, exception: false)).to(be_nil)
        expect { store.get(label: label) }.to(raise_error(Aspera::Secret::NotFound, "no entry: #{label}"))
      end
      expect { store.get(label: 'top same', exception: false) }.to(raise_error(Aspera::Secret::NotFound, %r{several entries with title top same: use the path <group>/<entry>}))
      expect { store.get(label: 'Réseau & co/twice') }.to(raise_error(Aspera::Secret::NotFound, /several entries with path .*, or the id/))
      ["top\n", "top\0", "\e[1mtop", "top\xFF"].each { |label| expect { store.get(label: label) }.to(raise_error(Aspera::Secret::Error, /invalid name/)) }
    end

    it 'lists the entries and groups of a group' do
      expect(store.list_folder('')).to(eq([
        {name: '--help', folder: false}, {name: 'Réseau & co', folder: true}, {name: 'empty', folder: false}, {name: 'other', folder: true}, {name: 'top', folder: false}
      ]))
      expect(store.list_folder('Réseau & co/')).to(match_array([
        {name: 'my site', folder: false}, {name: 'a/b', folder: false}, {name: "twice/#{ids[:dup1]}", folder: false}, {name: "twice/#{ids[:dup2]}", folder: false},
        {name: ids[:untitled], folder: false}, {name: 'sub', folder: true}
      ]))
      expect(store.list_folder('Réseau & co/sub').map { |item| item[:name] }).to(eq(['copy', 'top same']))
      ['none', 'Recycle Bin', 'top'].each { |path| expect { store.list_folder(path) }.to(raise_error(Aspera::Secret::NotFound, "no group: #{path}")) }
      expect { store.list_folder('', {'mount' => 'x'}) }.to(raise_error(Aspera::Secret::Error, 'unsupported options: mount'))
    end

    it 'replaces the reference to a field of another entry, found by its id' do
      expect(store.read_reference(ref('copy'))[:value]).to(eq(site_password))
      expect { store.read_reference(ref('copy', 'username')) }.to(raise_error(Aspera::Secret::Error, 'unsupported reference to another entry: {REF:U@T:...}'))
      expect { store.read_reference(ref('copy', 'url')) }.to(raise_error(Aspera::Secret::NotFound, /that does not exist/))
    end

    it 'refuses a wrong password, without secret in the message' do
      wrong = SecureRandom.alphanumeric(12)
      expect { new_store(password: wrong).ids }.to(raise_error(Aspera::Secret::AuthenticationError, "keepass store: #{database}: wrong password"))
    end
  end

  context 'with a fake tool' do
    # The database is JSON: password and XML
    let(:tool) do
      File.join(folder, 'tool.rb').tap do |path|
        File.write(path, <<~'RUBY')
          require 'json'
          File.open(File.join(__dir__, 'calls'), 'a') { |f| f.puts(JSON.generate(ARGV)) }
          [$stdin, $stdout].each(&:binmode)
          data = JSON.parse(File.read(ARGV.last, encoding: 'UTF-8'))
          sleep(60) if data['sleep']
          $stderr.puts("Enter password to unlock #{ARGV.last}: ") unless ARGV.include?('--no-password')
          password = ARGV.include?('--no-password') ? nil : $stdin.gets.force_encoding('UTF-8').chomp
          if data['error']
            $stderr.puts(data['error'])
            exit(1)
          end
          if !password.eql?(data['password'])
            $stderr.puts('Error while reading the database: Invalid credentials were provided, please try again.')
            exit(1)
          end
          $stdout.write(data['xml'])
        RUBY
      end
    end
    let(:store) { new_store }

    before do
      write_database
      allow(described_class).to(receive(:find_tool).and_return(tool))
      command = [RbConfig.ruby, tool]
      allow_any_instance_of(described_class).to(receive(:run).and_wrap_original { |original, _, *args, **kwargs| original.call(command, *args, **kwargs) })
    end

    def write_database(**content) = File.write(database, JSON.generate({password: master, xml: xml}.merge(content)))

    def calls = File.readlines(File.join(folder, 'calls'), encoding: 'UTF-8').map { |line| JSON.parse(line) }

    it_behaves_like 'a reader of database'

    it 'restores the end of lines written on Windows' do
      # CR is written as is by the tool
      raw = xml.gsub('&#13;', "\r")
      [raw, raw.gsub("\n", "\r\n")].each do |output|
        write_database(xml: output)
        expect(new_store.get(label: 'my site')).to(include(notes: notes, 'API Key': custom))
      end
    end

    it 'reads times of KDBX 4' do
      seconds = [Time.utc(2024, 1, 2, 3, 4, 5).to_i - Time.utc(1, 1, 1).to_i].pack('q<')
      write_database(xml: xml.gsub('2024-01-02T03:04:05Z', [seconds].pack('m0')))
      expect(store.read_fields(ref('top'))[:updated_time]).to(eq(Time.utc(2024, 1, 2, 3, 4, 5)))
    end

    it 'reads the database once, and again when a file is modified, with the password on standard input only' do
      password_file = File.join(folder, 'password')
      File.write(password_file, "#{master}\n")
      File.write(key_file, SecureRandom.hex)
      store = new_store(password: "@file:#{password_file}", key_file: key_file)
      2.times { expect(store.get(label: 'top')[:password]).to(eq(root_password)) }
      expect(calls).to(eq([['export', '--format', 'xml', '--key-file', key_file, '--', database]]))
      File.utime(Time.now, Time.now - 10, database)
      store.ids
      changed = SecureRandom.alphanumeric(12)
      write_database(password: changed)
      expect { store.ids }.to(raise_error(Aspera::Secret::AuthenticationError, "keepass store: #{database}: wrong password or key file"))
      File.write(password_file, changed)
      File.utime(Time.now, Time.now - 20, password_file)
      expect(store.ids.size).to(eq(11))
      expect(calls.size).to(eq(4))
    end

    it 'reads a database with only a key file' do
      File.write(key_file, SecureRandom.hex)
      write_database(password: nil)
      store = Aspera::Secret::Store::Factory.create({type: 'keepass', file: database, key_file: key_file})
      expect(store.get(label: 'top')[:password]).to(eq(root_password))
      expect(calls).to(eq([['export', '--format', 'xml', '--key-file', key_file, '--no-password', '--', database]]))
      expect(store.info).to(eq({file: database, key_file: key_file, tool: tool}))
    end

    it 'gives only the fields of other stores, to copy the entries' do
      write_database(xml: xml.gsub(/<Group><UUID>#{Regexp.escape(base64_id(:sub))}.*?<.Group>/m, ''))
      site = store.all.find { |item| item[:label].end_with?('my site') }
      expect(site).to(eq({label: 'Réseau & co/my site', username: 'me', password: site_password, url: 'https://example.com/?a=1&b=2', description: notes}))
      expect(store.all.flat_map(&:keys).uniq - Aspera::Secret::Store::Base::CONTENT_KEYS).to(be_empty)
    end

    it 'reports the reference to an empty field of another entry, as an empty field' do
      write_database(xml: xml.gsub(/(<Key>Password<.Key><Value ProtectInMemory="True">{REF:P@I:)\h+/) { "#{Regexp.last_match(1)}#{ids[:empty].delete('-')}" })
      expect { store.read_reference(ref('copy')) }.to(raise_error(Aspera::Secret::NotFound, 'field password is empty'))
    end

    it 'gives the reason of errors' do
      write_database(error: 'Not a KeePass database.')
      expect { store.ids }.to(raise_error(Aspera::Secret::Error, 'keepassxc-cli: Not a KeePass database.'))
      ['', 'text', '<a>', "<KeePassFile><Root><Group>#{root_password}"].each do |output|
        write_database(xml: output)
        expect { new_store.ids }.to(raise_error(Aspera::Secret::Error) do |error|
          expect(error.message).to(eq('keepassxc-cli: unexpected export'))
          expect(error.cause).to(be_nil)
        end)
      end
      File.delete(database)
      expect { store.ids }.to(raise_error(Aspera::Secret::Error, "keepass store: no database: #{database}"))
      expect { new_store(password: [master, master].join("\n")).tap { write_database }.ids }.to(raise_error(Aspera::Secret::Error, 'keepass store: the password shall be one line'))
      expect { new_store(key_file: key_file).ids }.to(raise_error(Aspera::Secret::Error, "keepass store: no key file: #{key_file}"))
      allow(described_class).to(receive(:find_tool).and_return(nil))
      expect { store.ids }.to(raise_error(Aspera::Secret::Error, /keepassxc-cli not found: install KeePassXC/))
    end

    it 'stops a tool that is too long' do
      stub_const("#{described_class}::TIMEOUT", 1)
      write_database(sleep: true)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect { store.ids }.to(raise_error(Aspera::Secret::Error, 'keepassxc-cli: stopped after 1 seconds'))
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to(be < 30)
    end

    it 'is used by references' do
      resolver = Aspera::Secret::Resolver.new({'stores' => {'kp' => {'type' => 'keepass', 'file' => database, 'password' => master}}})
      expect(resolver.resolve(Aspera::Secret.reference_text(store: 'kp', path: 'Réseau & co/my site'))).to(eq(site_password))
      expect(resolver.list('kp', 'other')).to(eq([{name: 'top same', folder: false}]))
      expect { resolver.resolve('secret://kp/top%0A') }.to(raise_error(Aspera::Secret::Error, /invalid name/))
    end
  end

  context 'with the real tool' do
    let(:store) { new_store }

    before do
      tool = described_class.find_tool
      skip('requires keepassxc-cli') if tool.nil?
      source = File.join(folder, 'source.xml')
      File.write(source, xml)
      # Not the configuration of the user
      environment = {'KPXC_CONFIG' => File.join(folder, 'tool.ini'), 'KPXC_CONFIG_LOCAL' => File.join(folder, 'local.ini')}
      _, errors, status = Open3.capture3(environment, tool, 'import', '--set-password', source, database, stdin_data: "#{master}\n#{master}\n")
      raise errors unless status.success?
    end

    it_behaves_like 'a reader of database'
  end

  describe 'parameters' do
    it 'requires a file, and a password or a key file' do
      expect { new_store(file: nil) }.to(raise_error(Aspera::Secret::Error, 'keepass store: file is required: path of the database'))
      expect { new_store(file: 1) }.to(raise_error(Aspera::Secret::Error, 'keepass store: file: expecting a path'))
      expect { new_store(password: nil) }.to(raise_error(Aspera::Secret::Error, /\Akeepass store: password or key_file is required/))
      expect { new_store(password: '') }.to(raise_error(Aspera::Secret::Error, /\Apassword: expecting /))
      expect { new_store(url: 'x') }.to(raise_error(Aspera::Secret::Error, 'unsupported keys: url'))
    end
  end

  describe '.find_tool' do
    let(:name) { Aspera::Environment.instance.exe_file('keepassxc-cli') }

    around do |example|
      # Read one by one: on Windows, `ENV` finds `Path` with `PATH`, but a `Hash` does not
      saved = %w[PATH ProgramFiles ProgramW6432].to_h { |name| [name, ENV.fetch(name, nil)] }
      example.run
      ENV.update(saved)
    end

    def create_tool(path)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, '')
      File.chmod(0o755, path)
      path
    end

    it 'finds the tool in absolute folders of PATH' do
      tool = create_tool(File.join(folder, 'bin', name))
      ENV['PATH'] = ['', '.', File.join(folder, 'none'), File.dirname(tool)].join(File::PATH_SEPARATOR)
      expect(described_class.find_tool).to(eq(tool))
    end

    it 'does not search in the current folder' do
      allow(described_class).to(receive(:usual_folders).and_return([]))
      create_tool(File.join(folder, name))
      ENV['PATH'] = ['.', ''].join(File::PATH_SEPARATOR)
      Dir.chdir(folder) { expect(described_class.find_tool).to(be_nil) }
    end

    it 'finds the tool in Program Files on Windows' do
      allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_WINDOWS))
      tool = create_tool(File.join(folder, 'KeePassXC', name))
      ENV['PATH'] = ''
      ENV['ProgramFiles'] = folder
      ENV['ProgramW6432'] = folder
      expect(described_class.find_tool).to(eq(tool))
    end
  end
end
