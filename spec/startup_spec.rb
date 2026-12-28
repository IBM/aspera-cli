# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Libraries that most commands do not use are loaded on use, not at start: each command starts a new process.
# In processes of their own: the other specs have already loaded the libraries.

require_relative 'spec_helper'
require_relative '../lib/aspera/cli/info'
require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

RSpec.describe('Start of ascli') do
  # Library => a file that it loads
  on_use = {
    'csv'              => %r{/csv/parser\.rb\z},
    'erb'              => %r{/erb/compiler\.rb\z},
    'net/ssh'          => %r{/net/ssh/transport/session\.rb\z},
    'ruby-progressbar' => %r{/ruby-progressbar/base\.rb\z},
    'rubygems/package' => %r{/rubygems/package/tar_writer\.rb\z},
    'terminal-table'   => %r{/terminal-table/table\.rb\z},
    'tty-spinner'      => %r{/tty/spinner\.rb\z},
    'webrick'          => %r{/webrick/server\.rb\z},
    'xmlsimple'        => %r{/xmlsimple\.rb\z}
  }.freeze
  root = File.expand_path('..', __dir__)
  # Runs a command as `bin/ascli`, then displays what was loaded since the start of the process (Bundler may have loaded some of them)
  script = <<~RUBY
    before = $LOADED_FEATURES.dup
    at_exit { $stderr.puts('LOADED', $LOADED_FEATURES - before) }
    load(#{File.join(root, 'bin', Aspera::Cli::Info::CMD_NAME).inspect})
  RUBY

  # @return [Array(String, Array<String>)] Output of the command, and names of the libraries of `on_use` that it loaded
  define_method(:run_cold) do |*args|
    Dir.mktmpdir do |home|
      output, error, status = Open3.capture3({'ASCLI_HOME' => home, 'ENABLE_COVERAGE' => nil}, RbConfig.ruby, "-I#{root}/lib", '-e', script, '--', *args, '--version-check-days=0')
      expect(status).to(be_success, error)
      loaded = error.split("LOADED\n").last.lines(chomp: true)
      [output, on_use.select { |_, file| loaded.grep(file).any? }.keys]
    end
  end

  it 'does not load a library that the command does not use' do
    expect(run_cold('config', 'echo', '@json:{"a":1}', '--format=json')).to(eq(["{\"a\":1}\n", []]))
  end

  it 'loads the library of a table, and of CSV, when it is used' do
    output, loaded = run_cold('config', 'echo', '@json:{"a":1,"b":2}', '--format=table')
    expect(output).to(match(/a.+1/))
    expect(loaded).to(eq(%w[terminal-table]))
    Dir.mktmpdir do |dir|
      # In a file: on Windows, Ruby cuts an argument at the end of a line
      file = File.join(dir, 'table.csv')
      File.write(file, "a,b\n1,2\n")
      expect(run_cold('config', 'echo', "@csvt:@file:#{file}", '--format=csv')).to(eq(["1,2\n", %w[csv]]))
    end
  end

  it 'loads the library of tables for the help' do
    output, loaded = run_cold('config', '-h')
    expect(output).to(include('OPTIONS: '))
    expect(loaded).to(eq(%w[terminal-table]))
  end
end
