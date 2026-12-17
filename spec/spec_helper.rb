# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'bundler/setup'
# start coverage (if enabled) before any library is loaded, as suite `unit` (see `Aspera::Coverage::UNIT`)
ENV['ENABLE_COVERAGE'] = 'unit' if ENV.key?('ENABLE_COVERAGE')
require_relative '../lib/aspera/coverage'
require 'stringio'

# Plugin folders written by the specs (and by the processes they start) are not writable by the group or others, whatever the umask of the user (e.g. `002`):
# else they are not used (see `BundleRegistry#permission_reason`)
File.umask(0o022)

# Helpers for specs that read the terminal
module TerminalHelpers
  # Simulate a user typing `text` (then Enter) on a terminal in raw mode (hidden input)
  # @param text [String] Characters typed
  def type_on_terminal(text)
    allow($stdin).to(receive(:tty?).and_return(true))
    allow($stdin).to(receive(:raw)) { |&block| block.call(StringIO.new("#{text}\r")) }
  end
end

RSpec.configure do |config|
  config.include(TerminalHelpers)
  config.example_status_persistence_file_path = '.rspec_status'
  config.expect_with(:rspec) { |c| c.syntax = :expect }
  # Random order: an example that depends on the state left by another one fails sooner or later.
  # The seed is displayed: `--seed <SEED>` runs the same order again (then `--bisect` finds the other example), `--order defined` the order of the files.
  config.order = :random
  Kernel.srand(config.seed)
  # States of the process (singletons): an example that changes one does not leave it to the next one
  config.after do
    # Security level set or locked
    Aspera::Cli::Security.instance.reset if defined?(Aspera::Cli::Security)
    # Secret values and keys declared, and option `log_secrets`: else a value that is a secret in one example (e.g. `x`) is hidden in the results of another one
    Aspera::Secret::Hider.instance.send(:initialize) if defined?(Aspera::Secret::Hider)
    # Unicode support forced (option `out`, key `utf8`): else the detection is not run in the next examples
    Aspera::Environment.unicode = nil if defined?(Aspera::Environment)
    # REST settings and callbacks set by a `Runner` (e.g. `spinner_cb`): else the next examples call the formatter, maybe a double, of an ended example
    Aspera::Rest::Parameters.instance.send(:initialize) if defined?(Aspera::Rest::Parameters)
  end
  # Specs create parsers with program name `test`: env vars `TEST_*` (e.g. `TEST_INTERACTIVE` of the integration tests) would be taken as options
  config.around do |example|
    saved = ENV.to_h.select { |name, _| name.start_with?('TEST_') }
    saved.each_key { |name| ENV.delete(name) }
    example.run
  ensure
    saved.each { |name, value| ENV[name] = value }
  end
end
