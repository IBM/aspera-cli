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

# Local server of the application: `/auth/token` gives a new token for each request, `/api/<PATH>` the header `Authorization` received
# @yieldparam url [String] Base URL
def with_server
  tokens = []
  server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
  server.mount_proc('/auth/token') { |_req, res| res.body = JSON.generate(access_token: "token#{tokens.push(1).length}", expires_in: 3600) }
  server.mount_proc('/api') { |req, res| res.body = JSON.generate(authorization: req['Authorization']) }
  server.config[:RequestCallback] = lambda do |_req, res|
    res['Content-Type'] = 'application/json'
    # A kept-alive connection delays the shutdown of the server
    res.keep_alive = false
  end
  thread = Thread.new { server.start }
  sleep(0.01) until server.status.eql?(:Running)
  yield("http://127.0.0.1:#{server.config[:Port]}")
ensure
  server&.shutdown
  thread&.join
end

# Two threads, each one with its client for the same user (same key), then a client with another key: nothing configured in the library
# @return [Array<String>] Authorization received by the server for each call
def authorizations
  with_server do |url|
    client = lambda do |key|
      Aspera::Rest::Client.new(base_url: "#{url}/api", auth: {type: :oauth2, grant_method: :jwt, base_url: "#{url}/auth", payload: {sub: 'user'}, private_key_obj: key})
    end
    key = OpenSSL::PKey::RSA.new(2048)
    first = client.call(key).read('first')['authorization']
    others = Array.new(2) { Thread.new { client.call(key).then { |api| Array.new(2) { api.read('other')['authorization'] } } } }
    [first, *others.flat_map(&:value), client.call(OpenSSL::PKey::RSA.new(2048)).read('last')['authorization']]
  end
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
  authorizations:    authorizations,
  other_logger_same: other_logger_line == before[:line],
  cli_files:         $LOADED_FEATURES.filter_map { |path| path[%r{/lib/aspera/(cli/.*)}, 1] }.sort
}
puts JSON.generate(result)
