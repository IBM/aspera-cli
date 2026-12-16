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
require_relative 'server_api'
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
            '-c:v', 'mpeg2video', '-c:a', 'pcm_s16le', '-ar', '48000', '-timecode', '01:02:03:04', @outside, exception: true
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
        let(:engine) { StreamEngine.new(docroot: @docroot, max_sessions: max_sessions, max_images: 1, threads: 2, idle_sec: idle_sec) }
        let(:server) { WebServerSimple.new(URI.parse('http://127.0.0.1:0')) }
        let(:http) { Net::HTTP.start(server.uri.hostname, server.uri.port, read_timeout: 60).extend(ServerApi::Checked) }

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
          expect(session).to(include('bit_rate' => be > 100_000, 'frame_rate' => 25.0, 'pixel_format' => 'yuv420p', 'timecode' => '01:02:03:04'))
          expect(session['audio_tracks']).to(eq([{'codec' => 'pcm_s16le', 'channels' => 1, 'sample_rate' => 48_000}]))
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

        it 'tells when a video takes too long to open' do
          session = StreamSession.new(source: nil, url: "#{server.uri}/none", folder: @tmp, threads: 1)
          expect { session.probe(0) }.to(raise_error(StreamSession::SlowError))
          allow(StreamSession).to(receive(:new).and_wrap_original do |original, **parameters|
            original.call(**parameters).tap { |video| allow(video).to(receive(:probe).and_raise(StreamSession::SlowError)) }
          end)
          response = open_video({type: 'file', path: '/a b.mxf'}, key: api_key)
          expect([response.code, JSON.parse(response.body)]).to(eq(['504', {'error' => 'source_too_slow'}]))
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

      RSpec.describe(SourceServlet) do
        # Gives parts of 100 bytes
        let(:source) { instance_double(AscpSource, size: 1000) }
        let(:reads) { [] }
        let(:server) { WebServerSimple.new(URI.parse('http://127.0.0.1:0')) }

        before do
          allow(source).to(receive(:read)) do |offset, length|
            reads.push(offset)
            'x' * [length, 100].min
          end
          server.mount('/', described_class, instance_double(StreamEngine, session: instance_double(StreamSession, source: source)))
          @thread = Thread.new { server.start }
        end

        after do
          server.shutdown
          @thread.join
        end

        it 'gives all the parts to a client that reads on' do
          response = Net::HTTP.get_response(URI.parse("#{server.uri}/id"), {'Range' => 'bytes=100-'})
          expect([response.code, response.body.size, reads]).to(eq(['206', 900, (1..9).map { |number| number * 100 }]))
        end

        it 'reads no other part for a client that has closed its connection' do
          TCPSocket.open(server.uri.hostname, server.uri.port) do |socket|
            socket.write("GET /id HTTP/1.1\r\nHost: #{server.uri.hostname}\r\nRange: bytes=100-\r\n\r\n")
            socket.readpartial(10)
          end
          sleep(0.3)
          expect(reads).to(eq([100]))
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
        # of the file, else each byte is the number of its block
        let(:content) { nil }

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
              data = content ? content.byteslice(first, last - first) : (first / block).to_s * (last - first)
              File.open(file_path, 'wb') { |file| file.pwrite(data, first) }
              callback.call({'Type' => 'STOP', 'File' => file_path})
            end
          end
        end

        after { thread.kill }

        def source(**) = described_class.new(path: '/a.mov', size: 1, transfer_spec: {}, folder: folder, **)

        def asked = commands.filter_map { |command| command['file_bytes']&.split(':')&.map(&:to_i) }

        it 'reads blocks received by one persistent session, asked once' do
          ascp = source(size: size, transfer_spec: spec)
          expect(@transfer_spec).to(include('keepalive' => true, 'direction' => 'receive', 'remote_host' => 'hsts.example.com'))
          expect(ascp.read(block - 2, 10)).to(eq('00'))
          expect(asked).to(eq([[0, block], [block, 2 * block], [2 * block, size]]))
          expect(ascp.read(2 * block, 1000)).to(eq('2' * 100))
          expect(commands.size).to(eq(3))
          ascp.close
          expect(commands.last).to(eq({'type' => 'DONE', 'operation' => 'Shutdown'}))
          expect(File.exist?(folder)).to(be(false))
        end

        it 'asks both ends first, the next blocks in advance, and fewer blocks after a jump' do
          ascp = source(size: 20 * block, transfer_spec: spec)
          blocks = -> { asked.map { |first, _last| first / block } }
          expect(blocks.call).to(eq([0, 19, 1]))
          ascp.read(10 * block, 10)
          expect(blocks.call[3..]).to(eq([10, 11]))
          # in sequence: same block, then next block
          ascp.read((10 * block) + 10, 10)
          expect(blocks.call[5..]).to(eq([12, 13, 14]))
          ascp.read(11 * block, 10)
          expect(blocks.call[8..]).to(eq([15]))
          ascp.close
        end

        it 'keeps a limited number of blocks, and both ends' do
          ascp = source(size: 100 * block, transfer_spec: spec)
          60.times { |index| ascp.read((index + 1) * block, 1) }
          files = Dir.children(folder)
          # 48 blocks kept, of which the 4 asked in advance are maybe not yet received
          expect(files.size).to(be_between(44, 53))
          expect(files).to(include('block0', 'block99', 'block60'))
          expect(files).not_to(include('block1'))
          ascp.close
        end

        context 'with a MXF' do
          partitions = [0, 20_000_000, 30_000_000, 40_000_000]
          let(:content) do
            data = "\0".b * 50_000_000
            key = ['060e2b34020501010d01020101020400'].pack('H*')
            partitions.each { |offset| data[offset, 20] = key + [offset].pack('N') }
            data + ['060e2b34020501010d0102010111010030'].pack('H*') + partitions.map { |offset| [1, offset].pack('NQ>') }.join + [69].pack('N')
          end

          it 'asks all the partitions at once, and reads them without their blocks' do
            ascp = source(size: content.bytesize, transfer_spec: spec)
            commands_at_opening = commands.size
            expect(asked.map(&:first).last(4)).to(eq(partitions.reverse))
            [30_000_000, 20_000_000].each { |offset| expect(ascp.read(offset + 16, 4).unpack1('N')).to(eq(offset)) }
            # the read stops at the end of the part received
            expect(ascp.read(20_000_000, 1_000_000).bytesize).to(eq(32 * 1024))
            expect(commands.size).to(eq(commands_at_opening))
            expect(ascp.read(20_000_000 + (32 * 1024), 10)).to(eq("\0" * 10))
            expect(commands.size).to(be > commands_at_opening)
            ascp.close
          end

          it 'reads the block when a partition is not received' do
            failing.push(20_000_000)
            ascp = source(size: content.bytesize, transfer_spec: spec)
            expect(ascp.read(20_000_016, 4).unpack1('N')).to(eq(20_000_000))
            ascp.close
          end

          it 'plays a file whose end is not received' do
            failing.push(5 * block)
            ascp = source(size: content.bytesize, transfer_spec: spec)
            expect(asked.map(&:first)).to(eq([0, 5 * block, block]))
            expect(ascp.read(0, 1).bytesize).to(eq(1))
            ascp.close
          end
        end

        it 'fails when ascp reports an error on the file' do
          failing.push(0)
          ascp = source(size: size, transfer_spec: spec)
          expect { ascp.read(0, 10) }.to(raise_error(Transfer::Error, 'No such file'))
          ascp.close
        end

        it 'fails when ascp ends' do
          ascp = source(size: 10 * block, transfer_spec: spec)
          allow(agent).to(receive(:send_command))
          thread.kill
          expect { ascp.read(5 * block, 10) }.to(raise_error(Transfer::Error, /ended/))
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
