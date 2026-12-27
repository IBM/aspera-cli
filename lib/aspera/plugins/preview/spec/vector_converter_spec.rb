# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# SVG, PostScript and EPS: files that try to read a local file, write one, start a program, or use the network.
# Harmless: markers are generated in a temporary folder, and a server listens on this computer.
# The sandbox itself is tested in `sandbox_spec.rb`.

# spellchecker:ignore rectfill setrgbcolor showpage svgz rsvg nosafer elif EPSF closefile deletefile renamefile filenameforall readstring writestring setpagedevice

require 'spec_helper'
require_relative '../generator'
require 'securerandom'
require 'socket'
require 'tmpdir'
require 'zlib'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(VectorConverter) do
        before(:all) do
          @base = File.realpath(Dir.mktmpdir)
          %w[storage out work outside].each { |name| Dir.mkdir(File.join(@base, name)) }
          @storage = File.join(@base, 'storage')
          @outside = File.join(@base, 'outside')
        end

        after(:all) { FileUtils.rm_rf(@base) }

        def write(name, content) = File.join(@storage, name).tap { |path| File.binwrite(path, content) }

        # Preview of a file of the storage, as command `preview` does
        # @return [String] Path of the preview
        def generate(name)
          properties = Schema::Registry.instance.reader(Generator::OPTIONS_SCHEMA).current['properties']
          options = Generator::Options.new(**properties.to_h { |key, property| [key.to_sym, property.key?('enum') ? property['default']&.to_sym : property['default']] })
          preview = File.join(@base, 'out', 'preview.png')
          FileUtils.rm_f(preview)
          Generator.new(File.join(@storage, name), preview, options, File.join(@base, 'work')).generate
          preview
        end

        # @return [String, nil] Size and pixels of the preview, `nil` if it is refused
        def pixels(name)
          IO.popen(['magick', 'convert', generate(name), '-print', '%wx%h:', '-depth', '8', 'rgb:-'], 'rb', err: File::NULL, &:read)
        rescue Aspera::Error
          nil
        end

        # @return [Array<Integer>] Size, and mean color
        def summary(name)
          file = generate(name)
          IO.popen(['magick', 'identify', '-format', '%w %h', file], &:read).split.map(&:to_i) +
            IO.popen(['magick', 'convert', file, '-resize', '1x1!', '-depth', '8', 'rgb:-'], 'rb', err: File::NULL, &:read).bytes
        end

        def svg(content, before: '') = %(#{before}<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" xmlns:xi="http://www.w3.org/2001/XInclude" width="200" height="100">#{content}</svg>)

        def blue = '<rect width="200" height="100" fill="blue"/>'

        describe 'conversion in a sandbox' do
          before(:all) do
            skip('requires ImageMagick') unless system('magick', 'convert', '-version', out: File::NULL, err: File::NULL)
            skip('ImageMagick does not apply the policy of the plugin here') unless Utils.magick_policy_applied?
            skip("no sandbox: #{Sandbox.unavailable_reason}") unless Sandbox.available?
          end

          before { expect(Dir.children(File.join(@base, 'work'))).to(be_empty) }

          after { expect(Dir.children(File.join(@base, 'work'))).to(be_empty) }

          describe 'SVG' do
            before { skip('requires rsvg-convert') if Sandbox.find('rsvg-convert').nil? }

            it 'is converted, whatever its extension, also compressed, with a document type or comments' do
              write('drawing.svg', svg(blue))
              write('drawing.png', svg(blue))
              write('compressed.svgz', Zlib.gzip(svg(blue)))
              write('type.svg', svg(blue, before: %(\xEF\xBB\xBF<?xml version="1.0"?>\n<!-- > <a> -->\n<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" "http://example.com/a>b" [ <!ENTITY a "]>"> <!-- ' --> ]>\n)))
              %w[drawing.svg drawing.png compressed.svgz type.svg].each { |name| expect(summary(name)).to(eq([800, 400, 0, 0, 255]), name) }
            end

            it 'does not draw a local image' do
              skip('no marker') unless system('magick', 'convert', '-size', '64x48', 'xc:red', File.join(@outside, 'marker.png'), err: File::NULL)
              FileUtils.cp(File.join(@outside, 'marker.png'), File.join(@storage, 'marker.png'))
              marker = File.join(@outside, 'marker.png')
              [marker, "file://#{marker}", '../outside/marker.png', '../../../outside/marker.png', 'marker.png'].each do |path|
                write('image.svg', svg(%(#{blue}<image xlink:href="#{path}" href="#{path}" width="200" height="100"/>)))
                expect(summary('image.svg').last(3)).to(eq([0, 0, 255]), path)
              end
            end

            it 'does not contain a local text: XInclude and entities' do
              marker = File.join(@outside, 'marker.txt')
              {
                'xinclude.svg' => svg(%(<text x="10" y="50" font-size="30">a<xi:include href="#{marker}" parse="text"/></text>)),
                'uri.svg'      => svg(%(<text x="10" y="50" font-size="30">a<xi:include href="file://#{marker}" parse="text"/></text>)),
                'entity.svg'   => svg('<text x="10" y="50" font-size="30">a&marker;</text>', before: %(<!DOCTYPE svg [<!ENTITY marker SYSTEM "#{marker}">]>)),
                'style.svg'    => svg(blue, before: %(<?xml-stylesheet type="text/css" href="#{marker}"?>)),
                'import.svg'   => svg(%(<style>@import url("#{marker}");</style>#{blue}))
              }.each do |name, content|
                write(name, content)
                # A text to render, that is also a style sheet
                styles = ['rect{fill:red}', 'rect{fill:lime} rect{stroke:lime}']
                found = styles.map do |text|
                  File.write(marker, text)
                  pixels(name)
                end
                expect(found.uniq.size).to(eq(1), name)
              end
            end

            it 'does not use the network' do
              TCPServer.open('127.0.0.1', 0) do |server|
                url = "http://127.0.0.1:#{server.addr[1]}/"
                {
                  'image.svg'    => svg(%(<image xlink:href="#{url}a.png" width="200" height="100"/>)),
                  'import.svg'   => svg(%(<style>@import url("#{url}a.css");</style>#{blue})),
                  'xinclude.svg' => svg(%(<text><xi:include href="#{url}a.txt" parse="text"/></text>)),
                  'entity.svg'   => svg('<text>&marker;</text>', before: %(<!DOCTYPE svg SYSTEM "#{url}a.dtd" [<!ENTITY marker SYSTEM "#{url}b">]>))
                }.each do |name, content|
                  write(name, content)
                  pixels(name)
                end
                expect(server.wait_readable(0.2)).to(be_nil)
              end
            end

            it 'is refused when it is too large once decompressed, damaged, or compressed twice' do
              stub_const("#{described_class}::MAX_FILE_SIZE", 10_000)
              write('bomb.svgz', Zlib.gzip(svg("<!--#{' ' * 1_000_000}-->")))
              expect { generate('bomb.svgz') }.to(raise_error(Aspera::Error, /too large/))
              write('cut.svgz', Zlib.gzip(svg(blue)).byteslice(0, 60))
              expect { generate('cut.svgz') }.to(raise_error(Aspera::Error))
              write('twice.svgz', Zlib.gzip(Zlib.gzip(svg(blue))))
              expect { generate('twice.svgz') }.to(raise_error(Aspera::Error, /not an image of a supported format/))
            end

            it 'is limited in size of image' do
              write('huge.svg', svg(blue).gsub('width="200" height="100"', 'width="2000000" height="1000000"'))
              expect(summary('huge.svg')).to(eq([800, 400, 0, 0, 255]))
            end
          end

          describe 'PostScript' do
            before { skip('requires Ghostscript') if Sandbox.find('gs').nil? }

            # Fills the page in red if the program succeeds, else in blue
            def program(attempt) = "%!PS\n{ #{attempt} } stopped { clear 0 0 1 } { clear 1 0 0 } ifelse setrgbcolor 0 0 2000 2000 rectfill showpage\n"

            # Ghostscript with its own protection removed: only the sandbox is left
            def unprotected(name)
              folder = Dir.mktmpdir('unprotected', @base)
              FileUtils.cp(File.join(@storage, name), File.join(folder, 'input'))
              Sandbox.run('gs', '-q', '-dNOSAFER', '-dBATCH', '-dNOPAUSE', '-sDEVICE=png16m', '-r10', '-sOutputFile=output.png', '-f', 'input', folder: folder)
              IO.popen(['magick', 'convert', File.join(folder, 'output.png'), '-resize', '1x1!', '-depth', '8', 'rgb:-'], 'rb', err: File::NULL, &:read).bytes
            end

            blue = [0, 0, 255]

            it 'is converted: first page, and EPS cut to its box, also with a binary header' do
              write('pages.ps', "%!PS-Adobe-3.0\n0 0 1 setrgbcolor 0 0 2000 2000 rectfill showpage\n1 0 0 setrgbcolor 0 0 2000 2000 rectfill showpage\n")
              expect(summary('pages.ps').last(3)).to(eq(blue))
              eps = "%!PS-Adobe-3.0 EPSF-3.0\n%%BoundingBox: 10 10 110 60\n%%EndComments\n0 0 1 setrgbcolor 0 0 600 800 rectfill\n%%EOF\n"
              write('box.eps', eps)
              write('binary.eps', ["\xC5\xD0\xD3\xC6".b, 30, eps.bytesize, 0, 0, 0, 0, "\xFF\xFF".b, eps, 'other part'].pack('a4V6a2a*a*'))
              %w[box.eps binary.eps].each { |name| expect(summary(name)).to(eq([200, 100, *blue]), name) }
            end

            it 'does not read a local file' do
              marker = File.join(@outside, 'marker.txt')
              File.write(marker, SecureRandom.hex)
              control = File.join(@storage, 'control.ps')
              write('control.ps', program('1 pop'))
              expect(summary('control.ps').last(3)).to(eq([255, 0, 0]))
              [marker, control, File.join(Dir.home, '.'), '/etc/passwd'].each do |path|
                write('read.ps', program("(#{path}) (r) file 10 string readstring pop"))
                expect(summary('read.ps').last(3)).to(eq(blue), path)
                expect(unprotected('read.ps')).to(eq(blue), path)
              end
            end

            it 'does not write, delete nor list local files, and starts no program' do
              written = File.join(@outside, 'written')
              marker = File.join(@outside, 'kept')
              File.write(marker, 'content')
              {
                'write.ps'  => "(#{written}) (w) file dup (text) writestring closefile",
                'delete.ps' => "(#{marker}) deletefile",
                'rename.ps' => "(#{marker}) (#{written}) renamefile",
                'pipe.ps'   => "(%pipe%touch #{written}) (w) file dup (text) writestring closefile",
                'list.ps'   => "(#{@outside}/*) { stop } 100 string filenameforall 0 pop /none load"
              }.each do |name, attempt|
                write(name, program(attempt))
                before = Dir.children(@outside).sort
                expect(pixels(name)).not_to(be_nil)
                begin
                  unprotected(name)
                rescue Sandbox::Error
                  nil
                end
                expect(Dir.children(@outside).sort).to(eq(before), name)
              end
              expect(File.read(marker)).to(eq('content'))
            end

            it 'is refused when it does not end, or writes no page' do
              stub_const("#{Sandbox}::LIMITS", Sandbox::LIMITS.merge(time: 1))
              write('loop.ps', "%!PS\n{ } loop\n")
              expect { generate('loop.ps') }.to(raise_error(Sandbox::Error, /not finished/))
              write('none.ps', "%!PS\n1 pop\n")
              expect { generate('none.ps') }.to(raise_error(Aspera::Error, /no image written/))
            end

            it 'is refused when the page is too large' do
              stub_const("#{Sandbox}::LIMITS", Sandbox::LIMITS.merge(cpu: 1))
              write('page.ps', "%!PS\n<< /PageSize [100000 100000] >> setpagedevice showpage\n")
              expect { generate('page.ps') }.to(raise_error(Aspera::Error))
            end
          end
        end

        # What the program writes is chosen by the file, if the program is abused
        describe 'result of the sandbox' do
          let(:marker) { File.join(@outside, 'local.png') }

          before { File.binwrite(marker, png(10, 10)) }

          def png(width, height) = "\x89PNG\r\n\x1A\n\0\0\0\x0DIHDR".b + [width, height].pack('N2') + SecureRandom.bytes(10)

          def convert
            write('drawing.svg', svg(blue))
            allow(Sandbox).to(receive(:run)) { |*_command, folder:| yield(File.join(folder, 'output.png')) }
            Dir.mktmpdir('converter', @base) { |folder| described_class.new(folder).convert(File.join(@storage, 'drawing.svg'), 800).then { |path| File.binread(path) } }
          end

          it 'is a PNG, which is moved' do
            content = png(100, 100)
            expect(convert { |path| File.binwrite(path, content) }).to(eq(content))
          end

          it 'is refused when it is a link to a local file' do
            skip('Windows') if Gem.win_platform?
            expect { convert { |path| File.symlink(marker, path) } }.to(raise_error(Aspera::Error, /not a file/))
            expect { convert { |path| File.link(marker, path) } }.to(raise_error(Aspera::Error, /not a file/))
            expect { convert { |path| File.mkfifo(path) } }.to(raise_error(Aspera::Error, /not a file/))
          end

          it 'is refused when it is not a PNG, is missing, or is too large' do
            expect { convert { |path| File.write(path, svg(blue)) } }.to(raise_error(Aspera::Error, /not a PNG/))
            expect { convert { |path| File.write(path, '') } }.to(raise_error(Aspera::Error, /not a PNG/))
            expect { convert { |_path| nil } }.to(raise_error(Aspera::Error, /no image written/))
            expect { convert { |path| File.binwrite(path, png(20_000, 20_000)) } }.to(raise_error(Aspera::Error, /too large/))
            expect { convert { |path| File.binwrite(path, png(4_000_000_000, 1)) } }.to(raise_error(Aspera::Error, /too large/))
          end
        end

        it 'converts nothing without a sandbox' do
          allow(Sandbox).to(receive(:unavailable_reason).and_return('none here'))
          allow(Environment).to(receive(:secure_execute))
          write('drawing.svg', svg(blue))
          write('program.ps', "%!PS\nshowpage\n")
          %w[drawing.svg program.ps].each { |name| expect { generate(name) }.to(raise_error(Sandbox::Error, /no sandbox/)) }
          expect(Environment).not_to(have_received(:secure_execute))
          expect(Dir.children(File.join(@base, 'out'))).not_to(include('preview.png'))
        end

        it 'tells which tools are missing' do
          allow(Sandbox).to(receive_messages(unavailable_reason: nil, find: nil))
          messages = []
          allow(Log.log).to(receive(:warn)) { |&block| messages.push(block.call) }
          described_class.check
          expect(messages).to(contain_exactly(/rsvg-convert not found: SVG/, /gs not found: PostScript/))
        end

        describe VectorFormats do
          {
            'a.svg'  => ['<svg/>', :svg],
            'b.svg'  => ['<svg:svg xmlns:svg="http://www.w3.org/2000/svg">', :svg],
            'c.svg'  => ["<?xml version='1.0'?><!DOCTYPE svg [<!ENTITY a '>'>]><svg>", :svg],
            'a.ps'   => ["%!PS-Adobe-3.0\n", :ps],
            'a.eps'  => ["\xC5\xD0\xD3\xC6\x1E\0\0\0", :eps_binary],
            'a.svgz' => ["\x1F\x8B\x08\0", :svgz],
            'a.gz'   => ["\x1F\x8B\x08\0", nil],
            'd.svg'  => ['<html><svg/></html>', nil],
            'e.svg'  => ['<svgs/>', nil],
            'f.svg'  => ['<!-- <svg/>', nil],
            'g.svg'  => ['<!DOCTYPE svg [ <svg/> >', nil],
            'h.svg'  => ['text <svg/>', nil],
            'i.svg'  => ["<\0s\0v\0g\0/\0", nil],
            'b.ps'   => ["\x04%!PS", nil],
            'c.ps'   => ["%!\n", nil],
            'a.msl'  => ['<?xml version="1.0"?><image><read filename="a"/></image>', nil],
            'a.mvg'  => ["push graphic-context\n", nil],
            'a.pcl'  => ["\eE\e&l0O", nil],
            'empty'  => ['', nil]
          }.each do |name, (head, format)|
            it("finds #{format.inspect} in #{name}") { expect(described_class.find(head.b, name)).to(eq(format)) }
          end

          it 'does not take a long time on files made for that' do
            start = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            ['<!--', '<?', '<!DOCTYPE svg [', '<!DOCTYPE svg <!--', "<!DOCTYPE svg '\"", ' '].each do |text|
              expect(described_class.find((text * described_class::HEAD_SIZE).byteslice(0, described_class::HEAD_SIZE), 'a.svg')).to(be_nil)
            end
            expect(::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start).to(be < 2)
          end
        end
      end
    end
  end
end
