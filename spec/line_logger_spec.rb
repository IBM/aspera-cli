# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/line_logger'
require 'logger'
require 'net/http'
require 'securerandom'
require 'stringio'
require 'webrick'

RSpec.describe(Aspera::LineLogger) do
  let(:log) { Aspera::Log.instance }
  let(:output) { StringIO.new }

  around do |example|
    saved_logger = log.logger
    log.instance_variable_set(:@logger, Logger.new(output).extend(Aspera::Log::TraceLevels))
    log.formatter = ->(_s, _d, _p, m) { "#{m}\n" }
    log.level = :trace2
    example.run
  ensure
    log.instance_variable_set(:@logger, saved_logger)
  end

  it 'hides in the debug output of Net::HTTP the values of cookies, and the code of a redirect URL' do
    # Values of secrets are generated, none in source
    cookies = %w[token refresh session].to_h { |k| [k, SecureRandom.alphanumeric(16)] }
    code = SecureRandom.alphanumeric(16)
    server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    server.mount_proc('/login') do |_req, res|
      res.status = 302
      res['Location'] = "https://127.0.0.1/callback?code=#{code}&state=s1"
      res['Set-Cookie'] = "session_id=#{cookies['session']}; Path=/; HttpOnly"
    end
    thread = Thread.new { server.start }
    sleep(0.01) until server.status.eql?(:Running)
    http = Net::HTTP.new('127.0.0.1', server.config[:Port])
    http.set_debug_output(described_class.new(:trace2))
    response = http.request(Net::HTTP::Get.new('/login', 'Cookie' => "aoc.token=#{cookies['token']}; aoc.refresh=#{cookies['refresh']}; lang=en"))
    expect(response['Location']).to(include(code))
    [code, *cookies.values].each { |value| expect(output.string).not_to(include(value)) }
    expect(output.string).to(include('Cookie: aoc.token=', '; aoc.refresh=', '; lang=', 'Set-Cookie: session_id=', '; Path=/; HttpOnly', 'Location: https://127.0.0.1/callback?code=', '&state=s1'))
  ensure
    server&.shutdown
    thread&.join
  end

  # Starts a local HTTP server with the given handlers (path => proc), yields its port
  def with_server(handlers)
    server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
    handlers.each { |path, handler| server.mount_proc(path, &handler) }
    thread = Thread.new { server.start }
    sleep(0.01) until server.status.eql?(:Running)
    yield(server.config[:Port])
  ensure
    server&.shutdown
    thread&.join
  end

  # @return [Net::HTTP] New session to the local server, with its debug output to a new logger, as `ascli` at level trace2
  def session(port)
    Net::HTTP.new('127.0.0.1', port).tap { |http| http.set_debug_output(described_class.new(:trace2)) }
  end

  it 'hides a secret of a JSON body cut across the chunks of a response' do
    token = SecureRandom.alphanumeric(40)
    handler = lambda do |_req, res|
      res['Content-Type'] = 'application/json'
      res.chunked = true
      # Each write is a chunk: the value is cut between two chunks, so between two reads of the client
      res.body = proc do |out|
        out.write(%Q([{"access_token":"#{token[0, 20]}))
        out.write(%Q(#{token[20..]}","name":"n1"}]))
      end
    end
    with_server('/tokens' => handler) do |port|
      expect(JSON.parse(session(port).request(Net::HTTP::Get.new('/tokens')).body).first['access_token']).to(eq(token))
    end
    expect(output.string).not_to(include(token[0, 20], token[20..]))
    expect(output.string).to(include('[{\"access_token\":\"', '\",\"name\":\"n1\"}]', '-> "0\r\n"', 'Conn close'))
  end

  it 'hides a secret of a body cut across reads, and keeps the lines of the dump in order' do
    # Debug output of Net::HTTP for a body read in two parts (e.g. TLS records): `<SECRET>` cut between them
    secret = SecureRandom.alphanumeric(40)
    body = %Q({"name":"n1","client_secret":"#{secret}","id":"i1"})
    cut = body.index(secret) + 10
    logger = described_class.new(:trace2)
    lines = [
      %Q(-> "HTTP/1.1 200 OK\\r\\n"), %Q(-> "Content-Type: application/json\\r\\n"), %Q(-> "Content-Length: #{body.size}\\r\\n"), %Q(-> "\\r\\n"),
      "reading #{body.size} bytes...", %Q(-> #{body[0, cut].dump}), %Q(-> #{body[cut..].dump}), "read #{body.size} bytes", 'Conn keep-alive'
    ]
    # Net::HTTP writes a line in one or several parts
    lines.each { |line| line.chars.each_slice(30) { |part| logger << part.join } && logger << "\n" }
    logged = output.string.lines.map(&:chomp)
    expect(output.string).not_to(include(secret[0, 10], secret[10..]))
    expect(logged.size).to(eq(lines.size))
    expect(logged.first(5)).to(eq(lines.first(5)))
    expect(logged.last(2)).to(eq(lines.last(2)))
    expect(logged[5]).to(start_with('-> "{\"name\":\"n1\",\"client_secret\":\"'))
    expect(logged[6]).to(end_with('\",\"id\":\"i1\"}"'))
  end

  it 'logs as read a binary body, not valid UTF-8' do
    body = "\xFF\xD8\xFF\xE0\x00\x10JFIF\xFE".b
    logger = described_class.new(:trace2)
    lines = [
      %Q(-> "HTTP/1.1 200 OK\\r\\n"), %Q(-> "Content-Type: image/jpeg\\r\\n"), %Q(-> "Content-Length: #{body.bytesize}\\r\\n"), %Q(-> "\\r\\n"),
      "reading #{body.bytesize} bytes...", "-> #{body.dump}", "read #{body.bytesize} bytes", 'Conn keep-alive'
    ]
    lines.each { |line| logger << "#{line}\n" }
    expect(output.string.lines.map(&:chomp)).to(eq(lines))
  end

  it 'hides a secret of a body where a character is cut between two reads, and keeps the bytes of the character' do
    secret = SecureRandom.alphanumeric(40)
    body = %Q({"name":"é","client_secret":"#{secret}"}).b
    cut = body.index("\xC3".b) + 1
    logger = described_class.new(:trace2)
    [
      %Q(-> "HTTP/1.1 200 OK\\r\\n"), %Q(-> "Content-Type: application/json\\r\\n"), %Q(-> "Content-Length: #{body.bytesize}\\r\\n"), %Q(-> "\\r\\n"),
      "reading #{body.bytesize} bytes...", "-> #{body.byteslice(0, cut).dump}", "-> #{body.byteslice(cut..).dump}", "read #{body.bytesize} bytes", 'Conn keep-alive'
    ].each { |line| logger << "#{line}\n" }
    expect(output.string).not_to(include(secret))
    expect(output.string).to(include('\xC3"', '-> "\xA9'))
  end

  it 'hides the token of a signed link in an HTML body cut across reads, and keeps the rest of the link' do
    # Fictitious signed link: `.../Xb.<TOKEN>/<FILE>`, the token cut between two reads
    token = "#{SecureRandom.urlsafe_base64(42)}x7Q"
    body = %Q(<a href="https://dl.example.com/sdfdl/v2/Xa.2/Xb.#{token}/Product_V4.4.x_for_Linux.pdf">file</a>)
    cut = body.index(token) + 20
    logger = described_class.new(:trace2)
    [
      %Q(-> "HTTP/1.1 200 OK\\r\\n"), %Q(-> "Content-Type: text/html; charset=UTF-8\\r\\n"), %Q(-> "Content-Length: #{body.size}\\r\\n"), %Q(-> "\\r\\n"),
      "reading #{body.size} bytes...", %Q(-> #{body[0, cut].dump}), %Q(-> #{body[cut..].dump}), "read #{body.size} bytes", 'Conn keep-alive'
    ].each { |line| logger << "#{line}\n" }
    expect(output.string).not_to(include(token[0, 20], token[20..]))
    marker = Aspera::Secret::Hider.instance.hidden_marker
    expect(output.string).to(include(%Q(-> "<a href=\\"https://dl.example.com/sdfdl/v2/Xa.2/#{marker}"), %Q(-> "#{marker}/Product_V4.4.x_for_Linux.pdf\\">file</a>")))
  end

  it 'hides a token in the path of a redirect URL, also in the next request to it, and keeps ordinary paths' do
    # Signed URL with its token in the path (e.g. download URL of a cloud storage): `/d/1/<TOKEN>/download`
    token = SecureRandom.urlsafe_base64(300)
    redirect = ->(res, location) { res.set_redirect(WEBrick::HTTPStatus::Found, location) }
    with_server(
      '/files' => ->(req, res) { redirect.call(res, "http://127.0.0.1:#{req.port}/d/1/#{token}/download") },
      '/items' => ->(req, res) { redirect.call(res, "http://127.0.0.1:#{req.port}/files/#{SecureRandom.uuid}/report_of_the_quarter.pdf?version=2") },
      '/d/1' => ->(_req, res) { res.body = 'content' }
    ) do |port|
      location = session(port).request(Net::HTTP::Get.new('/files/1/content'))['Location']
      expect(location).to(include(token))
      # A new session, as a call to another URL
      expect(session(port).request(Net::HTTP::Get.new(URI.parse(location).path)).body).to(eq('content'))
      session(port).request(Net::HTTP::Get.new('/items/1'))
    end
    expect(output.string).not_to(include(token[0, 16]))
    expect(output.string).to(include('Location: http://127.0.0.1:', '/d/1/', 'GET /d/1/', '/download HTTP/1.1', '/report_of_the_quarter.pdf?version=2'))
    expect(output.string).to(match(%r{/files/\h{8}-\h{4}-\h{4}-\h{4}-\h{12}/report}))
  end
end
