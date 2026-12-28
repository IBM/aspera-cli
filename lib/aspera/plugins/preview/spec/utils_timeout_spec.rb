# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Execution of the external tools: a script that has the name of a tool, first in `PATH`.

require_relative '../utils'
require 'timeout'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(Utils) do
        around do |example|
          Dir.mktmpdir do |folder|
            @folder = folder
            path = ENV.fetch('PATH')
            ENV['PATH'] = [folder, path].join(File::PATH_SEPARATOR)
            example.run
          ensure
            ENV['PATH'] = path
            described_class.tool_timeout = nil
          end
        end

        before { skip('POSIX shell script') if Environment.instance.os.eql?(Environment::OS_WINDOWS) }

        # @param script [String] What the tool `optipng` does
        def tool(script)
          path = File.join(@folder, 'optipng')
          File.write(path, "#!/bin/sh\n#{script}\n")
          File.chmod(0o700, path)
        end

        def pid_file = File.join(@folder, 'pids')

        # @return [Array<Integer>] Processes that the tool wrote in `pid_file`, once it has written the two
        def pids
          Timeout.timeout(20) { sleep(0.05) until File.exist?(pid_file) && File.read(pid_file).lines.size.eql?(2) }
          File.readlines(pid_file).map(&:to_i)
        end

        # A process that is killed does not end at once
        def ended?(pid)
          100.times do
            ::Process.kill(0, pid)
            sleep(0.05)
          end
          false
        rescue Errno::ESRCH
          true
        end

        # Starts another process, and gives the two. It ends after a time, if it is not stopped.
        let(:with_child) { "sleep 30 &\nprintf '%s\\n' $$ $! > '#{pid_file}'\n" }

        it 'stops a tool that never ends, and the processes that it started' do
          tool("#{with_child}wait")
          described_class.tool_timeout = 1
          expect { described_class.silent_execute(:optipng) }.to(raise_error(Error, 'optipng: stopped, not finished in 1 seconds'))
          expect(pids).to(all(satisfy { |pid| ended?(pid) }))
        end

        it 'stops a process that still writes the output of a tool that has ended' do
          tool("#{with_child}exit 0")
          described_class.tool_timeout = 1
          expect { described_class.silent_execute(:optipng) }.to(raise_error(Error, /not finished in 1 seconds/))
          expect(ended?(pids.last)).to(be(true))
        end

        it 'stops the tool when the command is interrupted' do
          tool("#{with_child}wait")
          command = Thread.new { described_class.silent_execute(:optipng) }
          command.report_on_exception = false
          started = pids
          command.raise(Interrupt)
          expect { command.join(10) }.to(raise_error(Interrupt))
          expect(started).to(all(satisfy { |pid| ended?(pid) }))
        end

        it 'gives the output, whatever its size, and the status' do
          tool('head -c 300000 /dev/zero; head -c 200000 /dev/zero >&2; exit 3')
          stdout, stderr, status = described_class.execute(:optipng, mode: :capture, exception: false)
          expect([stdout.size, stderr.size, status.exitstatus]).to(eql([300_000, 200_000, 3]))
        end

        it 'raises the message of a tool that fails' do
          tool('echo "bad $1" >&2; exit 2')
          expect { described_class.silent_execute(:optipng, 'a b') }.to(raise_error(RuntimeError, "Process failed: 2 (bad a b\n)"))
        end

        it 'gives no input to the tool, and its environment' do
          tool('cat; echo "$VALUE"')
          expect(described_class.execute(:optipng, mode: :capture, env: {'VALUE' => 'given'}).first).to(eql("given\n"))
        end

        it 'reports a tool that is not found' do
          ENV['PATH'] = @folder
          expect { described_class.silent_execute(:optipng) }.to(raise_error(Errno::ENOENT))
        end

        it 'has a maximum time by default' do
          expect(described_class.tool_timeout).to(eql(600))
        end
      end
    end
  end
end
