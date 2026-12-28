# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Local servers and certificates for the specs of the CyberArk stores: all secrets and keys are generated.

require 'webrick'
require 'webrick/https'
require 'openssl'
require 'json'
require 'base64'
require 'securerandom'
require 'stringio'
require_relative '../../../lib/aspera/log'
require_relative '../../../lib/aspera/rest'
require_relative '../../../lib/aspera/line_logger'

module CyberarkHelper
  # Certificate authority of a test
  class Authority
    attr_reader :certificate

    def initialize
      @key = OpenSSL::PKey::RSA.new(2048)
      @certificate = sign('/CN=test-ca', @key, 'basicConstraints' => 'CA:TRUE', 'keyUsage' => 'keyCertSign,cRLSign')
    end

    # @return [Array] Certificate and private key
    def issue(name, extensions = {})
      key = OpenSSL::PKey::RSA.new(2048)
      [sign("/CN=#{name}", key, extensions), key]
    end

    private

    def sign(subject, key, extensions)
      cert = OpenSSL::X509::Certificate.new
      cert.version = 2
      cert.serial = SecureRandom.random_number(2**64)
      cert.subject = OpenSSL::X509::Name.parse(subject)
      cert.issuer = @certificate.nil? ? cert.subject : @certificate.subject
      cert.public_key = key.public_key
      cert.not_before = Time.now - 60
      cert.not_after = Time.now + 3600
      factory = OpenSSL::X509::ExtensionFactory.new(@certificate || cert, cert)
      extensions.each { |name, value| cert.add_extension(factory.create_extension(name, value, name.end_with?('sConstraints'))) }
      cert.sign(@key, OpenSSL::Digest.new('SHA256'))
    end
  end

  # Starts a server on this computer during the block
  # @param options [Hash] Options of WEBrick, e.g. TLS
  # @yieldparam port     [Integer]
  # @yieldparam requests [Array<Hash>] Requests received: `method`, `uri`, `header`, `body`, `client` (subject of client certificate)
  def with_server(answer, options = {})
    requests = []
    ready = Queue.new
    server = WEBrick::HTTPServer.new({BindAddress: '127.0.0.1', Port: 0, Logger: WEBrick::Log.new(StringIO.new), AccessLog: [], StartCallback: -> { ready.push(true) }}.merge(options))
    server.mount_proc('/') do |request, response|
      received = {method: request.request_method, uri: request.unparsed_uri, header: request.header.transform_values(&:first), body: request.body, client: request.client_cert&.subject.to_s}
      requests.push(received)
      response.status, response['Content-Type'], response.body = answer.call(received)
    end
    thread = Thread.new { server.start }
    ready.pop
    yield(server.config[:Port], requests)
  ensure
    server&.shutdown
    thread&.join
  end

  # @yield With the most detailed logs, as `ascli` at level trace2, and without hiding of secrets: they shall not be logged at all
  # @return [String] Logs of the block
  def full_logs
    output = StringIO.new
    log = Aspera::Log.instance
    hider = Aspera::Secret::Hider.instance
    parameters = Aspera::Rest::Parameters.instance
    saved = [log.logger, hider.log_secrets, parameters.session_cb]
    log.instance_variable_set(:@logger, Logger.new(output).extend(Aspera::Log::TraceLevels))
    log.formatter = ->(_severity, _time, _program, message) { "#{message}\n" }
    log.level = :trace2
    hider.log_secrets = true
    parameters.session_cb = ->(http) { http.set_debug_output(Aspera::LineLogger.new(:trace2)) }
    yield
    output.string
  ensure
    hider.log_secrets = saved[1]
    parameters.session_cb = saved[2]
    log.instance_variable_set(:@logger, saved[0])
  end

  def ref(path, field = nil) = Aspera::Secret.parse_reference(Aspera::Secret.reference_text(store: 's', path: path, field: field))
end
