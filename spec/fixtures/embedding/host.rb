# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Application that uses the library without the CLI, with Rails in the same process (e.g. Orchestrator): run by `spec/embedding_spec.rb` in its own process.
# Prints one JSON object: what it observed, checked by the spec.

require 'active_support/all'
require 'json'
require 'net/http'
require 'openssl'
require 'pp'
require 'shellwords'
require 'stringio'
require 'webrick'
require 'webrick/https'

# Classes of Ruby, shared with the application
SHARED = [Hash, String, Array, Symbol, Object, Kernel, Module, NilClass, Integer, Proc, Net::HTTP, OpenSSL::SSL::SSLContext, Logger, Logger::Formatter, Logger::Severity].freeze

# @return [Hash{String => Object}] Location of each method of the shared classes, and their ancestors
def shared_state
  SHARED.each_with_object({}) do |mod, state|
    (mod.instance_methods(false) + mod.private_instance_methods(false)).each { |name| state["#{mod}##{name}"] = mod.instance_method(name).source_location }
    mod.singleton_methods(false).each { |name| state["#{mod}.#{name}"] = mod.method(name).source_location }
    state["#{mod} ancestors"] = mod.ancestors.map(&:to_s)
  end
end

# @return [Array] What a logger of the application, that is not given to the library, writes
def other_logger_line
  line = nil
  logger = Logger.new(StringIO.new, formatter: ->(severity, _time, program, message) { (line = [severity, program, message]).to_s })
  logger.info('Program') { 'message' }
  line
end

before = {state: shared_state, line: other_logger_line}
$LOAD_PATH.unshift(File.expand_path('../../../lib', __dir__))
require 'aspera/plugins/faspex5/api'
require 'aspera/plugins/aoc/api'
require 'aspera/plugins/node/api'
state = shared_state
result = {
  changed:           state.keys.reject { |name| before[:state].key?(name) && before[:state][name] == state[name] },
  deep_merge:        {a: 1}.deep_merge({a: 2}) { |_key, one, two| one + two },
  other_logger_same: other_logger_line == before[:line],
  cli_files:         $LOADED_FEATURES.filter_map { |path| path[%r{/lib/aspera/(cli/.*)}, 1] }.sort
}
puts JSON.generate(result)
