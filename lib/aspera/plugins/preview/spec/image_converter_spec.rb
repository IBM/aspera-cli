# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Tests of `POST /images` of command `preview server`: real images, made and converted by ImageMagick (version 6 or 7).
# A format that the installed ImageMagick does not have is skipped.

require 'spec_helper'
require_relative '../stream_servlet'
require_relative 'server_api'
require_relative 'image_samples'
require 'json'
require 'net/http'
require 'securerandom'
require 'timeout'
require 'tmpdir'
require 'zlib'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(ImageConverter) do
        color = [200, 100, 50]
        plain = ['-size', '320x200', 'xc:rgb(200,100,50)']

        # Run ImageMagick of the system, with its own policy
        def magick(*args) = system('magick', 'convert', *args, in: File::NULL, out: File::NULL, err: File::NULL)

        # @return [Array<Integer>] Mean color of an image: red, green, blue, alpha
        def mean_color(file) = IO.popen(['magick', 'convert', file, '-resize', '1x1!', '-depth', '8', 'rgba:-'], 'rb', err: File::NULL, &:read).bytes

        # TIFF structure with one directory
        # @param tags [Array] identifier, type, and values
        # @param data [String] at the end of the file, its position is the value `:data`
        def tiff(tags, data = '')
          formats = {1 => 'C*', 2 => 'a*', 3 => 'S<*', 4 => 'L<*', 5 => 'L<*', 10 => 'l<*'}
          position = 8 + 2 + (tags.size * 12) + 4
          others = ''.b
          entries = tags.map do |id, type, values|
            values = position + 1024 if values.eql?(:data)
            value = [values].flatten.pack(formats[type])
            # text: number of characters, fraction: two numbers
            count = type.eql?(2) ? value.bytesize : [values].flatten.size
            count /= 2 if type.eql?(5) || type.eql?(10)
            if value.bytesize > 4
              offset = [position + others.bytesize].pack('L<')
              others << value.ljust((value.bytesize + 1) / 2 * 2, "\0")
              value = offset
            end
            [id, type, count].pack('S<S<L<') + value.ljust(4, "\0")
          end
          ['II', 42, 8, tags.size].pack('a2S<L<S<') + entries.join + [0].pack('L<') + others.ljust(1024, "\0") + data
        end

        # Camera RAW: one value per pixel, behind a filter of colors
        # @param rgb [Array<Integer>] Color in linear light, 16 bits
        def dng(width, height, rgb)
          data = Array.new(width * height) { |index| rgb[(index / width % 2) + (index % width % 2)] }.pack('S<*')
          matrix = [3.2406, -1.5372, -0.4986, -0.9689, 1.8758, 0.0415, 0.0557, -0.2040, 1.0570].flat_map { |value| [(value * 10_000).round, 10_000] }
          tiff([
            [254, 4, 0], [256, 4, width], [257, 4, height], [258, 3, 16], [259, 3, 1], [262, 3, 32_803], [271, 2, "Test\0"], [272, 2, "Camera\0"],
            [273, 4, :data], [274, 3, 1], [277, 3, 1], [278, 4, height], [279, 4, data.bytesize], [284, 3, 1],
            [33_421, 3, [2, 2]], [33_422, 1, [0, 1, 1, 2]], [50_706, 1, [1, 4, 0, 0]], [50_708, 2, "Test Camera\0"], [50_717, 4, 65_535],
            [50_721, 10, matrix], [50_728, 5, [1, 1, 1, 1, 1, 1]], [50_778, 3, 21]
          ], data)
        end

        # PNG of one bit per pixel, all black: small file, huge image
        def png_bomb(side)
          chunk = ->(type, data) { [data.bytesize].pack('N') + type + data + [Zlib.crc32(type + data)].pack('N') }
          deflate = Zlib::Deflate.new(Zlib::BEST_COMPRESSION)
          data = ''.b
          row = "\0" * ((side / 8) + 1)
          side.times { data << deflate.deflate(row) }
          data << deflate.finish
          "\x89PNG\r\n\x1A\n".b + chunk.call('IHDR', [side, side, 1, 0, 0, 0, 0].pack('NNC5')) + chunk.call('IDAT', data) + chunk.call('IEND', '')
        end

        before(:all) do
          skip('images are not converted on Windows') if Gem.win_platform?
          skip('requires ImageMagick') unless magick('-version')
          @tmp = Dir.mktmpdir
          @docroot = File.join(@tmp, 'root')
          Dir.mkdir(@docroot)
          magick(*plain, "jpeg:#{File.join(@docroot, 'photo.jpg')}")
        end

        after(:all) { FileUtils.rm_rf(@tmp) if @tmp }

        let(:api_key) { SecureRandom.hex(16) }
        let(:max_images) { 2 }
        let(:engine) { StreamEngine.new(docroot: @docroot, max_sessions: 1, max_images: max_images, threads: 2, idle_sec: 60) }
        let(:server) { WebServerSimple.new(URI.parse('http://127.0.0.1:0')) }
        let(:closed) { [] }

        before do
          allow(TempFileManager.instance).to(receive(:global_temp).and_return(@tmp))
          allow(FileSource).to(receive(:new).and_wrap_original do |original, **parameters|
            original.call(**parameters).tap do |source|
              closed.push(false)
              index = closed.size - 1
              allow(source).to(receive(:close).and_wrap_original do |close|
                closed[index] = true
                close.call
              end)
            end
          end)
          server.mount('/', StreamServlet, engine, {api_key: api_key})
          @thread = Thread.new { server.start }
          # a server stopped before it is started would never end
          sleep(0.01) until server.status.eql?(:Running)
        end

        after do
          server.shutdown
          @thread.join
          engine.close
          expect(Dir.glob(File.join(@tmp, 'preview*'))).to(be_empty)
          expect(closed).to(all(be(true)))
        end

        def convert(path, key: api_key, type: 'file', **headers)
          Net::HTTP.start(server.uri.hostname, server.uri.port, read_timeout: 60) do |http|
            http.extend(ServerApi::Checked)
            http.post('/images', JSON.generate({type: type, path: path}), {'Authorization' => "Bearer #{key}", 'Content-Type' => 'application/json', **headers})
          end
        end

        def write(name, content) = File.binwrite(File.join(@docroot, name), content)

        # @return [Array] size in the headers, and file of the result
        def converted(path, codec)
          response = convert(path)
          expect([response.code, response['Content-Type'], response['X-Image-Codec']]).to(eq(['200', 'image/webp', codec]), response.body[0, 100])
          expect(response.to_hash).to(include('cache-control' => ['private, no-store'], 'x-content-type-options' => ['nosniff'], 'content-length' => [response.body.bytesize.to_s]))
          file = File.join(@tmp, 'result.webp')
          File.binwrite(file, response.body)
          [response['X-Image-Width'].to_i, response['X-Image-Height'].to_i, file]
        end

        def webp_size(file) = IO.popen(['magick', 'identify', '-format', '%w %h', file], &:read).split.map(&:to_i)

        def refused(path, **)
          response = convert(path, **)
          [response.code, JSON.parse(response.body)['error']]
        end

        {
          'JPEG'                  => ['a.jpg',     'mjpeg',    *plain],
          'JPEG named as a PNG'   => ['jpeg.png',  'mjpeg',    *plain, 'jpeg:'],
          'JPEG in CMYK'          => ['cmyk.jpg',  'mjpeg',    *plain, '-colorspace', 'CMYK'],
          'PNG'                   => ['a.png',     'png',      *plain],
          'GIF, first image'      => ['a.gif',     'gif',      *plain, 'xc:blue', '-loop', '0'],
          'BMP'                   => ['a.BMP',     'bmp',      *plain],
          'WebP'                  => ['a.webp',    'webp',     *plain],
          'TIFF, 16 bits'         => ['a.tif',     'tiff',     *plain, '-depth', '16'],
          'PSD, layers merged'    => ['a.psd',     'psd',      *plain, 'xc:blue', '-size', '100x100', 'xc:red'],
          'JPEG 2000'             => ['a.jp2',     'jpeg2000', *plain],
          'JPEG 2000 code stream' => ['a.j2k',     'jpeg2000', *plain],
          'DPX'                   => ['a.dpx',     'dpx',      *plain, '-depth', '10'],
          'EXR, linear light'     => ['a.exr',     'exr',      *plain, '-colorspace', 'RGB'],
          'TGA'                   => ['a.tga',     'targa',    *plain],
          'AVIF'                  => ['a.avif',    'av1',      *plain],
          'ICO, PNG inside'       => ['png.ico',   'ico',      '-size', '256x160', plain.last],
          'ICO, BMP inside'       => ['bmp.ico',   'ico',      '-size', '64x40', plain.last],
          'Radiance HDR'          => ['a.hdr',     'hdr',      *plain, '-colorspace', 'RGB'],
          'Cineon'                => ['a.cin',     'cineon',   *plain],
          'SGI'                   => ['a.sgi',     'sgi',      *plain],
          'SGI, compressed'       => ['rle.rgb',   'sgi',      *plain, '-compress', 'RLE', 'sgi:'],
          'DDS'                   => ['a.dds',     'dds',      *plain],
          'PCX'                   => ['a.pcx',     'pcx',      *plain],
          'Sun Raster'            => ['a.ras',     'sunrast',  *plain],
          'QOI'                   => ['a.qoi',     'qoi',      *plain],
          'PPM'                   => ['a.ppm',     'ppm',      *plain],
          'PPM in text'           => ['text.ppm',  'ppm',      *plain, '-compress', 'none'],
          'PPM with a comment'    => ['c.pnm',     'ppm',      *plain, '-set', 'comment', 'a comment'],
          'PAM'                   => ['a.pam',     'pam',      *plain],
          'PFM'                   => ['a.pfm',     'pfm',      *plain]
        }.each do |title, (name, codec, *arguments)|
          it "converts: #{title}" do
            format = arguments.last.end_with?(':') ? arguments.pop : ''
            skip('format not written by this ImageMagick') unless magick(*arguments, "#{format}#{File.join(@docroot, name)}")
            size = arguments[arguments.index('-size') + 1].split('x').map(&:to_i)
            width, height, file = converted("/#{name}", codec)
            expect([width, height]).to(eq(size))
            expect(webp_size(file)).to(eq(size))
            mean_color(file).first(3).zip(color).each { |found, expected| expect(found).to(be_within(6).of(expected)) }
          end
        end

        {'as they are' => :pixels, 'in JPEG' => :jpeg}.each do |title, content|
          it "converts: DICOM, pixels #{title}" do
            magick(*plain, '-quality', '100', File.join(@tmp, 'inside.jpg'))
            data = {pixels: color.pack('C3') * (320 * 200), jpeg: File.binread(File.join(@tmp, 'inside.jpg'))}
            write('a.dcm', ImageSamples.dicom(320, 200, content => data[content]))
            width, height, file = converted('/a.dcm', 'dicom')
            expect([width, height]).to(eq([320, 200]))
            mean_color(file).first(3).zip(color).each { |found, expected| expect(found).to(be_within(6).of(expected)) }
          end
        end

        it 'converts: DICOM and FITS, in gray' do
          write('gray.dcm', ImageSamples.dicom(32, 20, pixels: "\x40\xA0" * 320, gray: true))
          expect(mean_color(converted('/gray.dcm', 'dicom').last).first(3)).to(all(be_within(6).of(0x70)))
          magick('-size', '32x20', 'xc:gray(100)', File.join(@docroot, 'gray.fits'))
          expect(mean_color(converted('/gray.fits', 'fits').last).first(3)).to(all(be_within(6).of(100)))
        end

        it 'converts: CUR' do
          magick('-size', '64x40', plain.last, "ico:#{File.join(@tmp, 'a.ico')}")
          content = File.binread(File.join(@tmp, 'a.ico'))
          # type, and position of the pointer
          content[2] = "\x02"
          content[10, 4] = [3, 4].pack('v2')
          write('a.cur', content)
          width, height, file = converted('/a.cur', 'cur')
          expect([width, height]).to(eq([64, 40]))
          mean_color(file).first(3).zip(color).each { |found, expected| expect(found).to(be_within(6).of(expected)) }
        end

        it 'converts: XCF, visible layers merged' do
          layers = [{width: 320, height: 200, rgb: [0, 0, 255], visible: false}, {width: 160, height: 200, rgb: color, x: 160}, {width: 320, height: 200, rgb: color}]
          write('a.xcf', ImageSamples.xcf(320, 200, layers))
          width, height, file = converted('/a.xcf', 'xcf')
          expect([width, height]).to(eq([320, 200]))
          mean_color(file).first(3).zip(color).each { |found, expected| expect(found).to(be_within(6).of(expected)) }
          layers[1][:rgb] = [0, 0, 0]
          write('a.xcf', ImageSamples.xcf(320, 200, layers))
          mean_color(converted('/a.xcf', 'xcf').last).first(3).zip(color).each { |found, expected| expect(found).to(be_within(6).of(expected / 2)) }
        end

        it 'converts: camera RAW (DNG), if ImageMagick has LibRaw' do
          skip('ImageMagick without LibRaw') unless %x(magick convert -version).match?(/^Delegates.*\braw\b/)
          write('a.dng', dng(640, 400, [40_000, 20_000, 5_000]))
          width, height, file = converted('/a.dng', 'dng')
          expect([width, height]).to(eq([640, 400]))
          red, green, blue = mean_color(file)
          expect([red > green, green > blue + 20]).to(eq([true, true]))
        end

        it 'reduces a large image, turns it, and removes its metadata' do
          magick('-size', '5000x100', 'gradient:red-blue', File.join(@tmp, 'wide.jpg'))
          content = File.binread(File.join(@tmp, 'wide.jpg'))
          exif = "Exif\0\0".b + tiff([[270, 2, "secret place\0"], [274, 3, 6]])
          write('wide.jpg', content.byteslice(0, 2) + ["\xFF\xE1".b, exif.bytesize + 2].pack('a2n') + exif + content.byteslice(2..))
          width, height, file = converted('/wide.jpg', 'mjpeg')
          expect([width, height]).to(eq([100, 5000]))
          expect(webp_size(file)).to(eq([51, 2560]))
          expect(File.binread(file)).not_to(match(/secret place|EXIF|Exif|ICCP|XMP/n))
        end

        it 'keeps the transparency' do
          magick('-size', '50x50', 'xc:rgba(255,0,0,0.5)', File.join(@docroot, 'half.png'))
          expect(mean_color(converted('/half.png', 'png').last).last).to(be_within(2).of(128))
        end

        svg = '<?xml version="1.0"?><svg xmlns="http://www.w3.org/2000/svg" width="50" height="50"><rect width="50" height="50" fill="red"/></svg>'
        mvg = ['push graphic-context', 'fill red', 'rectangle 0,0 50,50', 'pop graphic-context', ''].join("\n")
        msl = '<?xml version="1.0"?><image><read filename="xc:red[50x50]"/></image>'
        {
          'empty file'         => ['empty.jpg', ''],
          'text'               => ['text.jpg', 'not an image'],
          'SVG'                => ['a.svg', svg],
          'SVG named as a PNG' => ['svg.png', svg],
          'SVG named as a JPG' => ['svg.jpg', svg],
          'SVG named as a TGA' => ['svg.tga', svg],
          'SVG named as a RAW' => ['svg.dng', svg],
          'MVG named as a PNG' => ['mvg.png', mvg],
          'MSL named as a JPG' => ['msl.jpg', msl],
          'PDF named as a JPG' => ['pdf.jpg', "%PDF-1.4\n"],
          'list of files'      => ['@list.png', '/etc/passwd'],
          'damaged PNG'        => ['bad.png', "\x89PNG\r\n\x1A\nnothing"],
          'TIFF named as RAW'  => ['tiff.cr2', "II*\0\x08\0\0\0\0\0"],
          'SVG named as a DCM' => ['svg.dcm', svg],
          'SVG named as an ICO' => ['svg.ico', svg],
          'SVG named as a PCX' => ['svg.pcx', svg],
          'SVG in a DICOM'     => ['jpeg.dcm', ImageSamples.dicom(50, 50, jpeg: svg)],
          'SVG in an ICO'      => ['png.ico', [0, 1, 1, 50, 50, 0, 0, 1, 32, svg.bytesize, 22].pack('v3C4vvVV') + svg]
        }.each do |title, (name, content)|
          it "refuses: #{title}" do
            write(name, content)
            expect(refused("/#{name}")).to(eq(%w[422 format_not_supported]))
          end
        end

        it 'refuses an image of too many pixels, or a file too large, at once' do
          write('bomb.png', png_bomb(30_000))
          write('large.jpg', "\xFF\xD8\xFF")
          File.truncate(File.join(@docroot, 'large.jpg'), (512 * 1024 * 1024) + 1)
          start = Time.now
          %w[/bomb.png /large.jpg].each { |path| expect(refused(path)).to(eq(%w[422 format_not_supported])) }
          expect(Time.now - start).to(be < 5)
        end

        it 'gives the same errors as a session for the key, the request and the path' do
          expect(refused('/photo.jpg', key: 'other')).to(eq(%w[401 unauthorized]))
          expect(convert('/photo.jpg', 'Origin' => 'https://other.example.com').code).to(eq('403'))
          expect(refused('/photo.jpg', type: 'other')).to(eq(%w[400 invalid_source]))
          expect(refused('/none.jpg')).to(eq(%w[404 not_found]))
          File.binwrite(File.join(@tmp, 'result.webp'), '')
          expect(refused('/../result.webp')).to(eq(%w[400 invalid_source]))
        end

        it 'answers 502 when the source fails' do
          allow(engine).to(receive(:open_source).and_raise(Transfer::Error, 'No such file'))
          expect(refused('/photo.jpg')).to(eq(%w[502 source_unavailable]))
        end

        it 'does not start ascp for a file too large' do
          allow(AscpSource).to(receive(:new))
          expect { engine.image({'type' => 'ascp', 'path' => '/a.jpg', 'size' => 10**12}) }.to(raise_error(StreamSession::FormatError, /too large/))
          expect(AscpSource).not_to(have_received(:new))
        end

        # The format is never one of these: this checks that the policy would stop them
        {'svg' => svg, 'mvg' => mvg, 'msl' => msl, 'text' => 'abc', 'pdf' => "%PDF-1.4\n"}.each do |format, content|
          it "has a policy of ImageMagick that refuses #{format}" do
            write('policy.bin', content)
            allow(described_class).to(receive(:format).and_return([format, format]))
            expect { engine.image({'type' => 'file', 'path' => '/policy.bin'}) }.to(raise_error(StreamSession::FormatError, /not (?:authorized|allowed).*policy/))
          end
        end

        context 'with one image at the same time' do
          let(:max_images) { 1 }

          it 'refuses a second image at once, until the first one is converted' do
            reading = Queue.new
            go = Queue.new
            allow(described_class).to(receive(:format).and_wrap_original do |original, *arguments|
              reading.push(true)
              go.pop
              original.call(*arguments)
            end)
            first = Thread.new { convert('/photo.jpg').code }
            # else this would wait forever when the image is refused before its format is read
            expect(reading.pop(timeout: 30)).to(be(true))
            expect(refused('/photo.jpg')).to(eq(%w[503 engine_busy]))
            2.times { go.push(true) }
            expect(first.value).to(eq('200'))
            expect(convert('/photo.jpg').code).to(eq('200'))
          end
        end

        # Shell script, and `ps`
        context 'with a conversion that does not end', if: !Gem.win_platform? do
          let(:pid_file) { File.join(@tmp, 'pids') }

          before do
            engine
            # ImageMagick that starts another process
            bin = File.join(@tmp, 'bin')
            FileUtils.mkdir_p(bin)
            File.write(File.join(bin, 'magick'), "#!/bin/sh\nsleep 60 &\necho $$ $! > #{pid_file}.new\nmv #{pid_file}.new #{pid_file}\nwait\n", perm: 0o755)
            @path = ENV.fetch('PATH')
            ENV['PATH'] = "#{bin}:#{@path}"
          end

          after do
            ENV['PATH'] = @path
            FileUtils.rm_f(pid_file)
          end

          # A zombie has ended: in a container, the first process may not collect it
          def running?(pid) = !IO.popen(['ps', '-o', 'stat=', '-p', pid.to_s], &:read).strip.match?(/\A(Z|\z)/)

          # @return [Array<Integer>] Once they are started
          def pids
            Timeout.timeout(10) { sleep(0.05) until File.exist?(pid_file) }
            File.read(pid_file).split.map(&:to_i)
          end

          def expect_ended(found)
            sleep(0.2)
            expect(found.map { |pid| running?(pid) }).to(eq([false, false]))
          end

          it 'ends ImageMagick, with its processes, when the time is over' do
            stub_const("#{StreamEngine}::OPEN_TIMEOUT_SEC", 1)
            expect(refused('/photo.jpg')).to(eq(%w[504 source_too_slow]))
            expect_ended(pids)
          end

          it 'ends ImageMagick, with its processes, when the server stops' do
            request = Thread.new { refused('/photo.jpg') }
            found = pids
            server.shutdown
            @thread.join(5)
            expect(request.value).to(eq(%w[503 engine_busy]))
            expect_ended(found)
          end
        end

        it 'does not convert images on Windows, and tells why in the log' do
          allow(Environment.instance).to(receive(:os).and_return(Environment::OS_WINDOWS))
          allow(Log.log).to(receive(:warn))
          expect(described_class.available?).to(be(false))
          expect(Log.log).to(have_received(:warn).with(/not converted on Windows/))
        end

        it 'answers an error, and tells why in the log, when ImageMagick is not installed' do
          allow(Utils).to(receive(:silent_execute).with(:magick, any_args).and_raise(Errno::ENOENT, 'magick'))
          expect(Log.log).to(receive(:warn)) { |&block| expect(block.call).to(match(/ImageMagick cannot be executed.*No such file/)) }
          other = StreamEngine.new(docroot: @docroot, max_sessions: 1, max_images: 1, threads: 1, idle_sec: 60)
          expect { other.image({'type' => 'file', 'path' => '/photo.jpg'}) }.to(raise_error(StreamSession::FormatError, /not converted by this server/))
          expect(closed).to(be_empty)
        ensure
          other&.close
        end
      end
    end
  end
end
