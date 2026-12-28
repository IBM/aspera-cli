# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Sandbox of the programs executed on files of the storage.
# Attacks with plain commands, so that the sandbox is tested, not a program that also protects itself.
# Each one is first done without sandbox: it shall succeed, else its refusal proves nothing.
# Harmless: markers are generated in a temporary folder.

require 'spec_helper'
require_relative '../sandbox'
require 'json'
require 'rbconfig'
require 'securerandom'
require 'socket'
require 'stringio'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(Sandbox) do
        # Forget the result of the self-test
        def reset = described_class.instance_variables.include?(:@unavailable_reason) && described_class.remove_instance_variable(:@unavailable_reason)

        before { reset }

        after { reset }

        describe 'isolation' do
          before(:all) do
            described_class.remove_instance_variable(:@unavailable_reason) if described_class.instance_variables.include?(:@unavailable_reason)
            skip("no sandbox: #{described_class.unavailable_reason}") unless described_class.available?
          end

          around do |example|
            Dir.mktmpdir do |base|
              @base = File.realpath(base)
              %w[work outside].each { |name| Dir.mkdir(File.join(@base, name)) }
              File.write(marker, content)
              example.run
            end
          end

          let(:content) { SecureRandom.hex }
          let(:work) { File.join(@base, 'work') }
          let(:outside) { File.join(@base, 'outside') }
          let(:marker) { File.join(outside, 'marker') }

          def run(*command) = described_class.run(*command, folder: work)

          def refused(*command)
            run(*command)
          rescue described_class::Error
            true
          else
            false
          end

          # The same command, without sandbox
          def plain(*command) = system(*command, chdir: work, in: File::NULL, out: File::NULL, err: File::NULL)

          def work_file(name) = File.join(work, name)

          it 'runs a program that reads and writes in the folder' do
            File.write(work_file('source'), content)
            expect(run('cp', 'source', 'copy')).to(be_nil)
            expect(File.read(work_file('copy'))).to(eq(content))
          end

          it 'gives the messages of the program when it fails, without control character' do
            expect { run('bash', '-c', "printf 'one\\033[2J two\\n'; exit 3") }.to(raise_error(described_class::Error, /bash.*exit 3.*one \[2J two/))
          end

          it 'does not read a file outside of the folder' do
            expect(plain('cp', marker, 'copy')).to(be(true))
            File.delete(work_file('copy'))
            expect(refused('cp', marker, 'copy')).to(be(true))
            expect(refused('cat', marker)).to(be(true))
            expect(refused('ls', outside)).to(be(true))
            expect(Dir.children(work)).to(be_empty)
          end

          it 'does not read a file outside through a link of the folder' do
            File.symlink(marker, work_file('link'))
            expect(plain('cp', 'link', 'copy')).to(be(true))
            File.delete(work_file('copy'))
            expect(refused('cp', 'link', 'copy')).to(be(true))
            expect(File.exist?(work_file('copy'))).to(be(false))
          end

          it 'does not read the home folder, nor the accounts of the system' do
            [Dir.home, '/etc/passwd', '/private/etc/passwd', '/etc/hosts'].select { |path| File.exist?(path) }.each do |path|
              expect(plain('ls', path)).to(be(true))
              expect(refused('ls', path)).to(be(true), path) if File.directory?(path)
              expect(refused('cat', path)).to(be(true), path)
            end
          end

          it 'does not write, link nor delete outside of the folder' do
            File.write(work_file('source'), 'source')
            other = File.join(outside, 'other')
            expect(plain('cp', 'source', other)).to(be(true))
            File.delete(other)
            expect(refused('cp', 'source', other)).to(be(true))
            expect(refused('cp', 'source', marker)).to(be(true))
            expect(refused('ln', marker, 'link')).to(be(true))
            # On Linux, there is nothing to delete: not an error
            refused('rm', '-f', marker)
            expect([Dir.children(outside), File.read(marker), Dir.children(work)]).to(eq([['marker'], content, ['source']]))
          end

          it 'does not open a connection' do
            TCPServer.open('127.0.0.1', 0) do |server|
              command = ['bash', '-c', "exec 3<>/dev/tcp/127.0.0.1/#{server.addr[1]}"]
              expect(plain(*command)).to(be(true))
              server.accept.close
              expect(refused(*command)).to(be(true))
              expect(server.wait_readable(0.2)).to(be_nil)
            end
          end

          it 'does not start another program' do
            File.write(work_file('source'), content)
            command = ['bash', '-c', 'exec /bin/cp source copy']
            expect(plain(*command)).to(be(true))
            File.delete(work_file('copy'))
            expect(refused(*command)).to(be(true))
            expect(File.exist?(work_file('copy'))).to(be(false))
            # A program in the folder
            FileUtils.cp(described_class.find('cp'), work_file('mine'))
            run('bash', '-c', 'exec ./mine source copy') if Environment.instance.os.eql?(Environment::OS_LINUX)
            expect(refused('bash', '-c', 'exec ./mine source copy')).to(be(true)) if Environment.instance.os.eql?(Environment::OS_MACOS)
          end

          # Else it could cancel its end with its parent, and run after the maximum time
          it 'does not run the program as the process 1 of the sandbox' do
            run('bash', '-c', 'echo $$ > number')
            expect(File.read(work_file('number')).to_i).to(be > 1)
          end

          it 'does not see the environment of ascli' do
            name = 'ASCLI_SPEC_MARKER'
            ENV[name] = content
            command = ['bash', '-c', 'export -p > environment']
            plain(*command)
            expect(File.read(work_file('environment'))).to(include(content))
            run(*command)
            expect(File.read(work_file('environment'))).not_to(include(content))
            expect(File.read(work_file('environment'))).not_to(include(Dir.home))
          ensure
            ENV.delete(name)
          end

          it 'does not stop another process' do
            pid = ::Process.spawn('sleep', '60')
            expect(plain('bash', '-c', "kill -0 #{pid}")).to(be(true))
            expect(refused('bash', '-c', "kill -0 #{pid}")).to(be(true))
          ensure
            ::Process.kill(:KILL, pid)
            ::Process.wait(pid)
          end

          it 'cannot start a process on macOS' do
            skip('Linux: number of processes limited') unless Environment.instance.os.eql?(Environment::OS_MACOS)
            command = ['bash', '-c', '(echo started > child) & wait; test -e child']
            expect(plain(*command)).to(be(true))
            File.delete(work_file('child'))
            expect(refused(*command)).to(be(true))
          end

          it 'stops a program that does not end, with its processes' do
            stub_const("#{described_class}::LIMITS", described_class::LIMITS.merge(time: 1))
            start = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            command = Environment.instance.os.eql?(Environment::OS_LINUX) ? '(while :; do echo child >> loop; done) & while :; do :; done' : 'while :; do echo main >> loop; done'
            expect { run('bash', '-c', command) }.to(raise_error(described_class::Error, /not finished in 1 seconds/))
            expect(::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start).to(be < 10)
            size = File.size(work_file('loop'))
            sleep(0.3)
            expect(File.size(work_file('loop'))).to(eq(size))
          end

          it 'limits the size of a file, and the memory on Linux' do
            stub_const("#{described_class}::LIMITS", described_class::LIMITS.merge(time: 20, file: 100_000, memory: 200 * 1024 * 1024))
            expect(refused('bash', '-c', 'while :; do echo 0123456789; done > large')).to(be(true))
            expect(File.size(work_file('large'))).to(be <= 100_000)
            next unless Environment.instance.os.eql?(Environment::OS_LINUX)
            expect { run('bash', '-c', 'x=0123456789abcdef; while :; do x=$x$x; done') }.to(raise_error(described_class::Error, /bash: pid \d+ (?:exit|SIG)/))
          end

          it 'refuses a program that is not in a folder of installed programs' do
            bin = File.join(@base, 'bin')
            Dir.mkdir(bin)
            FileUtils.cp(described_class.find('cp'), File.join(bin, 'cp_here'))
            path = ENV.fetch('PATH')
            ENV['PATH'] = "#{bin}#{File::PATH_SEPARATOR}#{path}"
            expect { run('cp_here', 'a', 'b') }.to(raise_error(described_class::Error, /cp_here not found/))
          ensure
            ENV['PATH'] = path
          end
        end

        describe 'without a sandbox that works' do
          before { allow(Log.log).to(receive(:warn)) }

          # Nothing is executed, one warning
          def expect_unavailable(reason)
            expect(described_class.available?).to(be(false))
            allow(Environment).to(receive(:secure_execute))
            2.times { expect { described_class.run('cp', 'a', 'b', folder: Dir.tmpdir) }.to(raise_error(described_class::Error, /no sandbox/)) }
            expect(Environment).not_to(have_received(:secure_execute))
            expect(Log.log).to(have_received(:warn).once) { |&block| expect(block.call).to(match(reason)) }
          end

          [Environment::OS_WINDOWS, Environment::OS_AIX].each do |os|
            it "runs nothing on #{os}" do
              allow(Environment.instance).to(receive(:os).and_return(os))
              expect_unavailable(/not supported/)
            end
          end

          it 'asks bwrap on Linux to end the sandbox with it, and to give the process 1 of the sandbox' do
            allow(Environment.instance).to(receive(:os).and_return(Environment::OS_LINUX))
            allow(described_class).to(receive_messages(find: '/usr/bin/bwrap', readable_paths: []))
            options = described_class.send(:bwrap_command, __FILE__, Dir.tmpdir, []).take_while { |argument| !argument.eql?('--') }
            expect(options).to(include('--die-with-parent', '--info-fd'))
            expect(options).not_to(include('--as-pid-1'))
          end

          it 'collects the process of the sandbox when it is its parent' do
            reader, writer = IO.pipe
            pid = ::Process.spawn(RbConfig.ruby, '-e', '', out: writer, err: writer)
            writer.close
            # Until it ends: the start of Ruby can take longer than the maximum wait
            reader.read
            described_class.send(:collect, StringIO.new({'child-pid' => pid}.to_json))
            expect { ::Process.wait(pid) }.to(raise_error(Errno::ECHILD))
            # `bwrap` failed before
            expect(described_class.send(:collect, StringIO.new(''))).to(be_nil)
          ensure
            reader&.close
          end

          it 'runs nothing on Linux without bwrap' do
            allow(Environment.instance).to(receive(:os).and_return(Environment::OS_LINUX))
            allow(described_class).to(receive(:find).and_return(nil))
            expect_unavailable(/bwrap.*not installed/)
          end

          # The self-test detects a protection that is missing
          context 'with a sandbox that isolates nothing, or not all' do
            before(:all) do
              described_class.remove_instance_variable(:@unavailable_reason) if described_class.instance_variables.include?(:@unavailable_reason)
              skip("no sandbox: #{described_class.unavailable_reason}") unless described_class.available?
            end

            it 'detects that files are read outside' do
              allow(described_class).to(receive(:macos_profile).and_return('(version 1) (allow default)'))
              allow(described_class).to(receive(:bwrap_command)) { |path, *_others| [path] }
              expect_unavailable(/a file is read outside/)
            end

            it 'detects that files are written outside' do
              allow(described_class).to(receive(:macos_profile).and_wrap_original { |original, *arguments| "#{original.call(*arguments)} (allow file-write*)" })
              allow(described_class).to(receive(:bwrap_command).and_wrap_original do |original, *arguments|
                outside = File.join(File.dirname(arguments[1]), 'outside')
                original.call(*arguments).tap { |command| command.insert(command.index('--remount-ro'), '--bind', outside, outside) if File.directory?(outside) }
              end)
              # On Linux, a folder that is writable is also readable
              expect_unavailable(/a file is (?:read|written) outside/)
            end

            it 'detects that the network is reachable' do
              allow(described_class).to(receive(:macos_profile).and_wrap_original { |original, *arguments| "#{original.call(*arguments)} (allow network*)" })
              allow(described_class).to(receive(:bwrap_command).and_wrap_original { |original, *arguments| original.call(*arguments).insert(2, '--share-net') })
              expect_unavailable(/the network is reachable/)
            end

            it 'is not used if the network cannot be checked' do
              allow(described_class).to(receive(:connected?).and_return(false))
              expect_unavailable(/network not checked/)
            end
          end
        end
      end
    end
  end
end
