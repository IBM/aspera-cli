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
require 'securerandom'
require 'shellwords'
require 'stringio'
require 'webrick'
require 'webrick/https'

# Classes of Ruby, shared with the application
SHARED = [Hash, String, Array, Symbol, Object, Kernel, Module, NilClass, Integer, Proc, Net::HTTP, OpenSSL::SSL::SSLContext, Logger, Logger::Formatter, Logger::Severity].freeze
PASSWORD = SecureRandom.alphanumeric(20)

# @return [Hash{String => Object}] Location of each method of the shared classes, and their ancestors
def shared_state
  SHARED.each_with_object({}) do |mod, state|
    (mod.instance_methods(false) + mod.private_instance_methods(false)).each { |name| state["#{mod}##{name}"] = mod.instance_method(name).source_location }
    mod.singleton_methods(false).each do |name|
      state["#{mod}.#{name}"] = mod.method(name).source_location
    rescue NameError
      # JRuby also lists the methods that are undefined, e.g. `Integer.new`
      state["#{mod}.#{name}"] = 'undefined'
    end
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
# @param options [Hash] Options of the server, e.g. TLS
# @yieldparam url [String] Base URL
def with_server(**options)
  tokens = []
  server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [], **options)
  server.mount_proc('/auth/token') { |_req, res| res.body = JSON.generate(access_token: "token#{tokens.push(1).length}", expires_in: 3600) }
  server.mount_proc('/api') { |req, res| res.body = JSON.generate(authorization: req['Authorization']) }
  server.config[:RequestCallback] = lambda do |_req, res|
    res['Content-Type'] = 'application/json'
    # A kept-alive connection delays the shutdown of the server
    res.keep_alive = false
  end
  thread = Thread.new { server.start }
  sleep(0.01) until server.status.eql?(:Running)
  yield("#{options[:SSLEnable] ? 'https' : 'http'}://127.0.0.1:#{server.config[:Port]}")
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

# A server with a self-signed certificate, called at the same time by two clients: one does not validate it, the other one has the default settings
# @return [Hash{String => Array<String>}] Results of the calls of each client
def tls_results
  key = OpenSSL::PKey::RSA.new(2048)
  certificate = OpenSSL::X509::Certificate.new
  certificate.version = 2
  certificate.serial = 1
  certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse('/CN=127.0.0.1')
  certificate.public_key = key.public_key
  certificate.not_before = Time.now - 60
  certificate.not_after = Time.now + 3600
  certificate.sign(key, OpenSSL::Digest.new('SHA256'))
  with_server(SSLEnable: true, SSLCertificate: certificate, SSLPrivateKey: key) do |url|
    settings = {'insecure' => {session: {tls: {insecure: true}}}, 'default' => {}}
    settings.transform_values do |parameters|
      Thread.new do
        Array.new(3) do
          # A new client: a new connection
          Aspera::Rest::Client.new(base_url: "#{url}/api", **parameters).read('x')
          'accepted'
        rescue OpenSSL::SSL::SSLError
          'refused'
        end
      end
    end.transform_values(&:value)
  end
end

# Lines of the library in the logger of the application, as Rails makes it: broadcast to two outputs, one with tags
# @return [Hash{String => Object}] What the outputs have
def logger_results
  outputs = Array.new(2) { StringIO.new }
  loggers = outputs.map { |output| ActiveSupport::Logger.new(output) }
  application = ActiveSupport::BroadcastLogger.new(ActiveSupport::TaggedLogging.new(loggers.first), loggers.last)
  settings = -> { loggers.map { |logger| [logger.level, logger.formatter] } }
  initial = settings.call
  Aspera::Log.instance.logger = application
  application.tagged('job1') do
    Aspera::Log.log.info("password=#{PASSWORD}")
    Aspera::Log.log.error(RuntimeError.new("password=#{PASSWORD}"))
    Aspera::Log.dump(:data, {'password' => PASSWORD, 'name' => 'visible'})
    Aspera::Log.log.trace1('trace not enabled')
  end
  texts = outputs.map(&:string)
  parts = ['password=', 'RuntimeError', 'visible', 'trace not enabled']
  {
    secret_shown: texts.map { |text| text.include?(PASSWORD) },
    lines:        texts.map { |text| parts.select { |part| text.include?(part) } },
    tagged:       texts.map { |text| text.include?('[job1]') },
    unchanged:    settings.call == initial
  }
end

before = {state: shared_state, line: other_logger_line}
$LOAD_PATH.unshift(File.expand_path('../../../lib', __dir__))
require 'aspera/plugins/faspex5/packages'
require 'aspera/plugins/aoc/api'
require 'aspera/plugins/node/api'
# A refused certificate is not a temporary error
Aspera::Rest::Parameters.instance.retry_max = 0
state = shared_state
result = {
  changed:           state.keys.reject { |name| before[:state].key?(name) && before[:state][name] == state[name] },
  deep_merge:        {a: 1}.deep_merge({a: 2}) { |_key, one, two| one + two },
  authorizations:    authorizations,
  tls:               tls_results,
  logger:            logger_results,
  other_logger_same: other_logger_line == before[:line],
  cli_files:         $LOADED_FEATURES.filter_map { |path| path[%r{/lib/aspera/(cli/.*)}, 1] }.sort
}
puts JSON.generate(result)
