# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `config download`: the file named by the user is the file written, whatever the name given by the server (header `Content-Disposition`).

require 'spec_helper'
require_relative '../lib/aspera/cli/runner'
require 'fileutils'
require 'json'
require 'tmpdir'
require 'webrick'

module Aspera
  module Cli
    RSpec.describe('config download') do
      # Text, so that a failure shows no binary data; large enough to be received in several fragments
      content = Random.new(7).bytes(64 * 1024).unpack1('H*')
      header_filename = 'from_server.bin'

      before(:all) do
        @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
        @server.mount_proc('/named/file.bin') do |_req, res|
          res['Content-Type'] = 'application/octet-stream'
          res['Content-Disposition'] = %Q(attachment; filename="#{header_filename}")
          res.body = content
        end
        @server.mount_proc('/plain/file.bin') do |_req, res|
          res['Content-Type'] = 'application/octet-stream'
          res.body = content
        end
        @server.mount_proc('/data.json') do |_req, res|
          res['Content-Type'] = 'application/json'
          res['Content-Disposition'] = %Q(attachment; filename="#{header_filename}")
          res.body = JSON.generate('a' => 1)
        end
        @thread = Thread.new { @server.start }
        @url = "http://127.0.0.1:#{@server.config[:Port]}"
      end

      after(:all) do
        @server.shutdown
        @thread.join
      end

      let(:home) { Dir.mktmpdir }
      let(:folder) { Dir.mktmpdir }
      let(:destination) { File.join(folder, 'mine.bin') }
      # A file of the folder that has the name given by the server
      let(:other) { File.join(folder, header_filename) }

      before { stub_const('ENV', ENV.to_h.merge('ASCLI_HOME' => home)) }

      after do
        Security.instance.reset
        [home, folder].each { |path| FileUtils.rm_rf(path) }
      end

      # @return [String] Message of the command
      def download(*argv) = Runner.new(['config', 'download', *argv, '--version-check-days=0', '--progress-bar=no']).run_with_result.data

      context 'with a destination file' do
        it 'writes this file, not the one named by the server' do
          expect(download("#{@url}/named/file.bin", destination)).to(eq("Saved to: #{destination}"))
          expect(File.binread(destination)).to(eq(content))
          expect(Dir.children(folder)).to(eq(['mine.bin']))
        end

        it 'keeps a file of the folder that has the name given by the server' do
          File.write(other, 'kept')
          download("#{@url}/named/file.bin", destination)
          expect(File.read(other)).to(eq('kept'))
          expect(File.binread(destination)).to(eq(content))
        end

        it 'replaces the destination file' do
          File.write(destination, 'old')
          download("#{@url}/plain/file.bin", destination)
          expect(File.binread(destination)).to(eq(content))
          expect(Dir.children(folder)).to(eq(['mine.bin']))
        end

        it 'writes a JSON answer to this file' do
          download("#{@url}/data.json", destination)
          expect(JSON.parse(File.read(destination))).to(eq('a' => 1))
          expect(Dir.children(folder)).to(eq(['mine.bin']))
        end

        it 'leaves nothing in the folder when the download fails' do
          expect { download("#{@url}/missing", destination) }.to(raise_error(StandardError))
          expect(Dir.children(folder)).to(be_empty)
        end

        it 'is written at level medium in writable_paths only' do
          security = %Q(--security=@json:{"level":"medium","writable_paths":["#{folder}"]})
          download("#{@url}/named/file.bin", destination, security)
          expect(Dir.children(folder)).to(eq(['mine.bin']))
          Security.instance.reset
          expect { download("#{@url}/named/file.bin", File.join(home, 'mine.bin'), security) }.to(raise_error(BadArgument, /not in security.writable_paths/))
        end
      end

      context 'without destination file' do
        it 'writes in the destination folder the file named by the server' do
          download("#{@url}/named/file.bin", "--to-folder=#{folder}")
          expect(Dir.children(folder)).to(eq([header_filename]))
          expect(File.binread(other)).to(eq(content))
        end

        it 'writes in the destination folder the file named by the URL when the server gives no name' do
          download("#{@url}/plain/file.bin", "--to-folder=#{folder}")
          expect(Dir.children(folder)).to(eq(['file.bin']))
        end
      end
    end
  end
end
