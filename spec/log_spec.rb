# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/log'
require 'stringio'
require 'securerandom'
require 'base64'
require 'json'

RSpec.describe(Aspera::Log) do
  let(:log) { described_class.instance }

  # Log to a string, restore singleton state afterwards
  around do |example|
    saved = {logger: log.logger, type: log.logger_type, format: log.dump_format}
    begin
      example.run
    ensure
      log.instance_variable_set(:@logger, saved[:logger])
      log.instance_variable_set(:@logger_type, saved[:type])
      log.dump_format = saved[:format]
    end
  end

  let(:output) { StringIO.new }

  before do
    log.instance_variable_set(:@logger, Logger.new(output).extend(Aspera::Log::TraceLevels))
    log.formatter = ->(_s, _d, _p, m) { "#{m}\n" }
  end

  describe '.dump' do
    it 'does nothing when level is not enabled' do
      log.level = :info
      described_class.dump(:obj, {'a' => 1})
      expect(output.string).to(be_empty)
    end

    it 'dumps object or block result as JSON or Ruby' do
      log.level = :debug
      described_class.dump(:obj, {'a' => 1})
      expect(output.string).to(include('(json)Hash=', '"a": 1'))
      log.dump_format = :ruby
      described_class.dump(:blk) { [1] }
      expect(output.string).to(include('(ruby)Array=', '[1]'))
    end

    it 'rejects both object and block' do
      log.level = :debug
      expect { described_class.dump(:x, 1) { 2 } }.to(raise_error(Aspera::AssertError))
    end

    it 'falls back to Ruby format when JSON fails' do
      log.level = :debug
      described_class.dump(:nan, Float::NAN)
      expect(output.string).to(include('NaN'))
    end

    it 'hides secrets' do
      log.level = :debug
      secret = SecureRandom.alphanumeric(12)
      described_class.dump(:obj, {'password' => secret})
      expect(output.string).not_to(include(secret))
    end

    it 'hides secrets by key name in the structure, without modifying it' do
      log.level = :debug
      secret = SecureRandom.alphanumeric(12)
      # An additional key is not known by the patterns applied to text
      key = "k#{SecureRandom.hex(4)}"
      Aspera::Secret::Hider.instance.add_secret_keys([key])
      data = {key => secret, 'list' => [Struct.new(:password).new(secret)]}
      %i[json ruby].each do |format|
        log.dump_format = format
        described_class.dump(:obj, data)
      end
      expect(output.string).not_to(include(secret))
      expect(data[key]).to(eq(secret))
      expect(data['list'].first.password).to(eq(secret))
    ensure
      Aspera::Secret::Hider.instance.instance_variable_get(:@additional_keys).delete(key)
    end

    it 'hides secrets by key name in a serialized structure in a string (e.g. raw HTTP body), whatever the dump format' do
      log.level = :trace1
      secret = SecureRandom.alphanumeric(12)
      body = JSON.generate({'access_token' => secret, 'token_type' => 'bearer'})
      %i[json ruby].each do |format|
        log.dump_format = format
        described_class.dump(:result_data_raw, body, level: :trace1)
      end
      expect(output.string).not_to(include(secret))
      expect(output.string).to(include('access_token', 'bearer'))
      expect(body).to(include(secret))
    end

    it 'shows the values of keys that are not secrets, e.g. token_type of a token response' do
      log.level = :debug
      secret = SecureRandom.alphanumeric(12)
      described_class.dump(:result_data, {'access_token' => secret, 'token_type' => 'bearer', 'expires_in' => 3600})
      expect(output.string).not_to(include(secret))
      expect(output.string).to(include('"access_token": "', '"token_type": "bearer"'))
    end

    it 'hides a structure encoded in base64 JSON with a secret in a URL query of a value, e.g. the context of a public link' do
      log.level = :debug
      context = Base64.strict_encode64(JSON.generate({'type' => 'external_upload_to_user', 'passcode' => SecureRandom.alphanumeric(12)}))
      data = {'access_url' => "https://host/aspera/faspex/public/send?context=#{context}"}
      described_class.dump(:result_data, data)
      expect(output.string).not_to(include(context.delete('=')))
      expect(output.string).to(include('"access_url": "https://host/aspera/faspex/public/send?context='))
      expect(data['access_url']).to(include(context))
    end

    it 'hides the token and signature of a signed link in an HTML body, and keeps the rest of the link, whatever the dump format' do
      log.level = :debug
      # Fictitious signed link: `.../Xb.<TOKEN>/.../XZ.<SIGNATURE>/<FILE>`
      token = "#{SecureRandom.urlsafe_base64(42)}x7Q"
      signature = "#{SecureRandom.alphanumeric(29)}a1B"
      body = %Q(<a href="https://dl.example.com/sdfdl/v2/Xa.2/Xb.#{token}/Xg.14170963/XZ.#{signature}/Product_V4.4.x_for_Linux.pdf">file</a>)
      %i[json ruby].each do |format|
        log.dump_format = format
        described_class.dump(:result_data, body)
      end
      expect(output.string).not_to(include(token, signature))
      marker = Aspera::Secret::Hider.instance.hidden_marker
      expect(output.string.scan("https://dl.example.com/sdfdl/v2/Xa.2/#{marker}/Xg.14170963/#{marker}/Product_V4.4.x_for_Linux.pdf").size).to(eq(2))
    end

    it 'shows secrets when log_secrets is set' do
      log.level = :debug
      secret = SecureRandom.alphanumeric(12)
      Aspera::Secret::Hider.instance.log_secrets = true
      described_class.dump(:obj, {'password' => secret})
      expect(output.string).to(include(secret))
    ensure
      Aspera::Secret::Hider.instance.log_secrets = false
    end
  end

  it 'captures stderr at debug level' do
    log.level = :debug
    described_class.capture_stderr { $stderr.print('from stderr') }
    expect(output.string).to(include('from stderr'))
  end

  describe '#formatter=' do
    it 'accepts formatter names' do
      log.formatter = 'standard'
      log.logger.warn('msg')
      expect(output.string).to(match(/WARN -- : msg/))
    end

    it 'rejects unknown formatters' do
      expect { log.formatter = 'nope' }.to(raise_error(Aspera::Error, /Unknown formatter/))
      expect { log.formatter = 1 }.to(raise_error(Aspera::Error, /must be a String/))
    end
  end

  it 'sets and reads level' do
    log.level = :trace1
    expect(log.level).to(eq(:trace1))
    expect { log.level = :bad }.to(raise_error(Aspera::AssertError))
  end

  it 'changes logger type keeping level' do
    log.level = :warn
    log.logger_type = :stdout
    expect(log.logger_type).to(eq(:stdout))
    expect(log.level).to(eq(:warn))
    expect { log.logger_type = :bad }.to(raise_error(Aspera::InternalError))
  end

  describe 'labels and levels of the loggers of the library' do
    let(:labels) { [] }

    before { log.formatter = ->(severity, _time, _program, message) { labels.push(severity) && "#{message}\n" } }

    it 'gives the severity as text to the formatter, as Ruby does, also for the trace levels' do
      log.level = :trace2
      %i[trace2 trace1 debug info warn error fatal unknown].each { |level| log.logger.public_send(level, 'message') }
      expect(labels).to(eq(%w[TRACE2 TRACE1 DEBUG INFO WARN ERROR FATAL ANY]))
    end

    it 'accepts a program name and a block, as Ruby does' do
      log.level = :trace1
      log.logger.trace1('Program') { 'trace message' }
      log.logger.info('Program') { 'message' }
      expect(output.string).to(eq("trace message\nmessage\n"))
    end

    it 'enables the levels from the one that is set' do
      log.logger.trace1!
      expect(log.level).to(eq(:trace1))
      expect([log.logger.trace2?, log.logger.trace1?, log.logger.debug?]).to(eq([false, true, true]))
    end

    it 'does not add the trace levels to the other loggers' do
      expect(Logger.new(output)).not_to(respond_to(:trace1))
      expect(Logger::Severity.constants.grep(/TRACE/)).to(be_empty)
    end

    it 'has the pre-defined formatters for all levels' do
      Aspera::Log::LEVELS.each do |level|
        output.truncate(0)
        log.formatter = 'default'
        log.level = :trace2
        log.logger.public_send(level, 'message')
        # With or without colors
        expect(output.string.gsub(/\e\[[0-9;]*m/, '')).to(match(/#{described_class.short_levl(level.to_s.upcase)} message\n\z/))
      end
    end
  end

  describe 'syslog' do
    # What `Syslog.open` returns
    let(:syslog) { Struct.new(:lines, :facility) { def log(*args) = lines.push(args) }.new([], 0) }

    around do |example|
      begin
        require 'syslog/logger'
      rescue LoadError, NotImplementedError
        skip('syslog is not available')
      end
      saved = Syslog::Logger.class_variable_defined?(:@@syslog) ? Syslog::Logger.syslog : nil
      Syslog::Logger.syslog = syslog
      example.run
    ensure
      Syslog::Logger.syslog = saved if defined?(Syslog::Logger)
    end

    it 'has the trace levels, sent as DEBUG, without a change of the class' do
      map = Syslog::Logger::LEVEL_MAP.dup
      log.level = :trace1
      log.logger_type = :syslog
      log.logger.trace2('hidden')
      log.logger.trace1('one')
      log.logger.trace1 { 'two' }
      log.logger.debug('three')
      log.logger.error('four')
      expect(syslog.lines.map(&:last)).to(eq(%w[one two three four]))
      debug = Syslog::LOG_DEBUG | Syslog::LOG_LOCAL2
      expect(syslog.lines.map(&:first)).to(eq([debug, debug, debug, Syslog::LOG_WARNING | Syslog::LOG_LOCAL2]))
      expect(Syslog::Logger::LEVEL_MAP).to(eq(map))
      expect(Syslog::Logger.method_defined?(:trace1)).to(be(false))
    end

    it 'hides secrets, and accepts the parameters of Logger#add' do
      secret = SecureRandom.alphanumeric(12)
      log.logger_type = :syslog
      log.logger.add(Logger::WARN, nil, 'as message')
      log.logger.add(nil, 'unknown')
      log.logger.add(Logger::WARN)
      log.logger.warn("password=#{secret}")
      expect(syslog.lines.map(&:last)).to(match(['as message', 'unknown', 'nil', a_string_starting_with('password=')]))
      expect(syslog.lines.last.last).not_to(include(secret))
    end
  end

  describe '#logger= (logger of a host application)' do
    let(:secret) { SecureRandom.alphanumeric(12) }
    let(:host) { Logger.new(output, level: Logger::DEBUG, formatter: ->(severity, _time, program, message) { "#{severity} #{program.inspect} #{message}\n" }) }

    before { log.logger = host }

    it 'keeps the logger of the application as it is' do
      before = [host.level, host.formatter]
      log.level = :trace2
      log.level = :error
      log.logger.close
      expect([host.level, host.formatter]).to(eq(before))
      host.info('still open')
      expect(output.string).to(include('still open'))
      expect { log.formatter = 'standard' }.to(raise_error(Aspera::Error, /logger of the application/))
    end

    it 'hides secrets in lines, blocks, exceptions, other objects and raw text' do
      logger = log.logger
      logger.info("password=#{secret}")
      logger.warn { %Q({"token": "#{secret}"}) }
      logger.error(RuntimeError.new("refused: password=#{secret}"))
      logger.debug({'token' => secret})
      logger << "password=#{secret}"
      expect(output.string.scan(Aspera::Secret::Hider.instance.hidden_marker).length).to(eq(5))
      expect(output.string).to(include('INFO', 'WARN', 'ERROR', 'DEBUG', 'RuntimeError'))
      expect(output.string).not_to(include(secret))
    end

    it 'shows secrets when log_secrets is set' do
      Aspera::Secret::Hider.instance.log_secrets = true
      log.logger.info("password=#{secret}")
      expect(output.string).to(include(secret))
    ensure
      Aspera::Secret::Hider.instance.log_secrets = false
    end

    it 'follows the level of the application' do
      host.level = Logger::WARN
      expect(log.level).to(eq(:warn))
      expect(log.logger.info?).to(be(false))
      log.logger.info { raise 'not evaluated' }
      host.level = Logger::INFO
      log.logger.info('now')
      expect(output.string).to(eq("INFO nil now\n"))
    end

    it 'has its own level, not lower than the one of the application' do
      log.level = :error
      log.logger.warn('hidden')
      host.level = Logger::FATAL
      log.logger.error('hidden')
      expect(output.string).to(be_empty)
    end

    it 'sends the trace levels as DEBUG, only if enabled' do
      log.logger.trace1('hidden')
      expect(output.string).to(be_empty)
      log.level = :trace1
      log.logger.trace1('shown')
      log.logger.trace2('hidden')
      expect(output.string).to(eq("DEBUG nil shown\n"))
      host.level = Logger::INFO
      expect(log.logger.trace1?).to(be(false))
    end

    it 'accepts the parameters of Logger#add' do
      log.logger.add(Logger::INFO) { 'block' }
      log.logger.add(Logger::INFO, nil, 'as message')
      log.logger.add(Logger::INFO, 'message', 'Program')
      expect(output.string.lines(chomp: true)).to(eq(['INFO nil block', 'INFO nil as message', 'INFO "Program" message']))
      # No severity: unknown, the highest
      host.level = Logger::FATAL
      log.logger.add(nil, 'unknown')
      expect(output.string).to(end_with(" nil unknown\n"))
    end

    it 'is not wrapped twice' do
      current = log.logger
      log.logger = current
      expect(log.logger).to(be(current))
      expect { log.logger = 'text' }.to(raise_error(Aspera::AssertError, /not a logger/))
    end
  end

  describe 'status line' do
    let(:terminal) { StringIO.new.tap { |io| io.define_singleton_method(:tty?) { true } } }
    let(:status_line) { double('status_line') }

    around do |example|
      saved_stderr = $stderr
      $stderr = terminal
      example.run
    ensure
      $stderr = saved_stderr
      log.status_line = nil
    end

    it 'is suspended while a log line is written on a terminal' do
      log.logger_type = :stderr
      log.status_line = status_line
      expect(status_line).to(receive(:suspend)) do |&block|
        terminal.write('[cleared]')
        block.call
      end
      log.logger.warn('message')
      expect(terminal.string).to(match(/^\[cleared\].*message\n$/))
    end

    it 'is not suspended when output is not a terminal' do
      terminal.define_singleton_method(:tty?) { false }
      log.logger_type = :stderr
      log.status_line = status_line
      expect(status_line).not_to(receive(:suspend))
      log.logger.warn('message')
      expect(terminal.string).to(include('message'))
    end
  end

  describe '.caller_method' do
    # Named class to get a meaningful caller
    module LogSpecOuter
      class Inner
        def run(logger) = logger.info('x')
      end
    end

    it 'returns class and method calling the logger' do
      logger = Logger.new(output, formatter: ->(_s, _d, _p, m) { "#{described_class.caller_method}:#{m}\n" })
      LogSpecOuter::Inner.new.run(logger)
      expect(output.string).to(match(/(LogSpecOuter::Inner\.)?run:x/))
    end

    it 'returns placeholder outside of logger' do
      expect(described_class.caller_method).to(eq('???'))
    end
  end
end
