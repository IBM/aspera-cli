# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# spellchecker:ignore sysctl fontconfig nproc fsize nofile loadavg

require_relative '../../assert'
require_relative '../../environment'
require_relative '../../log'
require 'fileutils'
require 'json'
require 'securerandom'
require 'socket'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      # Runs a program on a file that comes from anybody, isolated by the operating system:
      # whatever the file makes the program do, it has only one folder, and what a program needs to run.
      #
      # - No network, no other program than the one executed, nor signal to another process, no environment variable of this process.
      # - Readable: libraries, fonts and data of the installed programs (`SYSTEM_PATHS`, `TOOL_PATHS`), and the folder.
      #   Not readable: home folders, configuration, storage, other temporary files.
      # - Writable: the folder only. What is found there is not to be trusted: also links to other files.
      # - Limits: time, CPU, size of a file, open files; memory and number of processes on Linux.
      #
      # Linux: `bwrap` (bubblewrap). macOS: `sandbox-exec`, where a program cannot start a process. Other systems: none.
      # There is no fallback: a program is not executed if the sandbox does not work (`available?`).
      class Sandbox
        # The program failed, or cannot be executed in a sandbox
        class Error < Aspera::Error
        end

        # Folders where packages are installed: only programs found there are executed, and only what they need there is readable.
        PREFIXES = {
          Environment::OS_LINUX => %w[/usr /usr/local],
          Environment::OS_MACOS => %w[/usr /opt/homebrew /usr/local /opt/local]
        }.freeze
        # Readable for all programs: system libraries and fonts. Those that do not exist are ignored.
        SYSTEM_PATHS = {
          Environment::OS_LINUX => %w[
            /usr/lib /usr/lib32 /usr/lib64 /lib /lib32 /lib64 /usr/share /usr/local/share/fonts
            /etc/alternatives /etc/fonts /etc/ld.so.cache /etc/ghostscript /var/cache/fontconfig /var/lib/ghostscript
          ],
          Environment::OS_MACOS => %w[/usr/lib /System/Library /Library/Fonts]
        }.freeze
        # Readable, in the folder of `PREFIXES` where the program is
        TOOL_PATHS = {
          Environment::OS_LINUX => %w[lib lib64 share],
          Environment::OS_MACOS => %w[Cellar opt lib share etc/fonts var/cache/fontconfig]
        }.freeze
        LIMITS = {
          # seconds
          time:      60,
          cpu:       45,
          # bytes, of one file for `file`
          memory:    2 * 1024 * 1024 * 1024,
          file:      256 * 1024 * 1024,
          files:     256,
          # processes and threads, in addition to those of the system
          processes: 256
        }.freeze
        # Folder of the file, as seen by the program on Linux: it is not the `/tmp` of the system.
        # The system can limit a program to some folders: on Ubuntu 26.04, the AppArmor profile of `gs` allows `/tmp`.
        LINUX_FOLDER = '/tmp'
        DEVICES = %w[/dev/null /dev/random /dev/urandom].freeze
        # File descriptor where `bwrap` writes information on the sandbox (JSON)
        INFO_FD = 3
        MACOS_SANDBOX = '/usr/bin/sandbox-exec'
        # Size of the messages of the program that are kept
        MAX_MESSAGES = 1000
        # Self-test, with `bash`, without another process: copy a line of a file, open a TCP connection on this computer
        TEST_COPY = 'read -r line < "$1" && echo "$line" > "$2"'
        TEST_CONNECT = 'exec 3<>"/dev/tcp/127.0.0.1/$1"'
        private_constant :PREFIXES, :SYSTEM_PATHS, :TOOL_PATHS, :LINUX_FOLDER, :DEVICES, :INFO_FD, :MACOS_SANDBOX, :MAX_MESSAGES, :TEST_COPY, :TEST_CONNECT

        class << self
          # @return [Boolean] `true` if programs can be executed
          def available? = unavailable_reason.nil?

          # Check, once per process, that the sandbox exists and isolates, else a warning is logged.
          # @return [String, nil] Why programs cannot be executed, `nil` if they can
          def unavailable_reason
            return @unavailable_reason if defined?(@unavailable_reason)
            @unavailable_reason = self_test
            Log.log.warn { "No sandbox to run programs on files of the storage, SVG, PostScript and EPS get the error image: #{@unavailable_reason}" } unless @unavailable_reason.nil?
            @unavailable_reason
          end

          # @param tool [String] Name of a program
          # @return [String, nil] Path of the program: the first one of `PATH` in a folder of `PREFIXES`
          def find(tool)
            ENV.fetch('PATH', '').split(File::PATH_SEPARATOR).each do |folder|
              next unless File.absolute_path?(folder) && File.directory?(folder)
              # `/bin` is `/usr/bin` on some systems
              next unless bin_folders.include?(File.realpath(folder))
              path = File.join(folder, tool)
              return path if File.file?(path) && File.executable?(path)
            end
            nil
          end

          # Run a program in the sandbox: its current folder is `folder`.
          # @param tool      [String]         Name of the program
          # @param arguments [Array<#to_s>]   Paths are relative to `folder`
          # @param folder    [String]         Existing folder: the only one that is writable
          # @param read      [Array<String>]  Other files and folders that are readable
          # @raise [Error] if the program is not found, fails, is too long, or if there is no sandbox
          # @return [nil]
          def run(tool, *arguments, folder:, read: [])
            Aspera.assert(available?, type: Error) { "no sandbox on this system (#{unavailable_reason}): #{tool} not executed" }
            execute(tool, *arguments, folder: folder, read: read)
          end

          private

          def os = Environment.instance.os

          # @return [Array<String>] Folders of programs
          def bin_folders = PREFIXES.fetch(os, []).map { |prefix| "#{prefix}/bin" }.push('/bin')

          # Attempts to do what the sandbox shall refuse, and what it shall allow: else a refusal proves nothing.
          # @return [String, nil] What does not work, `nil` if the sandbox can be used
          def self_test
            case os
            when Environment::OS_LINUX then return 'bwrap (bubblewrap) is not installed' if find('bwrap').nil?
            when Environment::OS_MACOS then return "#{MACOS_SANDBOX} not found" unless File.executable?(MACOS_SANDBOX)
            when Environment::OS_WINDOWS, Environment::OS_AIX then return 'not supported on this operating system'
            else Aspera.error_unexpected_value(os) { 'OS' }
            end
            return 'bash is not installed' if find('bash').nil?
            Dir.mktmpdir('sandbox') { |base| test_files(File.realpath(base)) } || test_network
          rescue NotImplementedError, StandardError => e
            "#{e.class}: #{e.message}"
          end

          # @param base [String] Empty folder
          # @return [String, nil] What does not work
          def test_files(base)
            inside, outside = %w[inside outside].map { |name| File.join(base, name).tap { |path| Dir.mkdir(path) } }
            content = SecureRandom.hex
            [inside, outside].each { |folder| File.write(File.join(folder, 'source'), "#{content}\n") }
            # No rescue: gives the reason
            execute(*bash(TEST_COPY, 'source', 'copy'), folder: inside)
            return 'a file is not written in the folder' unless File.read(File.join(inside, 'copy')).chomp.eql?(content)
            refused?(*bash(TEST_COPY, File.join(outside, 'source'), 'read'), folder: inside)
            return 'a file is read outside of the folder' if File.exist?(File.join(inside, 'read'))
            refused?(*bash(TEST_COPY, 'source', File.join(outside, 'written')), folder: inside)
            return 'a file is written outside of the folder' if File.exist?(File.join(outside, 'written'))
            nil
          end

          # @return [String, nil] What does not work
          def test_network
            TCPServer.open('127.0.0.1', 0) do |server|
              command = bash(TEST_CONNECT, server.addr[1])
              Environment.secure_execute(find(command.first), *command.drop(1), mode: :capture, exception: false)
              return 'isolation of the network not checked: bash cannot open a connection' unless connected?(server)
              Dir.mktmpdir('sandbox') { |folder| refused?(*command, folder: folder) }
              return 'the network is reachable' if connected?(server)
            end
            nil
          end

          # @return [Array] Command that executes a script with arguments
          def bash(script, *arguments) = ['bash', '-c', script, 'bash', *arguments]

          # @return [Boolean] `true` if a client was connected to the server
          def connected?(server)
            server.accept_nonblock.close
            true
          rescue IO::WaitReadable
            false
          end

          # @return [Boolean] `true` if the program fails
          def refused?(...)
            execute(...)
            false
          rescue Error
            true
          end

          # Run a program in the sandbox, without check of the sandbox
          def execute(tool, *arguments, folder:, read: [])
            path = find(tool)
            Aspera.assert(!path.nil?, type: Error) { "#{tool} not found in #{bin_folders.join(', ')}" }
            folder = File.realpath(folder)
            command, home =
              case os
              when Environment::OS_LINUX then [bwrap_command(path, folder, read), LINUX_FOLDER]
              when Environment::OS_MACOS then [[MACOS_SANDBOX, '-p', macos_profile(path, folder, read), File.realpath(path)], folder]
              else Aspera.error_unexpected_value(os) { 'OS' }
              end
            status, messages = spawn_and_wait([*command, *arguments], folder, environment(home))
            Aspera.assert(status&.success?, type: Error) { "#{tool}: #{status.nil? ? "not finished in #{LIMITS[:time]} seconds" : status}: #{messages}" }
            nil
          end

          # The whole environment of the program
          def environment(home) = {'HOME' => home, 'TMPDIR' => home, 'XDG_CACHE_HOME' => home, 'PATH' => '/usr/bin:/bin', 'LANG' => 'C.UTF-8'}

          # @return [Array(Process::Status, String)] Status, `nil` if stopped after the maximum time, and messages of the program
          def spawn_and_wait(command, folder, environment)
            reader, writer = IO.pipe(binmode: true)
            info_reader, info_writer = IO.pipe if os.eql?(Environment::OS_LINUX)
            pid = Environment.secure_execute(
              *command, mode: :background, env: environment, unsetenv_others: true, chdir: folder, umask: 0o077, pgroup: true,
              in: File::NULL, out: writer, err: writer, **(info_writer ? {INFO_FD => info_writer} : {}), **limits
            )
            [writer, info_writer].compact.each(&:close)
            waiter = ::Process.detach(pid)
            messages = Thread.new { read_messages(reader) }
            status = waiter.join(LIMITS[:time])&.value
            stop(pid, waiter)
            [status, clean(messages)]
          ensure
            # interrupted
            stop(pid, waiter)
            collect(info_reader) if waiter && info_reader
            messages&.kill
            [reader, writer, info_reader, info_writer].compact.each(&:close)
          end

          # Stop the program, if it still runs.
          # macOS: it has no other process. Linux: all processes of the sandbox end with `bwrap`.
          # @param waiter [Thread, nil] Waits for the end of the program, `nil` if it is not started
          def stop(pid, waiter)
            return unless waiter&.alive?
            ::Process.kill(:KILL, -pid)
            waiter.join
            nil
          rescue Errno::ESRCH
            # ended meanwhile
            nil
          end

          # `bwrap` ends before the process 1 of its sandbox. When `ascli` is the process 1 of a container, it becomes the parent of that process:
          # without this, a zombie is left for each program executed.
          # @param info [IO] Information written by `bwrap`, empty if it failed before the creation of the sandbox
          def collect(info)
            pid = JSON.parse(info.read)['child-pid']
            # Ends at once if `ascli` is not its parent
            ::Process.detach(pid).join(1) if pid
            nil
          rescue JSON::ParserError
            nil
          end

          # Read all, else the program would wait, and keep the start
          def read_messages(reader)
            Thread.current[:messages] = +''
            loop do
              data = reader.readpartial(4096)
              Thread.current[:messages] << data if Thread.current[:messages].bytesize < MAX_MESSAGES
            end
          rescue EOFError, IOError
            nil
          end

          # The messages are also chosen by the file: no control character in the log
          def clean(messages)
            messages.join(1)
            messages[:messages].to_s.byteslice(0, MAX_MESSAGES).force_encoding(Encoding::UTF_8).scrub('?').gsub(/[^[:print:]]+/, ' ').strip
          end

          # Limits of the process, inherited by those that it starts
          def limits
            result = {rlimit_cpu: LIMITS[:cpu], rlimit_fsize: LIMITS[:file], rlimit_nofile: LIMITS[:files], rlimit_core: 0}
            case os
            when Environment::OS_LINUX
              # The number of processes is the one of the user, in all the system: at most the number of tasks of the system
              tasks = File.read('/proc/loadavg')[%r{/(\d+)}, 1].to_i
              result.merge(rlimit_as: LIMITS[:memory], rlimit_nproc: tasks + LIMITS[:processes])
            when Environment::OS_MACOS
              # No limit of memory for a process. The profile refuses to start a process.
              result
            else Aspera.error_unexpected_value(os) { 'OS' }
            end
          end

          # @param path [String] Path of the program
          # @param read [Array<String>] Other paths
          # @return [Array<String>] Existing paths that are readable
          def readable_paths(path, read)
            prefix = PREFIXES.fetch(os).find { |folder| File.realpath(File.dirname(path)).eql?("#{folder}/bin") }
            tool_paths = prefix.nil? ? [] : TOOL_PATHS.fetch(os).map { |name| File.join(prefix, name) }
            (SYSTEM_PATHS.fetch(os) + tool_paths + read).uniq.select { |name| File.exist?(name) }
          end

          # The root folder of the program is empty, with only these paths. No `/proc`, no other program.
          def bwrap_command(path, folder, read)
            mounts = readable_paths(path, read).flat_map do |name|
              # e.g. `/lib` is `usr/lib`
              File.symlink?(name) ? ['--symlink', File.readlink(name), name] : ['--ro-bind', name, name]
            end
            [
              find('bwrap'),
              # user, IPC, processes, network, name of host, control groups
              '--unshare-all', '--die-with-parent', '--new-session', '--cap-drop', 'ALL',
              # Not `--as-pid-1`: the process 1 of the sandbox ends with `bwrap` (`--die-with-parent`), and all the others with it, only if it is
              # a process of `bwrap`. The program can cancel this for itself, and the system does it when the program has its own AppArmor profile
              # (Ubuntu): it would still run after the maximum time.
              '--info-fd', INFO_FD,
              *mounts, '--ro-bind', File.realpath(path), path,
              *DEVICES.flat_map { |name| ['--dev-bind', name, name] },
              '--bind', folder, LINUX_FOLDER, '--chdir', LINUX_FOLDER, '--remount-ro', '/',
              '--', path
            ]
          end

          # What is not allowed is refused: network, services of the system, other processes (their arguments are in `sysctl`)...
          def macos_profile(path, folder, read)
            program = File.realpath(path)
            paths = readable_paths(path, read).flat_map { |name| [name, File.realpath(name)] }.uniq
            parents = (paths + [program, folder]).flat_map { |name| parents(name) }.uniq
            <<~PROFILE
              (version 1)
              (deny default)
              (allow process-exec* (literal #{quote(program)}))
              (allow sysctl-read (sysctl-name-prefix "hw."))
              (allow file-read-metadata #{filters('literal', parents)})
              (allow file-read* #{filters('literal', ['/', program, *DEVICES])} #{filters('subpath', paths + [folder])})
              (allow file-write-data (literal "/dev/null"))
              (allow file-write* #{filters('subpath', [folder])})
            PROFILE
          end

          def filters(type, paths) = paths.map { |path| "(#{type} #{quote(path)})" }.join(' ')

          # @return [Array<String>] Folders that contain the path, except the root
          def parents(path)
            path = File.dirname(path)
            path.eql?('/') ? [] : [path, *parents(path)]
          end

          # String of a profile of `sandbox-exec`
          def quote(path)
            Aspera.assert(path.match?(/\A[[:print:]]+\z/), type: Error) { 'path with a control character' }
            %("#{path.gsub(/["\\]/) { |character| "\\#{character}" }}")
          end
        end
      end
    end
  end
end
