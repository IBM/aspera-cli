# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'
require_relative 'secret/hider'
require_relative 'rainbow'
require 'logger'
require 'pp'
require 'json'
require 'singleton'
require 'stringio'
using Rainbow

module Aspera
  # Singleton object for logging
  #
  # @!method self.instance
  #   Returns the singleton instance of Log
  #   @return [Log] the singleton instance
  class Log
    include Singleton

    # Where logs are sent to
    LOG_TYPES = %i[stderr stdout syslog].freeze

    # Severity of each level, lowest first: those of `::Logger`, and two trace levels below `debug`
    SEVERITIES = {
      trace2:  -2,
      trace1:  -1,
      debug:   ::Logger::DEBUG,
      info:    ::Logger::INFO,
      warn:    ::Logger::WARN,
      error:   ::Logger::ERROR,
      fatal:   ::Logger::FATAL,
      unknown: ::Logger::UNKNOWN
    }.freeze
    # Names of the levels, lowest first
    LEVELS = SEVERITIES.keys.freeze

    # The trace levels, for one logger (`logger.extend(TraceLevels)`): the class `::Logger`, shared with the application that uses the library, is not modified.
    # The other levels are those of the logger.
    module TraceLevels
      # Label of the trace levels in a line: `::Logger` has none for a negative severity
      LABELS = SEVERITIES.select { |_, severity| severity.negative? }.to_h { |name, severity| [severity, name.to_s.upcase.freeze] }.freeze
      private_constant :LABELS

      SEVERITIES.each do |name, severity|
        next unless severity.negative?
        # Same parameters as the methods of the other levels, e.g. `Logger#debug`
        define_method(name) { |progname = nil, &block| add(severity, nil, progname, &block) }
        define_method(:"#{name}?") { level <= severity }
        define_method(:"#{name}!") { self.level = severity }
      end

      private

      # @param severity [Integer] Severity
      # @return [String] Label of the severity in a line
      def format_severity(severity) = LABELS.fetch(severity) { super }
    end

    # For `Syslog::Logger`, which has a fixed list of severities: the trace levels are sent with severity `DEBUG`
    module SyslogSeverities
      # Same parameters as `Logger#add`
      # @return [true]
      def add(severity, message = nil, progname = nil)
        severity ||= ::Logger::UNKNOWN
        return true if severity < level
        if message.nil?
          if block_given?
            message = yield
          else
            message = progname
            progname = nil
          end
        end
        # Without message, `Syslog::Logger` expects a block
        super([severity, ::Logger::DEBUG].max, message.nil? ? 'nil' : message, progname)
      end
    end
    private_constant :SyslogSeverities

    # Logger device for a terminal: the status line (e.g. progress bar) is suspended while a log line is written
    class TerminalDevice
      # @param io [IO] Output stream
      def initialize(io)
        @io = io
      end

      # Called by `Logger`
      # @param message [String] Formatted log line
      def write(message)
        status_line = Log.instance.status_line if @io.tty?
        return @io.write(message) if status_line.nil?
        status_line.suspend { @io.write(message) }
      end

      # Standard streams are not closed
      def close; end
    end

    # Logger of the library when the lines go to the logger of a host application (see Log#logger=), which is not modified:
    # - secrets are hidden in the lines, whatever its formatter does (e.g. tagged or broadcast logging)
    # - the trace levels, that it does not know, are sent with severity `DEBUG`
    class HostLogger < ::Logger
      include TraceLevels

      # @param host [Logger] Logger of the application
      def initialize(host)
        super(nil)
        @host = host
      end

      # The trace levels are only enabled by the level of this logger (default: `DEBUG`): they are not levels of the application
      # @return [Integer] Level of this logger, or the one of the application if it is higher
      def level
        [super, (@host.level if @host.level > DEBUG)].compact.max
      end

      # Same parameters as `Logger#add`
      # @return [true]
      def add(severity, message = nil, progname = nil)
        severity ||= UNKNOWN
        return true if severity < level
        if message.nil?
          if block_given?
            message = yield
          else
            message = progname
            progname = nil
          end
        end
        @host.add([severity, DEBUG].max, text_of(message), progname)
        true
      end
      alias_method :log, :add

      # @param message [String] Text, sent without severity
      # @return [self]
      def <<(message)
        @host << text_of(message)
        self
      end

      # The logger of the application is not closed
      def close; end

      private

      # The message may be any object, e.g. an exception: secrets are found only in text
      # @param message [Object] Message
      # @return [String] Text of the message, without secrets
      def text_of(message)
        case message
        when String then without_secrets(message)
        # The class is added after: a secret at the end of a line would not be found
        when Exception then ["#{without_secrets(message.message)} (#{message.class})", *message.backtrace].join("\n")
        else without_secrets(message.inspect)
        end
      end

      # @param text [String] Text
      # @return [String] Text without secrets, unless they are to be shown
      def without_secrets(text)
        hider = Secret::Hider.instance
        hider.log_secrets ? text : hider.hide_secrets_in_string(text, all: true, log: true)
      end
    end
    private_constant :TerminalDevice, :HostLogger

    # Class methods
    class << self
      def short_levl(level)
        "#{level[0, 3]}#{level[-1]}"
      end

      # Get the logger object of singleton
      # @api public
      def log; instance.logger; end

      # Dump object (`Hash`) to log using specified level
      #
      # @param name   [String, Symbol]  Name of object dumped
      # @param object [Hash, nil]       Data to dump
      # @param level  [Symbol]          Debug level
      # @yieldreturn [Object] Computed object to dump (alternative to object parameter)
      # @api public
      def dump(name, object = nil, level: :debug, &block)
        return unless instance.logger.send(:"#{level}?")
        Aspera.assert(object.nil? || block.nil?, 'Use either object, or block, not both')
        object = yield if block_given?
        # Secrets hidden by key name in the structure, whatever the dump format (the log formatter then hides secrets in text),
        # and in structures serialized in strings (e.g. raw HTTP body): the dump escapes their quotes, the formatter would not find them
        object = Secret::Hider.instance.hidden_copy(object, serialized: true, log: true) unless Secret::Hider.instance.log_secrets
        dump_text =
          case instance.dump_format
          when :json
            JSON.pretty_generate(object) rescue PP.pp(object, +'')
          when :ruby
            PP.pp(object, +'')
          else Aspera.error_unexpected_value(instance.dump_format) { 'dump format' }
          end
        instance.logger.send(level, "#{name.to_s.green}(#{instance.dump_format})#{object.class}=\n#{dump_text}")
      end

      # Capture the output of $stderr and log it at debug level
      # @yieldreturn [void] Code block whose stderr output will be captured
      def capture_stderr
        real_stderr = $stderr
        $stderr = StringIO.new
        yield if block_given?
        log.debug($stderr.string)
      ensure
        $stderr = real_stderr
      end

      # Returns the last 2 containers (module/class) and method caller
      def caller_method
        locations = caller_locations
        # Outermost frame of logging code: Ruby logger, or this file (level methods, dump)
        i = locations.rindex { |loc| loc.path.end_with?('/logger.rb') || loc.path.eql?(__FILE__) }
        frame = locations[i + 1] if i
        return '???' unless frame
        # "Class::Module#method" (Ruby >= 3.4) or "method" (Ruby < 3.4)
        full = frame.label
        # Split into class/module and method parts
        parts = full.split(/(::|#)/)
        # Reconstruct keeping only last two class/module names + separator + method
        if parts.include?('#')
          sep_index = parts.index('#')
          classes = parts[0...sep_index].join
          method = parts[sep_index + 1]
        else
          classes = parts[0..-2].join
          method = parts.last
        end
        class_parts = classes.split('::')
        selected_classes = class_parts.last(2).join('::')
        return method if selected_classes.empty?
        "#{selected_classes}.#{method}"
      end
    end

    attr_reader :logger_type, :logger
    attr_accessor :dump_format
    # [#suspend, nil] Object displaying a status line on the terminal (e.g. progress bar), see TerminalDevice
    attr_accessor :status_line

    # Set the program name used in log output
    # @param value [String] Program name
    # @return [nil]
    def program_name=(value)
      @program_name = value
      self.logger_type = @logger_type
      nil
    end

    # Send logs to the logger of a host application (e.g. `Rails.logger`), until `logger_type` is set.
    # That logger is not modified: `level=` applies only to the lines of the library, which must also pass the level of the application,
    # and its format is the one of the application. Secrets are hidden in the lines.
    # Lines of the trace levels are sent only after `level = :trace1` (or `:trace2`), with severity `DEBUG`.
    # @param logger [Logger] Logger of the host application
    # @return [nil]
    def logger=(logger)
      Aspera.assert(%i[add level].all? { |m| logger.respond_to?(m) }) { "not a logger: #{logger.class}" }
      @logger = logger.is_a?(HostLogger) ? logger : HostLogger.new(logger)
      nil
    end

    # Set log level of underlying logger given symbol level
    # @param new_level [Symbol] One of LEVELS
    def level=(new_level)
      Aspera.assert_values(new_level, LEVELS)
      @logger.level = SEVERITIES.fetch(new_level)
    end

    # Set log formatter; accepts a symbol name, a Proc, or a Logger::Formatter instance
    # @param formatter [String, Proc, Logger::Formatter] Formatter to use; one of: standard, default, caller
    # @return [nil]
    # @raise [Error] If logs are sent to the logger of a host application: it has its own format
    def formatter=(formatter)
      Aspera.assert(!@logger.is_a?(HostLogger), 'Logs are sent to the logger of the application: set the formatter there', type: Error)
      if formatter.is_a?(String)
        Aspera.assert(FORMATTER_LAMBDAS.key?(formatter.to_sym), type: Error) { "Unknown formatter #{formatter}, use one of: #{FORMATTERS.join(', ')}" }
        formatter = FORMATTER_LAMBDAS[formatter.to_sym]
      elsif !formatter.respond_to?(:call) && !formatter.is_a?(Logger::Formatter)
        raise Error, 'Formatter must be a String, a Logger::Formatter or a Proc'
      end
      # Update formatter with password hiding
      @logger.formatter = Secret::Hider.instance.log_formatter(formatter)
      nil
    end

    def formatter
      @logger.formatter
    end

    # Get symbol of debug level of underlying logger
    # @return [Symbol] One of LEVELS
    def level
      SEVERITIES.key(@logger.level).tap { |name| Aspera.assert(name, 'unexpected logger level value') }
    end

    # Change underlying logger output destination, keeping current log level
    # @param new_log_type [Symbol] Log destination; one of LOG_TYPES (:stderr, :stdout, :syslog)
    # @return [nil]
    def logger_type=(new_log_type)
      # [Integer]
      current_severity_integer = @logger&.level || ENV['AS_LOG_LEVEL']&.to_i || Logger::INFO
      case new_log_type
      when :stderr
        @logger = Logger.new(TerminalDevice.new($stderr), progname: @program_name, formatter: DEFAULT_FORMATTER).extend(TraceLevels)
      when :stdout
        @logger = Logger.new(TerminalDevice.new($stdout), progname: @program_name, formatter: DEFAULT_FORMATTER).extend(TraceLevels)
      when :syslog
        require 'syslog/logger'
        # Use `local2` facility, like other Aspera components
        @logger = Syslog::Logger.new(@program_name, Syslog::LOG_LOCAL2).extend(TraceLevels, SyslogSeverities)
      else Aspera.error_unexpected_value(new_log_type) { "log type (#{LOG_TYPES.join(', ')})" }
      end
      @logger.level = current_severity_integer
      @logger_type = new_log_type
      # add secret hider to default logger
      self.formatter = @logger.formatter
      nil
    end

    private

    def initialize
      @logger = nil
      @status_line = nil
      @program_name = 'aspera'
      @dump_format = :json
      @logger_type = :stderr
      # This sets @logger and @logger_type (self needed to call method instead of local var)
      self.logger_type = @logger_type
    end

    # Short (4-letters) levels with color, by label of `::Logger` (`ANY`: unknown severity) (evaluated on each call, as colors can be enabled or disabled by option)
    LVL_COLOR = {
      'TRACE2'  => -> { short_levl(:TRACE2).faint },
      'TRACE1'  => -> { short_levl(:TRACE1).blue },
      'DEBUG'   => -> { short_levl(:DEBUG).cyan },
      'INFO'    => -> { short_levl(:INFO).green },
      'WARN'    => -> { short_levl(:WARN).bg(:yellow).black },
      'ERROR'   => -> { short_levl(:ERROR).bg(:red).blink },
      'FATAL'   => -> { short_levl(:FATAL).magenta },
      'ANY'     => -> { short_levl(:UNKNOWN).blink }
    }.freeze

    DEFAULT_FORMATTER = ->(s, _d, _p, m) { "#{LVL_COLOR[s]&.call} #{m}\n" }

    # pre-defined formatters
    FORMATTER_LAMBDAS = {
      standard: Logger::Formatter.new,
      default:  DEFAULT_FORMATTER,
      caller:   ->(s, _d, _p, m) { "#{LVL_COLOR[s]&.call} #{Log.caller_method}\n#{m}\n" }
    }.freeze

    FORMATTERS = FORMATTER_LAMBDAS.keys

    private_constant :DEFAULT_FORMATTER, :FORMATTER_LAMBDAS
  end
end
