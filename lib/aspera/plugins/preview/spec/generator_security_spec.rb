# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Generator of previews on files of the storage, which come from anybody who can upload: the tools must not read other local files,
# run programs, or interpret the content as commands. Real ImageMagick and `ffmpeg`, harmless files only (markers in a temporary folder).
# A tool that is not installed skips its tests.

# spellchecker:ignore viewbox conv libx nendobj nendstream nstartxref

require 'spec_helper'
require_relative '../generator'
require_relative 'image_samples'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(Generator) do
        # @return [Boolean] `true` if the command succeeds (tools of the system, without the policy of the plugin)
        def run(*command) = system(*command, in: File::NULL, out: File::NULL, err: File::NULL)

        # @return [String] Pixels and size of an image, to compare images
        def pixels(file) = IO.popen(['magick', 'convert', file, '-print', '%wx%h:', 'rgb:-'], 'rb', err: File::NULL, &:read)

        # @return [Array<Integer>] Mean color: red, green, blue
        def color(file) = IO.popen(['magick', 'convert', file, '-resize', '1x1!', '-depth', '8', 'rgb:-'], 'rb', err: File::NULL, &:read).bytes

        # PDF of one page: a square filled with a color
        # @param fill [String] Operator of the color, e.g. `0 0 1 rg` (RGB) or `0 1 1 0 k` (CMYK)
        def pdf(fill)
          content = "#{fill} 0 0 100 100 re f"
          objects = ['<< /Type /Catalog /Pages 2 0 R >>', '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
                     '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Contents 4 0 R >>', "<< /Length #{content.bytesize} >>\nstream\n#{content}\nendstream"]
          data = "%PDF-1.4\n".b
          offsets = objects.each_with_index.map { |object, index| data.size.tap { data << "#{index + 1} 0 obj\n#{object}\nendobj\n" } }
          xref = data.size
          data << "xref\n0 #{objects.size + 1}\n0000000000 65535 f \n" << offsets.map { |offset| format("%010d 00000 n \n", offset) }.join
          data << "trailer\n<< /Size #{objects.size + 1} /Root 1 0 R >>\nstartxref\n#{xref}\n%%EOF\n"
        end

        def write(name, content) = File.join(@tmp, name).tap { |path| File.binwrite(path, content) }

        # @param source [String] Name of the file in the temporary folder
        # @param format [Symbol] Format of the preview
        # @return [Generator]
        def generator(source, format = :png, mime: nil, **values)
          properties = Schema::Registry.instance.reader(Generator::OPTIONS_SCHEMA).current['properties']
          defaults = properties.to_h { |name, property| [name.to_sym, property.key?('enum') ? property['default']&.to_sym : property['default']] }
          options = Generator::Options.new(**defaults, thumb_text_font: @font, **values)
          described_class.new(File.join(@tmp, source), File.join(@tmp, 'out', "preview.#{format}"), options, File.join(@tmp, 'work'), mime: mime)
        end

        # @return [String] Path of the preview
        def generate(...) = generator(...).tap(&:generate).destination

        # Image that draws a local file
        def svg(path) = %(<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="64" height="64"><image xlink:href="#{path}" width="64" height="64"/></svg>)

        before(:all) do
          @tmp = Dir.mktmpdir
          FileUtils.mkdir_p([File.join(@tmp, 'out'), File.join(@tmp, 'work')])
          @magick = run('magick', 'convert', '-version')
          @optipng = run('optipng', '-version')
          @ffmpeg = run('ffmpeg', '-version')
          if @magick
            fonts = Utils.parse_magick_fonts(IO.popen(%w[magick identify -list font], err: File::NULL, &:read))[:fonts].map { |font| font[:name] }
            @font = fonts.include?('Courier') ? 'Courier' : fonts.find { |name| !name.empty? }
            run('magick', 'convert', '-size', '64x48', 'xc:red', "png:#{File.join(@tmp, 'marker.png')}")
            run('magick', 'convert', '-size', '64x48', 'xc:green', "png:#{File.join(@tmp, 'photo.png')}")
            run('magick', 'convert', '-size', '64x48', 'xc:blue', "jpeg:#{File.join(@tmp, 'photo.jpg')}")
            run('magick', 'convert', '-size', '64x48', 'xc:red', "jpeg:#{File.join(@tmp, 'red.jpg')}")
          end
          if @ffmpeg
            # Codecs of `ffmpeg` itself
            run('ffmpeg', '-y', '-f', 'lavfi', '-i', 'testsrc=s=64x48:d=12', '-c:v', 'mpeg4', File.join(@tmp, 'video.mp4'))
            run('ffmpeg', '-y', '-f', 'lavfi', '-i', 'color=c=red:s=64x48:d=2', '-c:v', 'mpeg2video', File.join(@tmp, 'marker.ts'))
          end
        end

        after(:all) { FileUtils.rm_rf(@tmp) }

        after { FileUtils.rm_rf(Dir.glob(File.join(@tmp, 'out', '*'))) }

        describe 'ImageMagick' do
          before do
            skip('requires ImageMagick') unless @magick && @font
            skip('ImageMagick does not apply the policy of the plugin here') unless Utils.magick_policy_applied?
          end

          describe 'text' do
            it 'renders a text that starts with @ as it is: the file named after @ is not read' do
              marker = write('secret.txt', "MARKER\n" * 20)
              write('at.txt', "@#{marker}")
              with_marker = pixels(generate('at.txt'))
              File.delete(marker)
              expect(pixels(generate('at.txt'))).to(eq(with_marker))
            end

            it 'renders percent escapes as they are' do
              # interpreted, both would be the size of the square page
              write('width.txt', "%w\n")
              write('height.txt', "%h\n")
              expect(pixels(generate('width.txt'))).not_to(eq(pixels(generate('height.txt'))))
            end

            it 'renders an empty file, and a text that is not UTF-8' do
              write('empty.txt', '')
              write('latin1.txt', "caf\xE9\n".b)
              expect(File.size(generate('empty.txt'))).to(be_positive)
              expect(File.size(generate('latin1.txt'))).to(be_positive)
            end

            it 'renders only the first page of a long text' do
              write('long.txt', (1..10_000).map { |index| "line #{index}\n" }.join)
              width, height = pixels(generate('long.txt')).split(':').first.split('x').map(&:to_i)
              expect([width, height].max).to(be <= 800 + 16)
            end

            # ImageMagick refuses more than 32768 characters in a page by default, also those that are not visible
            it 'renders a text with a very long line, or many long lines, e.g. minified JSON or CSV' do
              {'minified.txt' => '{"key":"é"},' * 10_000, 'table.txt' => "#{'a,b;' * 200}\n" * 1000}.each do |name, content|
                write(name, content)
                expect(pixels(generate(name)).split(':').first.split('x').map(&:to_i)).to(all(be_between(50, 800 + 16)), name)
              end
            end
          end

          describe 'images' do
            before { skip('requires optipng') unless @optipng }

            it 'converts the formats found in the content, also with another extension' do
              expect(File.size(generate('photo.png'))).to(be_positive)
              expect(File.size(generate('photo.jpg'))).to(be_positive)
              FileUtils.cp(File.join(@tmp, 'photo.jpg'), File.join(@tmp, 'jpeg.png'))
              expect(File.size(generate('jpeg.png'))).to(be_positive)
            end

            # Formats that ImageMagick reads itself: see `image_converter_spec.rb` and `image_formats_spec.rb`
            it 'converts formats without a known MIME type, DICOM, and the merged layers of GIMP' do
              write('scan.dcm', ImageSamples.dicom(64, 48, pixels: [0, 0, 200].pack('C3') * (64 * 48)))
              write('scan', File.binread(File.join(@tmp, 'scan.dcm')))
              write('raster.sun', "\x59\xA6\x6A\x95".b + [64, 48, 24, 64 * 48 * 3, 1, 0, 0].pack('N7') + ([200, 0, 0].pack('C3') * (64 * 48)))
              write('layers.xcf', ImageSamples.xcf(64, 48, [{width: 32, height: 48, rgb: [0, 0, 200]}, {width: 64, height: 48, rgb: [0, 0, 100]}]))
              %w[scan.dcm scan raster.sun].each do |name|
                red, green, blue = color(generate(name))
                expect([red, green]).to(all(be < 10), name)
                expect(blue).to(be_within(10).of(200), name)
              end
              expect(color(generate('layers.xcf'))[2]).to(be_within(15).of(150))
            end

            it 'reads another format named with one of these extensions by its content, or refuses it' do
              %w[dcm ico cur pcx pef orf xcf hdr].each do |extension|
                FileUtils.cp(File.join(@tmp, 'photo.jpg'), File.join(@tmp, "other.#{extension}"))
                expect(color(generate("other.#{extension}"))[2]).to(be > 192, extension)
                write("data.#{extension}", "\0\x01not an image")
                expect { generate("data.#{extension}") }.to(raise_error(Aspera::Error), extension)
              end
            end

            # ImageMagick would expand the name: copies of the files, named here
            {'[s]ecret.jpg' => 'secret.jpg', 'x%d.jpg' => 'x0.jpg', '*.jpg' => 'other.jpg', '50%discount.jpg' => nil}.each do |name, other|
              it "converts the file named #{name}, not another file of its folder" do
                skip("#{name}: not a valid file name on Windows") if Gem.win_platform? && name.match?(/[*?<>|":]/)
                folder = File.join(@tmp, 'names', name.delete('^a-z0-9'))
                FileUtils.mkdir_p(folder)
                FileUtils.cp(File.join(@tmp, 'red.jpg'), File.join(folder, other)) unless other.nil?
                FileUtils.cp(File.join(@tmp, 'photo.jpg'), File.join(folder, name))
                # blue, not red
                red, _green, blue = color(generate(File.join('names', File.basename(folder), name)))
                expect([red < 64, blue > 192]).to(eq([true, true]))
                expect(Dir.children(File.join(@tmp, 'out'))).to(eq(['preview.png']))
              end
            end

            it 'refuses a text named .png' do
              write('text.png', 'not an image')
              expect { generate('text.png') }.to(raise_error(Aspera::Error, /not an image of a supported format/))
            end

            it 'does not convert fonts and other formats that ImageMagick gives to programs' do
              {'a.ttf' => "\0\x01\0\0\0\x0C".b, 'a.msl' => '<?xml version="1.0"?><image/>', 'a.hpgl' => "\eE\e%0BIN;SP1;".b}.each do |name, content|
                write(name, content)
                expect { generator(name) }.to(raise_error(Aspera::AssertError, /no (?:conversion|MIME) type/), name)
              end
            end

            it 'refuses images when ImageMagick does not apply the policy' do
              allow(Utils).to(receive(:magick_policy_applied?).and_return(false))
              expect { generate('photo.png') }.to(raise_error(EnvironmentError, /security policy/))
            end
          end

          # The format is never one of these: this checks that the policy would stop them
          describe 'policy' do
            let(:folder) { File.join(@tmp, 'work', 'policy').tap { |path| FileUtils.mkdir_p(path) } }

            after { FileUtils.rm_rf(folder) }

            {
              'svg'  => ->(tmp) { svg(File.join(tmp, 'marker.png')) },
              'mvg'  => ->(tmp) { "viewbox 0 0 64 64\nimage over 0,0 64,64 '#{File.join(tmp, 'marker.png')}'\n" },
              'msl'  => ->(tmp) { %(<?xml version="1.0"?><image><read filename="#{File.join(tmp, 'marker.png')}"/></image>) },
              'text' => ->(_tmp) { 'abc' }
            }.each do |format, content|
              it "refuses #{format} for images" do
                input = write("policy.#{format}", instance_exec(@tmp, &content))
                expect { Utils.magick("#{format}:#{input}[0]", "png:#{File.join(folder, 'out.png')}", folder: folder, read: ImageFormats::CODERS) }
                  .to(raise_error(RuntimeError, /not (?:authorized|allowed)/))
              end
            end

            it 'refuses PDF without the delegates of Ghostscript' do
              input = write('policy.pdf', "%PDF-1.4\n")
              expect { Utils.magick("pdf:#{input}[0]", "png:#{File.join(folder, 'out.png')}", folder: folder, read: %w[PDF]) }
                .to(raise_error(RuntimeError, /not (?:authorized|allowed)/))
            end

            it 'is read before the configuration of the user' do
              # Its fonts are then found
              paths = [nil, '', ['/user1', '/user2'].join(File::PATH_SEPARATOR)].map do |value|
                stub_const('ENV', ENV.to_h.merge('MAGICK_CONFIGURE_PATH' => value).compact)
                path = nil
                allow(Environment).to(receive(:secure_execute)) { |*, env:, **| path = env['MAGICK_CONFIGURE_PATH'] }
                Utils.magick('null:', folder: folder, read: [])
                path
              end
              policy = File.join(folder, 'magick')
              expect(paths).to(eq([policy, policy, [policy, '/user1', '/user2'].join(File::PATH_SEPARATOR)]))
            end

            it 'is the one of the server for the formats of images' do
              policy = File.read(File.join(__dir__, '..', 'magick', 'policy.xml'))
              coders = policy[/rights="read" pattern="\{([^}]+)\}"/, 1].split(',')
              expect(coders - ['ICC'] + ['WEBP']).to(match_array(ImageFormats::CODERS))
            end
          end

          describe 'PDF' do
            before do
              write('rgb.pdf', pdf('0 0 1 rg'))
              write('cmyk.pdf', pdf('1 1 0 0 k'))
            end

            it 'converts the first page with pdftoppm' do
              skip('requires pdftoppm') unless Utils.pdftoppm?
              width, height = pixels(generate('rgb.pdf')).split(':').first.split('x').map(&:to_i)
              expect([width, height]).to(eq([800, 800]))
              expect(color(generate('cmyk.pdf'))[2]).to(be > 128)
            end

            # Ghostscript writes PNG, or PAM for CMYK
            %w[rgb cmyk].each do |name|
              it "converts a #{name.upcase} PDF with ImageMagick and Ghostscript without pdftoppm" do
                skip('requires Ghostscript') unless run('gs', '--version')
                allow(Utils).to(receive(:pdftoppm?).and_return(false))
                expect(color(generate("#{name}.pdf"))[2]).to(be > 128)
              end
            end

            it 'refuses a file without the signature of PDF' do
              write('words.pdf', 'not a PDF')
              expect { generate('words.pdf', mime: 'application/pdf') }.to(raise_error(Aspera::Error, /not a PDF/))
            end
          end
        end

        # The file of the storage given to ImageMagick with a fixed name, without the tool
        describe 'input of ImageMagick' do
          let(:source) { write('[s]ource.jpg', 'content') }
          # Without the constructor, which requires ImageMagick
          let(:input) { described_class.allocate.tap { |gen| gen.instance_variable_set(:@temp_folder, File.join(@tmp, 'work', 'link')) }.send(:magick_input, source) }

          after { FileUtils.rm_rf(File.join(@tmp, 'work', 'link')) }

          it 'is a symbolic link on other systems than Windows' do
            skip('Windows') if Gem.win_platform?
            expect([File.basename(input), File.symlink?(input), File.read(input)]).to(eq([Generator::MAGICK_INPUT, true, 'content']))
          end

          it 'is a hard link on Windows: ImageMagick reads no data through a symbolic link' do
            allow(Environment.instance).to(receive(:os).and_return(Environment::OS_WINDOWS))
            expect([File.basename(input), File.symlink?(input), File.read(input)]).to(eq([Generator::MAGICK_INPUT, false, 'content']))
            expect(File.identical?(input, source)).to(be(true))
          end

          it 'is a copy when no link can be made' do
            allow(File).to(receive(:link).and_raise(Errno::EXDEV))
            allow(File).to(receive(:symlink).and_raise(Errno::EPERM))
            expect([File.basename(input), File.symlink?(input), File.read(input), File.identical?(input, source)]).to(eq([Generator::MAGICK_INPUT, false, 'content', false]))
          end
        end

        describe 'ffmpeg' do
          before { skip('requires ffmpeg') unless @ffmpeg && File.exist?(File.join(@tmp, 'video.mp4')) }

          # Files of the same folder, then the first frame: one of them
          it 'refuses a list of files (ffconcat) named .mp4' do
            write('list.mp4', "ffconcat version 1.0\nfile marker.ts\n")
            expect { generate('list.mp4') }.to(raise_error(RuntimeError, /not on whitelist/))
            expect { generate('list.mp4', :mp4) }.to(raise_error(RuntimeError, /not on whitelist/))
            expect(Dir.children(File.join(@tmp, 'out'))).to(be_empty)
          end

          it 'converts a video to a thumbnail' do
            expect(File.size(generate('video.mp4'))).to(be_positive)
            expect(File.size(generate('video.mp4', video_png_conv: :animated))).to(be_positive)
          end

          # Own files: a sequence of images, and a list of clips
          %i[blend clips].each do |method|
            it "converts a video with method #{method}" do
              skip('requires libx264') unless IO.popen(%w[ffmpeg -hide_banner -encoders], err: File::NULL, &:read).include?('libx264')
              skip('requires ImageMagick') if method.eql?(:blend) && !@magick
              expect(File.size(generate('video.mp4', :mp4, video_conversion: method, blend_keyframes: 2, clips_count: 2))).to(be_positive)
            end
          end
        end
      end
    end
  end
end
