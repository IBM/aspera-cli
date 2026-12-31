# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'log'
require_relative 'assert'
require_relative 'rainbow'
require 'rbconfig'
require 'singleton'
require 'openssl'
require 'open3'
require 'English'
require 'io/console'
require 'shellwords'
require 'fileutils'
require 'securerandom'
using Rainbow

# cspell:words bccwin conhost Cmder

module Aspera
  # detect OS, architecture, and specific stuff
  #
  # @!method self.instance
  #   Returns the singleton instance of Environment
  #   @return [Environment] the singleton instance
  class Environment
    include Singleton

    OS_WINDOWS = :windows
    OS_MACOS = :osx
    OS_LINUX = :linux
    OS_AIX = :aix
    OS_LIST = [OS_WINDOWS, OS_MACOS, OS_LINUX, OS_AIX].freeze

    CPU_X86_64 = :x86_64
    CPU_ARM64 = :arm64
    CPU_PPC64 = :ppc64
    CPU_PPC64LE = :ppc64le
    CPU_S390 = :s390
    CPU_LIST = [CPU_X86_64, CPU_ARM64, CPU_PPC64, CPU_PPC64LE, CPU_S390].freeze

    BITS_PER_BYTE = 8

    I18N_VARS = %w(LC_ALL LC_CTYPE LANG).freeze

    # Unicode characters used in messages, and their ASCII equivalent when Unicode is not supported (see `Environment.char`)
    # Key: hidden secret, hieroglyph: app switcher menu of web apps, bust: user menu of web apps
    UNICODE_TO_ASCII = {
      '🔑' => '***',
      '✓' => 'Y',
      '✗' => ' ',
      '→' => '->',
      '…' => '...',
      '—' => '-',
      '𓃑' => '(App switcher)',
      '👤' => '(User)'
    }.freeze

    # "/" is invalid on both Unix and Windows, other are Windows special characters
    # See: https://learn.microsoft.com/en-us/windows/win32/fileio/naming-a-file
    WINDOWS_FILENAME_INVALID_CHARACTERS = '<>:"/\\|?*'
    REPLACE_CHARACTER = '_'

    RB_EXT = '.rb'

    PROCESS_MODES = %i[execute background capture].freeze

    # A file cannot be replaced by another one, but it may be written: e.g. mounted alone in a container, folder without write access, opened by another process on Windows.
    # Not the other errors (e.g. disk full): the file would be lost.
    REPLACE_ERRORS = [Errno::EACCES, Errno::EPERM, Errno::EBUSY, Errno::EROFS, Errno::EXDEV].freeze
    private_constant :REPLACE_ERRORS

    # System CA certificate bundles, used when the default locations of Ruby's OpenSSL do not exist
    CA_BUNDLE_FILES = [
      '/etc/ssl/certs/ca-certificates.crt', # Debian, Ubuntu, Alpine, Arch
      '/etc/pki/tls/certs/ca-bundle.crt',   # RHEL, Fedora
      '/etc/ssl/ca-bundle.pem',             # SUSE
      '/etc/ssl/cert.pem'                   # macOS, BSD
    ].freeze

    class << self
      # Convert a text string to valid UTF-8, using fallback encoding (default: Windows-1252) if not valid UTF-8.
      # @param string   [String, Object] text to convert
      # @param fallback [Encoding]       encoding to try when string is not valid UTF-8 (e.g. Windows-1252)
      # @return [String, Object] valid UTF-8 string, or original object if not a String
      def to_utf8(string, fallback: Encoding::Windows_1252)
        return string unless string.is_a?(String)
        str = string.dup.force_encoding(Encoding::UTF_8)
        return str if str.valid_encoding?
        string.dup.force_encoding(fallback).encode(Encoding::UTF_8, invalid: :replace, undef: :replace)
      end

      def ruby_version
        return RbConfig::CONFIG['RUBY_PROGRAM_VERSION']
      end

      # Check a name that comes from a remote system (API, archive...) or from the user (e.g. an identifier) before it is used in a local path
      # (prevents path traversal). Unlike `sanitized_filename`, the name is not changed: it is refused.
      # @param name [String, #to_s] Name of a file or folder, without path
      # @param type [Class] Error raised, e.g. `ParameterError` for a name given by the user
      # @return [String] The name
      # @raise [AssertError] If the name is empty, is `.` or `..`, or contains `/`, `\` or a NUL character
      def plain_filename(name, type: AssertError)
        name = name.to_s
        Aspera.assert(!name.empty? && !%w[. ..].include?(name) && !name.match?(%r{[/\\\0]}), type: type) { "Invalid file name (path traversal?): #{name.inspect}" }
        return name
      end

      # Tell if a path is a folder or below it, to check that a path stays inside an allowed folder (prevents path traversal).
      # `.` and `..` are resolved (`File.expand_path`, relative paths are relative to the current folder), the files are not accessed.
      # Symbolic links are not followed: if `path` or `boundary` may contain one, give them as `File.realpath`
      # (for a path that does not exist yet, the real path of its first existing parent, followed by the missing part).
      # @param path     [String] Path to check
      # @param boundary [String] Folder that must contain `path`
      # @return [Boolean] `true` if `path` is `boundary` or is below it (a sibling sharing the name prefix is not: `/a/bc` is not in `/a/b`)
      def inside_folder?(path, boundary)
        path = File.expand_path(path)
        boundary = File.expand_path(boundary)
        return path.eql?(boundary) || path.start_with?(boundary.end_with?(File::SEPARATOR) ? boundary : "#{boundary}#{File::SEPARATOR}")
      end

      # Fresh binding: no local variables, `self` is a plain `Object` (not a sandbox).
      # Constants still resolve through the `Aspera` nesting.
      def empty_binding
        return Object.new.instance_eval { binding }
      end

      # Evaluate Ruby code, with all the rights of the current user: this is not a sandbox.
      # Only for code given by the local user (`@ruby:`, script of the operator), never for data received from another party.
      # The caller shall be available at security level `low` only, see `Cli::Security`.
      # @param code [String]  Ruby code to evaluate
      # @param file [String]  File name for error reporting
      # @param line [Integer] Line number for error reporting
      # @param user_binding [Binding, nil] Context of the evaluation, `nil` for an empty one
      # @return [Object] Value of the last expression
      def eval_ruby(code, file, line, user_binding = nil)
        eval(code, user_binding || empty_binding, file, line) # rubocop:disable Security/Eval
      end

      # Build argv for Process.spawn / Kernel.system (no shell)
      # @param cmd    [Array]  Command and arguments
      # @param kwargs [Hash]   Additional arguments to `secure_execute`
      def build_spawn_argv(cmd, kwargs)
        env = kwargs.delete(:env)
        argv = []
        argv << env if env
        argv << [cmd.first, cmd.first] # no shell, preserve argv[0]
        argv.concat(cmd.drop(1))
        argv
      end

      # Like `Shellwords.shellescape`, but does not escape `=`
      # @param str [String] String to escape for shell usage
      # @return [String] Shell-safe string
      def shell_escape_pretty(str)
        # Safe unquoted characters + '=' explicitly allowed
        return str if str.match?(%r{\A[A-Za-z0-9_.,:/@+=-]+\z})
        # return str if Shellwords.shellescape(str) == str

        # Otherwise use single quotes (gsub with block: in a replacement string, \' is the post-match)
        "'#{str.gsub("'") { %q('\'') }}'"
      end

      # Executes a command without invoking a shell.
      #
      # The command is provided as an array to avoid shell interpolation and
      # ensure safer execution.
      #
      # @param cmd [Array<#to_s>] The executable and its arguments.
      # @param mode [:execute, :background, :capture] The execution strategy:
      #   - `:execute`    Uses {Kernel.system}. Returns `true`, `false`, or `nil`. (Default)
      #   - `:background` Uses {Process.spawn}. Returns the spawned process PID.
      #   - `:capture`    Uses {Open3.capture3}. Returns captured out, err, and status.
      #
      # @param kwargs [Hash] Additional options forwarded to the underlying call.
      #
      # @option kwargs [Hash{String => String}] :env Environment variables to set for the process.
      # @option kwargs [Boolean] :exception (false) When `true` in `:capture` mode,
      #   raises an error if the command exits with a non-zero status.
      # @option kwargs [Array<String, nil>] :hide_args ([]) Arguments that are secrets: replaced by a marker in the log, whatever their length.
      # @option kwargs [Boolean] :log_output (true) When `false` in `:capture` mode, the output is not logged: for a program that gives secrets.
      # @option kwargs [Boolean] :close_others (true) When `true` in `:background` mode,
      #   closes all other file descriptors in the child process.
      #
      # @return [Boolean, nil] For `:execute` mode (`true`, `false`, or `nil`).
      # @return [Integer] For `:background` mode (process ID).
      # @return [Array(String, String, Process::Status)] For `:capture` mode
      #   (`stdout`, `stderr`, `status`).
      #
      # @raise [RuntimeError] If `:exception` is `true` and the process fails in `:capture` mode.
      # @api public
      def secure_execute(*cmd, mode: :execute, **kwargs)
        cmd = cmd.map(&:to_s)
        Aspera.assert(cmd.size.positive?, 'executable must be present', type: ArgumentError)
        Aspera.assert_values(mode, PROCESS_MODES, type: ArgumentError) { 'mode' }
        hide_args = kwargs.delete(:hide_args) { [] }
        Log.log.debug do
          parts = [mode.to_s, 'command:']
          kwargs[:env]&.each { |k, v| parts << "#{k}=#{shell_escape_pretty(v.to_s)}" }
          cmd.each { |a| parts << (hide_args.include?(a) ? Secret::Hider.instance.hidden_marker : shell_escape_pretty(a)) }
          parts.join(' ')
        end
        case mode
        when :execute
          # https://docs.ruby-lang.org/en/master/Kernel.html#method-i-system
          # https://docs.ruby-lang.org/en/master/Process.html#module-Process-label-Execution+Options
          kwargs[:exception] = true unless kwargs.key?(:exception)
          Kernel.system(*build_spawn_argv(cmd, kwargs), **kwargs)
        when :background
          # https://docs.ruby-lang.org/en/master/Process.html#method-c-spawn
          # https://docs.ruby-lang.org/en/master/Process.html#module-Process-label-Execution+Options
          kwargs[:close_others] = true unless kwargs.key?(:close_others)
          pid = ::Process.spawn(*build_spawn_argv(cmd, kwargs), **kwargs)
          Log.dump(:pid, pid)
          pid
        when :capture
          # https://docs.ruby-lang.org/en/master/Open3.html#method-c-capture3
          # https://docs.ruby-lang.org/en/master/Process.html#module-Process-label-Execution+Options
          argv = [kwargs.delete(:env)].compact + cmd
          exception = kwargs.delete(:exception) { true }
          log_output = kwargs.delete(:log_output) { true }
          result = Open3.capture3(*argv, **kwargs)
          if log_output
            Log.dump(:stdout, result[0], level: :trace1)
            Log.dump(:stderr, result[1], level: :trace1)
          end
          Log.dump(:status, result[2])
          raise "Process failed: #{result[2].exitstatus} (#{result[1]})" if exception && !result[2].success?
          result
        else Aspera.error_unreachable_line
        end
      end

      # Write content to a file, with restricted access.
      # An existing file is replaced by a complete one: another process reads the former content or the new one, and it is kept if the write fails.
      # @param path [String] the file path
      # @param force [Boolean] if true, overwrite the file
      # @param mode [Integer] the file mode (permissions)
      # @yieldreturn [String] The content to write to the file
      def write_file_restricted(path, force: false, mode: nil)
        Aspera.assert(block_given?, 'block required for write_file_restricted', type: Aspera::InternalError)
        return path if File.exist?(path) && !force
        content = yield
        # A device (e.g. `/dev/null`) is not replaced
        return path if (!File.exist?(path) || File.file?(path)) && replace_file(path, content, mode)
        restrict_file_access(path, mode: mode) if File.file?(path)
        File.write(path, content, perm: mode || 0o600)
        restrict_file_access(path, mode: mode)
        return path
      end

      # Write content in a temporary file of the same folder, renamed to `path`
      # @param path    [String]       File path
      # @param content [String]       Content of the file
      # @param mode    [Integer, nil] See `write_file_restricted`
      # @return [Boolean] `false` if the file cannot be replaced
      def replace_file(path, content, mode)
        temp_path = "#{path}.#{SecureRandom.hex(4)}.tmp"
        # File created with restricted access: never readable by others, even briefly
        File.write(temp_path, content, perm: mode || 0o600)
        restrict_file_access(temp_path, mode: mode)
        File.rename(temp_path, path)
        true
      rescue *REPLACE_ERRORS => e
        Log.log.debug { "Written in place: #{path}: #{e.message}" }
        false
      ensure
        # Not there anymore once renamed
        FileUtils.rm_f(temp_path)
      end
      private :replace_file

      # Restrict access to a file or folder to the current user only (chmod 600/700)
      # @param path [String]       Path to the file or directory
      # @param mode [Integer, nil] Octal permission mode; if nil, inferred from path type
      # @return [nil]
      # @api public
      def restrict_file_access(path, mode: nil)
        if mode.nil?
          # or FileUtils ?
          if File.file?(path)
            mode = 0o600
          elsif File.directory?(path)
            mode = 0o700
          else
            Log.log.debug { "No restriction can be set for #{path}" }
          end
        end
        File.chmod(mode, path) unless mode.nil?
        nil
      rescue => e
        Log.log.warn(e.message)
      end

      # @return [Boolean] true if we are in a terminal
      def terminal?
        $stdout.tty?
      end

      # @return [Integer, nil] Number of columns of the terminal, or `nil` if not a terminal or unknown
      def terminal_columns
        return unless terminal?
        columns = $stdout.winsize[1]
        columns.positive? ? columns : nil
      rescue SystemCallError
        nil
      end

      # force locale to C so that unicode characters are not used
      def force_terminal_c
        I18N_VARS.each { |var| ENV[var] = 'C' }
      end

      # @return [Boolean, nil] Override of the detection of Unicode support: `true` or `false`, or `nil` for auto-detection
      attr_accessor :unicode

      # @return [Boolean] true if we can display Unicode characters on stdout
      def terminal_supports_unicode?
        return @unicode unless @unicode.nil?
        terminal? && unicode_environment?
      end

      # @return [Boolean] true if the locale, or the terminal host on Windows, supports Unicode, whether stdout is a terminal or not
      # Uses Encoding.locale_charmap for OS-independent detection.
      # On Windows, also detects terminal hosts that render Unicode whatever the console code page.
      # Falls back to the locale env var with highest precedence, for locales not installed.
      # https://www.gnu.org/software/libc/manual/html_node/Locale-Categories.html
      # https://pubs.opengroup.org/onlinepubs/7908799/xbd/envvar.html
      def unicode_environment?
        return true if locale_charmap_utf8?
        return true if instance.os.eql?(OS_WINDOWS) && windows_unicode_terminal?
        locale = ENV.values_at(*I18N_VARS).find { |value| !value.to_s.empty? }
        locale&.match?(/UTF-?8/i) || false
      end

      # @param char    [String]  Unicode character, key of UNICODE_TO_ASCII
      # @param unicode [Boolean] `true` if Unicode is supported
      # @return [String] The character, or its ASCII equivalent if Unicode is not supported
      def char(char, unicode: terminal_supports_unicode?)
        Aspera.assert(UNICODE_TO_ASCII.key?(char), "No ASCII equivalent for: #{char}", type: Aspera::InternalError)
        unicode ? char : UNICODE_TO_ASCII[char]
      end

      private

      # @return [Boolean] true if the terminal host renders Unicode
      # Ruby writes to the Windows console with WriteConsoleW (UTF-16): the code page does not matter, the font does.
      # Legacy conhost may lack glyphs (e.g. check marks), while these hosts render them.
      def windows_unicode_terminal?
        # Windows Terminal, VS Code, Git Bash, ConEmu or Cmder, MSYS2 or Cygwin or SSH
        ENV.key?('WT_SESSION') ||
          %w[vscode mintty].include?(ENV.fetch('TERM_PROGRAM', nil)) ||
          ENV.fetch('ConEmuANSI', nil).eql?('ON') ||
          ENV.fetch('TERM', '').match?(/xterm|256color/)
      end

      # @return [Boolean] true if the locale charmap resolves to UTF-8
      # Unix: nl_langinfo(CODESET) returns "UTF-8"
      # Windows: console code page (GetConsoleCP), else ANSI code page (GetACP): "CP65001" resolves as UTF-8
      def locale_charmap_utf8?
        Encoding.find(Encoding.locale_charmap) == Encoding::UTF_8
      rescue ArgumentError
        false
      end
    end
    # url_method:      :text or :graphical, how URLs, secrets and files are presented to the user
    # browser_command: [Array<String>, nil] command (and arguments) that opens a URL (URL is appended), instead of
    #                  the system default
    # web_auth:        :port or :paste, how the result of a web login is received: local port, or URL pasted by the user
    # hidden_silent:   if true, hidden input shows no mark of its state
    attr_accessor :url_method, :browser_command, :web_auth, :hidden_silent, :file_illegal_characters
    attr_reader :os, :cpu, :default_gui_mode

    def initialize
      initialize_fields
    end

    # initialize fields from environment
    def initialize_fields
      @os =
        case RbConfig::CONFIG['host_os']
        when /mswin/, /msys/, /mingw/, /cygwin/, /bccwin/, /wince/, /emc/
          OS_WINDOWS
        when /darwin/, /mac os/
          OS_MACOS
        when /linux/, /cosmo/
          OS_LINUX
        when /aix/
          OS_AIX
        else Aspera.error_unexpected_value(RbConfig::CONFIG['host_os']) { 'host_os' }
        end
      @cpu =
        case RbConfig::CONFIG['host_cpu']
        when /x86_64/, /x64/
          CPU_X86_64
        when /powerpc/, /ppc64/
          @os.eql?(OS_LINUX) ? CPU_PPC64LE : CPU_PPC64
        when /s390/
          CPU_S390
        when /arm/, /aarch64/
          CPU_ARM64
        else Aspera.error_unexpected_value(RbConfig::CONFIG['host_cpu']) { 'host_cpu' }
        end
      @executable_extension = @os.eql?(OS_WINDOWS) ? '.exe' : nil
      # :text or :graphical depending on the environment
      @default_gui_mode =
        if [Environment::OS_WINDOWS, Environment::OS_MACOS].include?(os) ||
            (ENV.key?('DISPLAY') && !ENV['DISPLAY'].empty?)
          # assume not remotely connected on macos and windows or unix family
          :graphical
        else
          :text
        end
      @url_method = @default_gui_mode
      @browser_command = nil
      @web_auth = :port
      @hidden_silent = false
      @file_illegal_characters = REPLACE_CHARACTER + WINDOWS_FILENAME_INVALID_CHARACTERS
      nil
    end

    # Normalized architecture name
    # See constants: OS_* and CPU_*
    def architecture
      "#{@os}-#{@cpu}"
    end

    # Add executable file extension (e.g. ".exe") for current OS
    # @param name [String,nil] Path or file name
    # @return [String] Executable name with extension
    def exe_file(name = nil)
      return name unless @executable_extension
      return "#{name}#{@executable_extension}"
    end

    # on Windows, the env var %USERPROFILE% provides the path to user's home more reliably than %HOMEDRIVE%%HOMEPATH%
    # so, tell Ruby the right way
    def fix_home
      return unless @os.eql?(OS_WINDOWS) && ENV.key?('USERPROFILE') && Dir.exist?(ENV.fetch('USERPROFILE', nil))
      ENV['HOME'] = ENV.fetch('USERPROFILE', nil)
      Log.log.debug { "Windows: set HOME to USERPROFILE: #{Dir.home}" }
      nil
    end

    # When Ruby's OpenSSL was built on another system (e.g. single executable built on RHEL, used on Ubuntu),
    # its default CA locations may not exist: use the system CA bundle instead.
    # @return [String, nil] CA bundle file used, or nil if no change
    def fix_ca_certificates
      return if defined?(JRUBY_VERSION)
      return if [OpenSSL::X509::DEFAULT_CERT_FILE_ENV, OpenSSL::X509::DEFAULT_CERT_DIR_ENV].any? { |var| ENV.key?(var) }
      return if File.exist?(OpenSSL::X509::DEFAULT_CERT_FILE) || Dir.exist?(OpenSSL::X509::DEFAULT_CERT_DIR)
      ca_file = CA_BUNDLE_FILES.find { |file| File.file?(file) }
      return if ca_file.nil?
      # Used by OpenSSL for new default stores, and by child processes
      ENV[OpenSSL::X509::DEFAULT_CERT_FILE_ENV] = ca_file
      # Default store of SSL contexts is initialized when openssl is loaded
      OpenSSL::SSL::SSLContext::DEFAULT_CERT_STORE.add_file(ca_file)
      Log.log.debug { "Using system CA certificates: #{ca_file}" }
      ca_file
    end

    def graphical?
      @default_gui_mode == :graphical
    end

    # Open a URI in the browser (non-blocking).
    # The browser is, by priority: `browser_command`, the system default.
    # @param uri [String, URI] the URI to open
    # @return [nil]
    def open_uri_graphical(uri)
      if @browser_command
        begin
          self.class.secure_execute(*@browser_command, uri.to_s)
        rescue Errno::ENOENT
          raise ParameterError, "Browser command not found (option ui.command): #{@browser_command.first}. Check that it is in PATH, or use its full path."
        end
      else
        case @os
        when Environment::OS_MACOS then self.class.secure_execute('open', uri.to_s)
        when Environment::OS_WINDOWS then self.class.secure_execute('start', 'explorer', %Q{"#{uri}"})
        when Environment::OS_LINUX   then self.class.secure_execute('xdg-open', uri.to_s)
        else Aspera.error_unexpected_value(os) { 'no graphical open method' }
        end
      end
      nil
    end

    # open a file in an editor
    def open_editor(file_path)
      if ENV.key?('EDITOR')
        self.class.secure_execute(ENV['EDITOR'], file_path.to_s)
      elsif @os.eql?(Environment::OS_WINDOWS)
        self.class.secure_execute('notepad.exe', %Q{"#{file_path}"})
      else
        open_uri_graphical(file_path.to_s)
      end
    end

    # Allows a user to open a URL
    # if a browser command is defined (`browser_command`), then it is used, whatever the method
    # if method is :text, then URL is displayed on terminal
    # if method is :graphical, then the URL will be opened with the default browser.
    # this is non blocking
    def open_uri(the_url)
      if @browser_command
        open_uri_graphical(the_url)
      else
        case @url_method
        when :graphical
          open_uri_graphical(the_url)
        when :text
          case the_url.to_s
          when /^http/
            puts "USER ACTION: please enter this URL in a browser:\n#{the_url.to_s.red}\n"
          else
            puts "USER ACTION: open this:\n#{the_url.to_s.red}\n"
          end
        else Aspera.error_unexpected_value(@url_method) { 'URL open method' }
        end
      end
    end

    # Replacement character for illegal filename characters
    # Can also be used as safe "join" character
    # @return [String] One character
    def safe_filename_character
      return REPLACE_CHARACTER if @file_illegal_characters.nil? || @file_illegal_characters.empty?
      @file_illegal_characters[0]
    end

    # Sanitize a filename by replacing illegal characters
    # @param filename [String] the original filename
    # @return [String] A file name safe to use on file system
    def sanitized_filename(filename)
      safe_char = safe_filename_character
      # Windows does not allow file name:
      # - with control characters anywhere
      # - ending with space or dot
      filename = filename.gsub(/[\x00-\x1F\x7F]/, safe_char)
      filename = filename.chop while filename.end_with?(' ', '.')
      if @file_illegal_characters&.size.to_i >= 2
        # replace all illegal characters with safe_char
        filename = filename.tr(@file_illegal_characters[1..], safe_char)
      end
      # ensure only one safe_char is used at a time
      return filename.gsub(/#{Regexp.escape(safe_char)}+/, safe_char).chomp(safe_char)
    end
  end
end
