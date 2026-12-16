# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests of command `preview server`: HTTP server on a free port, with real videos made by ffmpeg.
# Sources of type `ascp`: the transfer agent is doubled, no transfer server needed.

require 'spec_helper'
require_relative '../../../cli/context'
require_relative '../../../cli/parser'
require_relative '../commands'
require_relative '../stream_servlet'
require 'json'
require 'net/http'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(StreamServlet) do
        api_key = SecureRandom.hex(16)
        page_origin = 'https://shares.example.com'

        before(:all) do
          skip('requires ffmpeg and ffprobe') unless %w[ffmpeg ffprobe].all? { |tool| system(tool, '-version', out: File::NULL, err: File::NULL) }
          @tmp = Dir.mktmpdir
          @docroot = File.join(@tmp, 'root')
          Dir.mkdir(@docroot)
          @outside = File.join(@tmp, 'outside.mxf')
          system(
            'ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=640x360:r=25', '-f', 'lavfi', '-i', 'sine', '-t', '40',
            '-c:v', 'mpeg2video', '-c:a', 'pcm_s16le', '-ar', '48000', @outside, exception: true
          )
          FileUtils.cp(@outside, File.join(@docroot, 'a b.mxf'))
          File.symlink(@outside, File.join(@docroot, 'link.mxf'))
          File.mkfifo(File.join(@docroot, 'pipe.mxf'))
          File.write(File.join(@docroot, 'empty.mp4'), '')
          File.write(File.join(@docroot, 'text.mp4'), 'not a video')
          File.write(File.join(@docroot, 'concat.mp4'), "ffconcat version 1.0\nfile '#{@outside}'\n")
          File.write(File.join(@docroot, 'hls.mp4'), "#EXTM3U\n#EXT-X-TARGETDURATION:6\n#EXTINF:6,\n#{@outside}\n#EXT-X-ENDLIST\n")
        end

        after(:all) { FileUtils.rm_rf(@tmp) if @tmp }

        let(:max_sessions) { 4 }
        let(:idle_sec) { 60 }
        let(:engine) { StreamEngine.new(docroot: @docroot, max_sessions: max_sessions, threads: 2, idle_sec: idle_sec) }
        let(:server) { WebServerSimple.new(URI.parse('http://127.0.0.1:0')) }
        let(:http) { Net::HTTP.start(server.uri.hostname, server.uri.port, read_timeout: 60) }

        before do
          allow(TempFileManager.instance).to(receive(:global_temp).and_return(@tmp))
          server.mount('/', described_class, engine, {api_key: api_key, allowed_origin: page_origin})
          @thread = Thread.new { server.start }
        end

        after do
          http.finish
          server.shutdown
          @thread.join
          engine.close
          expect(Dir.glob(File.join(@tmp, 'preview*'))).to(be_empty)
        end

        def open_video(spec, key:)
          http.post('/sessions', JSON.generate(spec), {'Authorization' => "Bearer #{key}", 'Content-Type' => 'application/json'})
        end

        def first_time(init, segment)
          file = File.join(@tmp, 'segment.mp4')
          File.binwrite(file, init + segment)
          Utils.execute(
            :ffprobe, '-v', 'error', '-select_streams', 'v', '-show_entries', 'packet=pts_time', '-read_intervals', '%+#1', '-of', 'csv=p=0', file, mode: :capture
          ).first.to_f
        end

        it 'gives segments in any order, at their place in the time of the video' do
          response = open_video({type: 'file', path: '/a b.mxf'}, key: api_key)
          expect(response.code).to(eq('201'))
          session = JSON.parse(response.body)
          expect(session).to(include('width' => 640, 'height' => 360, 'video_codec' => 'mpeg2video', 'audio' => true, 'duration' => be_within(0.1).of(40)))
          base = session['playlist'].delete_suffix('index.m3u8')
          playlist = http.get(session['playlist'], {'Origin' => page_origin})
          expect(playlist['Access-Control-Allow-Origin']).to(eq(page_origin))
          expect(playlist.body.scan('#EXTINF').size).to(eq(7))
          init = http.get("#{base}init.mp4").body
          [0, 5, 1, 6, 2].each do |number|
            segment = http.get("#{base}#{number}.m4s")
            expect(segment.code).to(eq('200'))
            expect(first_time(init, segment.body)).to(be_within(0.1).of(number * 6))
          end
          %w[7.m4s probe.json ..%2f..%2foutside.mxf].each { |name| expect(http.get("#{base}#{name}").code).to(eq('404')) }
        end

        {
          'missing file'            => ['/none.mxf',        '404', 'not_found'],
          'path above the docroot'  => ['/../outside.mxf',  '400', 'invalid_source'],
          'link out of the docroot' => ['/link.mxf',        '400', 'invalid_source'],
          'named pipe'              => ['/pipe.mxf',        '400', 'invalid_source'],
          'folder'                  => ['/',                '400', 'invalid_source'],
          'no path'                 => [nil,                '400', 'invalid_source'],
          'empty file'              => ['/empty.mp4',       '422', 'format_not_supported'],
          'text file'               => ['/text.mp4',        '422', 'format_not_supported'],
          'list of files'           => ['/concat.mp4',      '422', 'format_not_supported'],
          'playlist'                => ['/hls.mp4',         '422', 'format_not_supported']
        }.each do |title, (path, code, error)|
          it "refuses: #{title}" do
            response = open_video({type: 'file', path: path}, key: api_key)
            expect([response.code, JSON.parse(response.body)]).to(eq([code, {'error' => error}]))
          end
        end

        it 'refuses a request without the key, from another web page, or that is not understood' do
          expect(open_video({type: 'file', path: '/a b.mxf'}, key: 'other').code).to(eq('401'))
          expect(http.delete('/sessions/abc').code).to(eq('401'))
          expect(http.get('/play/abc/index.m3u8', {'Origin' => 'https://other.example.com'}).code).to(eq('403'))
          expect(http.get('/play/abc/index.m3u8').code).to(eq('404'))
          expect(open_video({type: 'other', path: '/a b.mxf'}, key: api_key).code).to(eq('400'))
          expect(open_video([], key: api_key).code).to(eq('400'))
          expect(http.get('/health').code).to(eq('200'))
        end

        context 'with one session' do
          let(:max_sessions) { 1 }

          it 'refuses a second session, until the first one is deleted; a refused video takes no place' do
            video = {type: 'file', path: '/a b.mxf'}
            expect(open_video({type: 'file', path: '/none.mxf'}, key: api_key).code).to(eq('404'))
            session = JSON.parse(open_video(video, key: api_key).body)
            expect(open_video(video, key: api_key).code).to(eq('503'))
            expect(http.delete("/sessions/#{session['id']}", {'Authorization' => "Bearer #{api_key}"}).code).to(eq('204'))
            expect(http.get(session['playlist']).code).to(eq('404'))
            expect(open_video(video, key: api_key).code).to(eq('201'))
          end
        end

        context 'with a short idle time' do
          let(:idle_sec) { 1 }

          it 'closes a session that is not used' do
            session = JSON.parse(open_video({type: 'file', path: '/a b.mxf'}, key: api_key).body)
            sleep(3.5)
            expect(http.get(session['playlist']).code).to(eq('404'))
          end
        end
      end

      RSpec.describe(AscpSource) do
        block = 8 * 1024 * 1024
        size = (2 * block) + 100
        spec = {'remote_host' => 'hsts.example.com', 'remote_user' => 'xfer'}

        # Replaces agent `direct`: answers as `ascp` on the management port
        let(:agent) { instance_double(Direct::Agent) }
        let(:commands) { [] }
        let(:folder) { File.join(Dir.mktmpdir, 'source') }
        let(:thread) { Thread.new { sleep } }
        let(:failing) { [] }

        before do
          callback = nil
          allow(Direct::Agent).to(receive(:new)) do |management_cb:, **|
            callback = management_cb
            agent
          end
          allow(agent).to(receive(:start_transfer)) do |transfer_spec|
            @transfer_spec = transfer_spec
            Thread.new { callback.call({'Type' => 'SESSION'}) }
            'job'
          end
          allow(agent).to(receive(:sessions_by_job).and_return([{thread: thread, io: true}]))
          allow(agent).to(receive(:send_command)) do |command, id:|
            expect(id).to(eq('job'))
            commands.push(command)
            next thread.kill if command['type'].eql?('DONE')
            Thread.new do
              first, last = command['file_bytes'].split(':').map(&:to_i)
              # the destination is relative to the one of the session
              file_path = File.join(@transfer_spec['destination_root'], command['destination'])
              next callback.call({'Type' => 'FILEERROR', 'File' => file_path, 'Description' => 'No such file'}) if failing.include?(first)
              File.open(file_path, 'wb') { |file| file.pwrite((first / block).to_s * (last - first), first) }
              callback.call({'Type' => 'STOP', 'File' => file_path})
            end
          end
        end

        after { thread.kill }

        def source(**) = described_class.new(path: '/a.mov', size: 1, transfer_spec: {}, folder: folder, **)

        it 'reads blocks received by one persistent session, asked once and in advance' do
          ascp = source(size: size, transfer_spec: spec)
          expect(@transfer_spec).to(include('keepalive' => true, 'direction' => 'receive', 'remote_host' => 'hsts.example.com'))
          expect(ascp.read(block - 2, 10)).to(eq('00'))
          expect(commands.map { |command| command['file_bytes'] }).to(eq(["0:#{block}", "#{block}:#{2 * block}", "#{2 * block}:#{size}"]))
          expect(ascp.read(2 * block, 1000)).to(eq('2' * 100))
          expect(commands.size).to(eq(3))
          ascp.close
          expect(commands.last).to(eq({'type' => 'DONE', 'operation' => 'Shutdown'}))
          expect(File.exist?(folder)).to(be(false))
        end

        it 'fails when ascp reports an error on the file' do
          failing.push(0)
          ascp = source(size: size, transfer_spec: spec)
          expect { ascp.read(0, 10) }.to(raise_error(Transfer::Error, 'No such file'))
          ascp.close
        end

        it 'fails when ascp ends' do
          ascp = source(size: size, transfer_spec: spec)
          allow(agent).to(receive(:send_command))
          thread.kill
          expect { ascp.read(0, 10) }.to(raise_error(Transfer::Error, /ended/))
          ascp.close
        end

        {
          'no size'           => {size: nil, transfer_spec: spec},
          'no path'           => {path: '', size: 1, transfer_spec: spec},
          'no host'           => {size: 1, transfer_spec: {'remote_user' => 'xfer'}},
          'option of ascp'    => {size: 1, transfer_spec: spec.merge('remote_user' => '-x')},
          'other parameter'   => {size: 1, transfer_spec: spec.merge('ssh_args' => ['-oProxyCommand=x'])},
          'type of the value' => {size: 1, transfer_spec: spec.merge('ssh_port' => '22 -x')}
        }.each do |title, parameters|
          it "refuses: #{title}" do
            expect { source(**parameters) }.to(raise_error(ParameterError))
            expect(agent).not_to(have_received(:start_transfer))
          end
        end
      end
    end
  end
end
