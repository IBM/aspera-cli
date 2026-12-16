# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# cspell:ignore asperascp asws getname lastlog lsass pcap tokengen trapd userdata winuser wtmp
require_relative '../assert'
require_relative '../log'
require_relative '../standard_input'
require_relative 'log_analyzer/log_file'
require_relative 'log_analyzer/records'
require 'resolv'
require 'set'
require 'stringio'
require 'time'
require 'zlib'

module Aspera
  module Ascp
    # Analysis of ascp transfer logs: sessions, statistics and diagnostics.
    # Results are tables: Hash (one object) or Array of Hash (list of objects).
    class LogAnalyzer
      # Oldest ascp version for which the analysis is designed
      MIN_VERSION = '4.0'
      # First two bytes of a gzip file
      GZIP_MAGIC = "\x1F\x8B".b.freeze
      # Files analyzed when scanning a folder
      INCLUDED_FILES = /transfer|messages|log/i
      # Files not analyzed when scanning a folder (path relative to folder)
      EXCLUDED_FILES = %r{async|ssl_|\.dat|\.xml|\.html|graph|winuser|manager|asperascp\.20|background|asws|node|plugin|opt/aspera/var|\.exe|trapd|rtf|lsass|lastlog|wtmp|
        process|stats|production|mongrel|console|ntp\.|prepost|aspx|aspshell|tokengen|userdata|http|asconfigurator|ascmd|\.jpg|\.png|ui\.|connect|ssh|
        stderr|stdout|central|sync|\.zip|\.msi|\.tgz|\.tbz|\.tar|\.rar|\.bz2?|\.pcap|analysis\.txt|\.7z}ix
      # Folders not scanned
      EXCLUDED_FOLDERS = /\$|recycle/i
      # Statistics summed over log files
      SUMMED_STATS = %i[total_sessions success failed cancelled http_fallback smart_reset win_clock retries] + LogFile::FINDINGS.keys
      # Severities of diagnostics, most severe first
      SEVERITIES = %w[error warning info].freeze
      # Maximum values of log files
      MAXIMA = {max_total: 'max_throughput', max_out: 'max_send', max_in: 'max_receive', max_sess: 'max_sessions'}.freeze

      # Default diagnostic thresholds
      DEFAULT_THRESHOLDS = {
        efficiency:                90.0,
        control_loss_percent:      5.0,
        control_loss_sent:         10,
        retry_window:              3600,
        last_error_window:         60,
        rate_decline_ratio:        0.7,
        rate_decline_min_samples:  10,
        rate_decline_delay:        20,
        rate_decline_end_fraction: 0.1,
        license_expiry_days:       30,
        small_files_min_count:     100,
        small_files_max_mean:      1_000_000,
        small_mtu_max:             1400
      }.freeze

      # @return [Array<LogFile>] analyzed log files
      attr_reader :log_files, :thresholds

      # @param period     [Integer]      Snapshot period in seconds
      # @param zero_bytes [Boolean]      Include sessions without transferred bytes
      # @param mtu        [Integer, nil] MTU to use when not found in logs
      # @param resolve    [Boolean]      Resolve peer addresses to host names
      # @param thresholds [Hash]         Diagnostic thresholds
      # @param timezone   [String, nil]  Time zone of the log lines: `UTC` or `+HH:MM`. Time zone of the analyst if nil.
      def initialize(period: 60, zero_bytes: false, mtu: nil, resolve: false, thresholds: {}, timezone: nil)
        self.class.check_timezone(timezone)
        @timezone = timezone
        thresholds = thresholds.transform_keys(&:to_sym)
        unknown = thresholds.keys - DEFAULT_THRESHOLDS.keys
        Aspera.assert(unknown.empty?, type: ArgumentError) { "Unknown threshold: #{unknown.join(', ')}" }
        @thresholds = DEFAULT_THRESHOLDS.merge(thresholds)
        @options = {period: period, zero_bytes: zero_bytes, mtu: mtu, thresholds: @thresholds, timezone: timezone}
        @resolve = resolve
        @log_files = []
      end

      class << self
        # @param timezone [String, nil] Time zone of the log lines: `UTC` or `+HH:MM`
        # @raise [ParameterError] if the time zone is not valid
        def check_timezone(timezone)
          return if timezone.nil?
          Time.at(0, in: timezone)
        rescue ArgumentError
          raise ParameterError, "Invalid time zone: #{timezone.inspect}, expected `UTC` or `+HH:MM`"
        end

        # @param path [String, StandardInput] log file, standard input, or folder
        # @return [Boolean] true if it is a folder
        def folder?(path) = path.is_a?(String) && File.directory?(path)

        # @param path     [String, StandardInput] log file, standard input, or folder
        # @param readable [#call, nil]  For a folder: tells if a file or folder found in it can be read (e.g. it is in the allowed paths
        #                               of the caller, also through a symbolic link), else it is skipped. `nil`: all are read.
        # @return [Array<String, StandardInput>] the log file (or standard input), or the log files in the folder (recursively)
        def log_paths(path, readable: nil)
          return [path] unless folder?(path)
          without_links(scan_folder(path, path, [], readable))
        end

        # Read the lines of a log file: plain, or compressed with gzip (detected with its first bytes)
        # @param path     [String, StandardInput] Log file, or the standard input
        # @param encoding [Encoding] Encoding of lines
        # @yieldparam line [String] Ended by LF, also if the file has the line endings of Windows (CR LF)
        def read_lines(path, encoding)
          io =
            case path
            when StandardInput then StringIO.new(path.read)
            when String then File.open(path, 'rb')
            else Aspera.error_unexpected_value(path.class) { 'log file' }
            end
          gzip = io.read(2) == GZIP_MAGIC
          io.rewind
          io = Zlib::GzipReader.new(io, external_encoding: encoding) if gzip
          io.set_encoding(encoding) unless gzip
          io.each_line { |line| yield(line.end_with?("\r\n") ? line.chomp << "\n" : line) }
        ensure
          io&.close
        end

        # Load the log files of a path
        # In a folder, a file that is not an ascp log is ignored. A file given explicitly must be an ascp log.
        # @param path     [String, StandardInput] log file, standard input, or folder
        # @param readable [#call, nil] see `log_paths`
        # @yieldparam file [String, StandardInput] log file, or standard input
        # @yieldreturn [#ascp?] the loaded log
        # @return [Array] the loaded logs that are ascp logs
        def load_logs(path, readable: nil)
          explicit = !folder?(path)
          log_paths(path, readable: readable).filter_map do |file|
            log = yield(file)
            next log if log.ascp?
            Aspera.assert(!explicit, type: ParameterError) { "Not an ascp log: #{file}" }
            Log.log.debug { "Ignored, not an ascp log: #{file}" }
            nil
          rescue Zlib::Error, Errno::EPIPE => e
            # JRuby raises Errno::EPIPE (instead of Zlib::Error) on truncated gzip input
            raise ParameterError, "Cannot read #{file}: #{e.message}" if explicit
            Log.log.warn("Ignored, cannot read #{file}: #{e.message}")
            nil
          end
        end

        # Reads the file up to its first `ascp` line only
        # @param path [String] log file, plain or compressed with gzip
        # @return [Boolean] true if the file contains `ascp` log lines
        def ascp_log?(path)
          read_lines(path, Encoding::BINARY) { |line| return true if line.match?(Lines::ASCP_LINE) }
          false
        rescue Zlib::Error, Errno::EPIPE
          false
        end

        private

        # `ascp` creates `<name>.log` as a hard link to the current rotated file `<name>.<n>.log`: keep only one of them.
        # @return [Array<String>] files, without those that are the same file as a previous one
        def without_links(files)
          seen = Set.new
          files.select do |file|
            stat = File.stat(file)
            # No inode number on some platforms
            stat.ino.zero? || seen.add?([stat.dev, stat.ino])
          end
        end

        # A file or sub-folder that `readable` refuses is skipped before it is read or listed: a symbolic link does not lead outside of what the caller may read.
        # @param readable [#call, nil] see `log_paths`
        # @return [Array<String>] files, with the log files of folder added
        def scan_folder(root, folder, files, readable)
          children = begin
            Dir.children(folder)
          rescue SystemCallError => e
            # A sub-folder that cannot be read is skipped, the folder given is not
            raise if folder.eql?(root)
            Log.log.warn { "Ignored, cannot read #{folder}: #{e.message}" }
            []
          end
          children.sort.each do |name|
            next if name.start_with?('.')
            path = File.join(folder, name)
            if File.directory?(path)
              scan_folder(root, path, files, readable) if !name.match?(EXCLUDED_FOLDERS) && accepted?(path, readable)
            elsif name.match?(INCLUDED_FILES) && !path.delete_prefix(root).match?(EXCLUDED_FILES) && accepted?(path, readable)
              files.push(path)
            end
          end
          files
        end

        # @param path     [String]     file or folder found in a folder
        # @param readable [#call, nil] see `log_paths`
        # @return [Boolean] `true` if it can be read, else it is skipped
        def accepted?(path, readable)
          return true if readable.nil? || readable.call(path)
          Log.log.debug { "Ignored, not readable: #{path}" }
          false
        end
      end

      # Analyze a log file, or the log files in a folder (recursively)
      # @param path     [String, StandardInput] file, standard input or folder
      # @param readable [#call, nil] see `log_paths`
      # @return [self]
      def add(path, readable: nil)
        @log_files.concat(self.class.load_logs(path, readable: readable) { |file| LogFile.new(file, **@options).analyze })
        self
      end

      # @return [Hash] statistics over all log files
      def summary
        stats = Hash.new(0)
        errors = Hash.new(0)
        categories = Hash.new(0)
        result = {}
        @log_files.each do |log|
          SUMMED_STATS.each { |key| stats[key] += log.stats[key] }
          stats[:stuck_nack_loss] = [stats[:stuck_nack_loss], log.stats[:stuck_nack_loss]].max
          log.stats[:errors].each { |error, count| errors[error] += count }
          log.stats[:error_categories].each { |category, count| categories[category] += count }
          MAXIMA.each do |key, name|
            next if log.stats[key] <= result.fetch(name, 0)
            result[name] = log.stats[key]
            result["#{name}_time"] = iso(log.stats[:"#{key}_time"])
          end
        end
        first = @log_files.filter_map(&:first_time).min
        last = @log_files.filter_map(&:last_time).max
        {
          'files'            => @log_files.size,
          'first_log'        => iso(first),
          'last_log'         => iso(last),
          'sessions'         => stats[:total_sessions],
          'success'          => stats[:success],
          'failed'           => stats[:failed],
          'cancelled'        => stats[:cancelled],
          'success_rate'     => ((100.0 * (stats[:total_sessions] - stats[:failed]) / stats[:total_sessions]).round(2) if stats[:total_sessions].positive?),
          'http_fallback'    => stats[:http_fallback],
          'retries'          => stats[:retries],
          'multi_session'    => @log_files.sum { |log| log.multi_sessions.size },
          'errors'           => errors.sort_by { |_, count| -count }.to_h,
          'error_categories' => categories.sort_by { |_, count| -count }.to_h,
          'diagnostics'      => SEVERITIES.to_h { |severity| [severity, 0] }.merge(diagnostics.map { |row| row['severity'] }.tally).reject { |_, count| count.zero? }
        }.merge(result).merge(
          'findings' => LogFile.findings(stats),
          'warnings' => warnings
        ).compact
      end

      # @return [Array<String>] warnings about log files
      def warnings
        @log_files.flat_map do |log|
          log.old_versions.map { |version| "#{log.path}: ascp #{version} is older than #{MIN_VERSION}, analysis may be inaccurate" }
        end
      end

      # @return [Array<Hash>] one row per session, with the other side if its log is also analyzed
      def sessions
        rows = @log_files.flat_map(&:session_reports)
        join_sides(rows)
        single_file(rows)
      end

      # @return [Array<Hash>] one row per diagnostic of sessions: id, severity, message, recommendation (if the diagnostic has one)
      def diagnostics
        single_file(@log_files.flat_map(&:diagnostics))
      end

      # @return [Array<Hash>] one row per multi-session transfer
      def multi_sessions
        single_file(@log_files.flat_map(&:multi_sessions))
      end

      # @return [Array<Hash>] one row per snapshot period: aggregate rates
      def snapshots
        single_file(@log_files.flat_map(&:snapshots))
      end

      # @return [Array<Hash>] one row per session in each snapshot period
      def snapshot_sessions
        single_file(@log_files.flat_map(&:snapshot_sessions))
      end

      # @return [Array<Hash>] sessions and errors by peer address, most failures first
      def peers
        rows = {}
        each_session do |_, s|
          peer = s[:peer] or next
          row = (rows[peer] ||= {'peer' => peer, 'users' => Set.new, 'sessions' => 0, 'success' => 0, 'failed' => 0, 'cancelled' => 0, 'errors' => Hash.new(0)})
          row['users'].add(s[:user]) if s[:user]
          row['sessions'] += 1
          case s[:status]
          when 'success' then row['success'] += 1
          when 'failed'
            row[s[:error].to_s.match?(/cancelled/i) ? 'cancelled' : 'failed'] += 1
            row['errors'][s[:error]] += 1 if s[:error]
          end
        end
        rows.values.sort_by { |row| -row['failed'] }.map do |row|
          row.merge('users' => row['users'].to_a, 'errors' => row['errors'].to_h).merge(hostname(row['peer']))
        end
      end

      # @return [Array<Hash>] one row per transferred file
      def transfers
        result = []
        each_session do |log, s|
          s.files.each do |name, file|
            result.push({
              'file'        => log.path,
              'session'     => s[:uuid],
              'pid'         => s.pid,
              'user'        => s[:user],
              'peer'        => s[:peer],
              'destination' => s[:dest],
              'start'       => iso(s[:start]),
              'stop'        => iso(s[:stop]),
              'path'        => name,
              'direction'   => file[:op] == 'recv' ? 'receive' : file[:op],
              'size'        => file[:size],
              'status'      => file[:status],
              'error'       => file[:error]
            }.compact)
          end
        end
        single_file(result)
      end

      # @return [Array<Hash>] licenses of local and peer systems
      def licenses
        @log_files.each_with_object({}) do |log, all|
          log.licenses.each { |key, license| all[key] = license.merge(file: log.path) }
        end.map do |(number, address), license|
          {'license' => number, 'address' => address, 'product' => license[:product], 'account' => license[:account], 'os' => license[:os], 'file' => license[:file]}.compact
        end
      end

      # @return [Array<Hash>] by peer: number of sessions with loss due to overdriving of network (shallow queues) or storage
      def overdrives
        counts = Hash.new(0)
        each_session do |_, s|
          cause = s.overdrive
          counts[[s[:peer], cause]] += 1 if cause
        end
        counts.sort_by { |_, count| -count }.map do |(peer, cause), count|
          {'peer' => peer, 'cause' => cause.to_s, 'occurrences' => count}.merge(hostname(peer))
        end
      end

      private

      def iso(time)
        Time.at(time).getlocal(@timezone).iso8601 if time
      end

      def each_session
        @log_files.each { |log| log.sessions.each { |s| yield(log, s) } }
      end

      # Same session in the logs of sender and receiver: add the other side to each row
      # @param rows [Array<Hash>] sessions
      def join_sides(rows)
        rows.group_by { |row| row['session'] }.each do |uuid, same|
          next if uuid.nil? || same.size != 2 || same.map { |row| row['direction'] }.uniq.size != 2
          same.each_with_index do |row, index|
            other = same[1 - index]
            row['peer_side'] = other.slice('file', 'pid', 'role', 'status', 'error').compact
            row['peer_diagnostics'] = other['diagnostics'] if other['diagnostics']&.any?
          end
        end
      end

      # Remove column `file` when only one file is analyzed
      def single_file(rows)
        return rows if @log_files.size > 1
        rows.each { |row| row.delete('file') }
      end

      # @return [Hash] host name of address, if resolution is enabled and successful
      def hostname(address)
        return {} unless @resolve && address
        @hostnames ||= {}
        @hostnames[address] ||= Resolv::DNS.open do |dns|
          dns.timeouts = 5
          dns.getname(address).to_s
        rescue Resolv::ResolvError, ArgumentError
          ''
        end
        @hostnames[address].empty? ? {} : {'hostname' => @hostnames[address]}
      end
    end
  end
end
