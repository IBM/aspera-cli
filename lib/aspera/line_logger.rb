# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'log'
require_relative 'secret/hider'

module Aspera
  # used for logging http: debug output of `Net::HTTP` (`set_debug_output`), one log line per line of output
  #
  # Secrets are hidden by key name in the data (see `Secret::Hider#hide_serialized_secrets`). The text body of a response is read in parts
  # (e.g. TLS records, chunks), one line each, so a secret may be cut between two lines: the lines of the body are kept until it is read
  # (up to `BODY_MAX` bytes), and the secrets found in the whole body are hidden in each line, which stay as read.
  # Tokens in the URL of a header `Location` (e.g. signed download URL) are hidden, also in the lines that follow (e.g. the request to it).
  class LineLogger
    # Data sent (`<-`) or received (`->`): one or several dumped strings (`String#dump`)
    WIRE_DATA = /\A(?<direction><-|->) (?<data>".*")\z/
    # One dumped string
    DUMPED_STRING = /"(?:[^"\\]|\\.)*"/
    # Status line of a response
    STATUS_LINE = %r{\AHTTP/\d}
    # Start and end of a read of the body (`Net::BufferedIO#read`, `#read_all`)
    READ_START = /\Areading (?:\d+ bytes|all)\.\.\.\z/
    READ_END = /\Aread \d+ bytes\z/
    # Size of a chunk (hexadecimal, optional extensions)
    CHUNK_SIZE = /\A(?<size>\h+)(?:;[^\r\n]*)?\r\n\z/
    # Header of a response with a URL
    LOCATION_HEADER = /\A(?:content-)?location:[ \t]*(?<url>[^\r\n]*)/i
    # Media types of a text body, kept until read: secrets may be cut between its parts
    TEXT_TYPE = %r{json|xml|text/|javascript|x-www-form-urlencoded}i
    # Max size of a body kept until read: beyond, its lines are logged as read, hidden one by one
    BODY_MAX = 1 << 20
    private_constant :WIRE_DATA, :DUMPED_STRING, :STATUS_LINE, :READ_START, :READ_END, :CHUNK_SIZE, :LOCATION_HEADER, :TEXT_TYPE, :BODY_MAX

    # Tokens found in URLs of headers `Location`, hidden in the lines that follow, of all sessions (a redirect opens a new one).
    # Not declared as secrets (`Secret::Hider#add_secret_values`): found only at this level of log, they could be names (heuristic).
    @url_tokens = [].freeze
    @url_tokens_regex = nil
    @mutex = Mutex.new
    class << self
      # @param tokens [Array<String>] Tokens to hide in the lines that follow
      def add_url_tokens(tokens)
        @mutex.synchronize do
          next if (tokens - @url_tokens).empty?
          # Longest first, so that a token is not partly hidden by another one that it contains
          @url_tokens = (@url_tokens | tokens).sort_by { |t| -t.length }.freeze
          @url_tokens_regex = Regexp.union(@url_tokens)
        end
      end

      # @param text [String] Text
      # @return [String] Text with the tokens of URLs replaced by placeholder
      def hide_url_tokens(text)
        regex = @url_tokens_regex
        return text if regex.nil? || !text.valid_encoding?
        text.gsub(regex) { Secret::Hider.instance.hidden_marker }
      end
    end

    # @param level [Symbol] Log level
    def initialize(level)
      @level = level
      @buffer = []
      # Response being read: `nil` (none), `:headers` or `:body` (text body being kept)
      @state = nil
      # Headers of the response: names in lower case
      @headers = {}
      # Lines of the body, each: `[line]`, or `[line, data, offset of data in the body]` for data of the body
      @body_lines = []
      @body_size = 0
    end

    # Called by `Net::HTTP`
    # @param string [String] Part of a line of debug output
    def <<(string)
      return if string.nil? || string.empty?
      @buffer.push(string)
      return unless string.end_with?("\n")
      line = @buffer.join.chomp
      @buffer.clear
      process(line)
    end

    private

    # @param line [String] Line of debug output
    def process(line)
      return Log.log.send(@level) { line } if Secret::Hider.instance.log_secrets
      match = WIRE_DATA.match(line)
      return if @state.eql?(:body) && body_line?(line, match)
      end_body if @state.eql?(:body)
      response_line(match) if match && match[:direction].eql?('->')
      log(hide_secrets(line, match))
    end

    # Follows the status line and headers of a response, and declares the tokens of a URL in a header `Location`
    # @param match [MatchData] Match of `WIRE_DATA`, data received
    def response_line(match)
      text = undump(match[:data])
      return if text.nil?
      # Binary body (not kept), e.g. an image: not valid UTF-8, refused by `match?`
      text = text.scrub
      if text.match?(STATUS_LINE)
        @state = :headers
        @headers = {}
      elsif @state.eql?(:headers)
        return start_body if text.eql?("\r\n")
        name, value = text.split(':', 2)
        @headers[name.strip.downcase] = value.strip unless value.nil?
        location = LOCATION_HEADER.match(text)
        self.class.add_url_tokens(Secret::Hider.instance.url_tokens(location[:url])) unless location.nil?
      end
    end

    # End of headers: a text body, not compressed, is kept until read
    def start_body
      @state = nil
      type = @headers['content-type']
      return unless type.nil? || type.match?(TEXT_TYPE)
      return unless @headers.fetch('content-encoding', 'identity').casecmp?('identity')
      @state = :body
      @chunked = @headers['transfer-encoding'].to_s.downcase.include?('chunked')
      # In a read (`Net::BufferedIO#read`); chunked: next read is data of a chunk, last chunk seen
      @in_read = false
      @chunk_data = false
      @last_chunk = false
    end

    # Keeps a line of the body until the body is read
    # @param line  [String]         Line of debug output
    # @param match [MatchData, nil] Match of `WIRE_DATA`
    # @return [Boolean] `true` if the line is part of the body, else the body was read before it
    def body_line?(line, match)
      if line.match?(READ_START)
        @in_read = true
        @body_lines.push([line])
      elsif line.match?(READ_END)
        @in_read = false
        @chunk_data = false
        @body_lines.push([line])
        end_body unless @chunked
      elsif match.nil? || !match[:direction].eql?('->') || (data = undump(match[:data])).nil?
        return false
      elsif @in_read && (!@chunked || @chunk_data)
        @body_lines.push([line, data, @body_size])
        @body_size += data.bytesize
        end_body if @body_size > BODY_MAX
      else
        # Chunked: end of line of a chunk, size of a chunk, or trailer after the last one
        return false unless @chunked
        @body_lines.push([line])
        unless @in_read
          if @last_chunk
            end_body if data.eql?("\r\n")
          elsif (size = CHUNK_SIZE.match(data))
            @last_chunk = size[:size].hex.zero?
            @chunk_data = !@last_chunk
          end
        end
      end
      true
    end

    # Logs the lines of the body, with the secrets found in the whole body hidden in each line
    def end_body
      @state = nil
      lines = @body_lines
      @body_lines = []
      @body_size = 0
      return if lines.empty?
      ranges = Secret::Hider.instance.serialized_secret_ranges(lines.filter_map { |l| l[1]&.b }.join)
      lines.each do |line, data, offset|
        log(data.nil? || ranges.empty? ? line : "-> #{dump(hide_ranges(data, offset, ranges))}")
      end
    end

    # @param data   [String]       Part of the body
    # @param offset [Integer]      Offset of the part in the body, in bytes
    # @param ranges [Array<Range>] Ranges of bytes of the body to hide, sorted
    # @return [String] Part, as bytes, with the bytes in ranges replaced by placeholder
    def hide_ranges(data, offset, ranges)
      bytes = data.b
      last = offset + bytes.bytesize
      ranges.reverse_each do |range|
        next if range.end <= offset || range.begin >= last || range.size.zero?
        bytes = bytes.byteslice(0, [range.begin, offset].max - offset) +
          Secret::Hider.instance.hidden_marker.b +
          bytes.byteslice(([range.end, last].min - offset)..)
      end
      bytes
    end

    # @param bytes [String] Data
    # @return [String] Data for the log: inspected if UTF-8 (readable placeholder), else dumped
    def dump(bytes)
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? text.inspect : bytes.dump
    end

    # @param data [String] One or several dumped strings
    # @return [String, nil] The strings, joined, or `nil` if not dumped strings
    def undump(data)
      data.scan(DUMPED_STRING).map(&:undump).join
    rescue StandardError
      nil
    end

    # @param line [String] Line of debug output, secrets hidden
    def log(line)
      Log.log.send(@level) { self.class.hide_url_tokens(line) }
    end

    # Hides secrets by key name in the HTTP data of a line, e.g. a token in a JSON body (see `Secret::Hider#hide_serialized_secrets`):
    # the data is dumped, its quotes escaped, so the patterns of the log formatter would not match
    # @param line  [String]         Line of debug output
    # @param match [MatchData, nil] Match of `WIRE_DATA`
    # @return [String] Line with secrets hidden
    def hide_secrets(line, match)
      return line if match.nil?
      data = match[:data].gsub(DUMPED_STRING) do |dumped|
        text = dumped.undump
        hidden = Secret::Hider.instance.hide_serialized_secrets(text)
        hidden.eql?(text) ? dumped : hidden.inspect
      rescue StandardError
        # Not text, e.g. binary data
        dumped
      end
      "#{match[:direction]} #{data}"
    end
  end
end
