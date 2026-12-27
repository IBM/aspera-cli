# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Formats of images found from the first bytes: headers only, no tool is used.
# Camera RAW: no sample is converted by the tests, only their headers are checked.

# spellchecker:ignore ftypavif ftypavis ftypcrx ftypheic ftypisom qoif FUJIFILMCCD isom

require 'spec_helper'
require_relative '../file_types'
require_relative '../image_formats'
require_relative 'image_samples'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(ImageFormats) do
        icon = lambda do |type, planes, bits, size: 100, offset: 22|
          [0, type, 1, 16, 16, 0, 0, planes, bits, size, offset].pack('v3C4vvVV')
        end
        headers = {
          'a.avif'   => ["\0\0\0\x20ftypavif\0\0\0\0avifmif1", %w[avif av1]],
          'b.avif'   => ["\0\0\0\x20ftypavis\0\0\0\0avis", %w[avif av1]],
          'a.dcm'    => ["#{"\x01" * 128}DICM\x02\0", %w[dcm dicom]],
          'a.xcf'    => ["gimp xcf file\0\0\0\x01\0", %w[xcf xcf]],
          'b.xcf'    => ["gimp xcf v011\0\0\0\x01\0", %w[xcf xcf]],
          'a.hdr'    => ["#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n", %w[hdr hdr]],
          'b.hdr'    => ["#?RGBE\nFORMAT=32-bit_rle_rgbe\n", %w[hdr hdr]],
          'a.fits'   => ['SIMPLE  =                    T / standard', %w[fits fits]],
          'a.cin'    => ["\x80\x2A\x5F\xD7\0\0\x08\0", %w[cin cineon]],
          'a.sgi'    => [[0x01DA, 1, 1, 3, 20, 10, 3, 0, 255, 0, 'name', 0].pack('nCCnnnnN3a80N'), %w[sgi sgi]],
          'a.dds'    => ["DDS #{[124, 0x1007, 10, 20].pack('V4')}#{"\0" * 56}#{[32, 4].pack('V2')}DXT1", %w[dds dds]],
          'a.ras'    => ["\x59\xA6\x6A\x95\0\0\0\x10", %w[sun sunrast]],
          'a.qoi'    => ["qoif#{[10, 20, 4, 0].pack('N2C2')}", %w[qoi qoi]],
          'a.pbm'    => ["P4 10 20 \0", %w[pnm pbm]],
          'b.pbm'    => ["P1\n# a comment\n#another\r\n 10\n#\n20\n1 0 1", %w[pnm pbm]],
          'a.pgm'    => ["P5\n10 20\n255\n", %w[pnm pgm]],
          'a.ppm'    => ["P6\n10 20\n255\n", %w[pnm ppm]],
          'a.pam'    => ["P7\n# comment\nWIDTH 10\nHEIGHT 20\n", %w[pnm pam]],
          'a.pfm'    => ["PF\n10 20\n-1.0\n", %w[pnm pfm]],
          'a.cr3'    => ["\0\0\0\x18ftypcrx \0\0\0\x01crx isom", %w[cr3 cr3]],
          'a.orf'    => ["IIRO\x08\0\0\0", %w[orf orf]],
          'b.orf'    => ["IIRS\x08\0\0\0", %w[orf orf]],
          'c.orf'    => ["MMOR\0\0\0\x08", %w[orf orf]],
          'a.raf'    => ['FUJIFILMCCD-RAW 0201', %w[raf raf]],
          'a.rw2'    => ["IIU\0\x18\0\0\0", %w[rw2 rw2]],
          # Without a strict signature: also the extension
          'a.pef'    => ["MM\0*\0\0\0\x08", %w[pef pef]],
          'a.ico'    => [icon.call(1, 1, 32), %w[ico ico]],
          'a.cur'    => [icon.call(2, 7, 9), %w[cur cur]],
          'a.pcx'    => ["\x0A\x05\x01\x08#{"\x11" * 60}\0\x03", %w[pcx pcx]],
          # Another format, or the same, whatever the extension
          'png.ico'  => ["\x89PNG\r\n\x1A\n", %w[png png]],
          'jpeg.dcm' => ["\xFF\xD8\xFF\xE0", %w[jpeg mjpeg]],
          'tiff.orf' => ["II*\0\x08\0\0\0", %w[tiff tiff]],
          'pnm.raf'  => ["P5\n10 20\n255\n", %w[pnm pgm]],
          'rw2.jpg'  => ["IIU\0\x18\0\0\0", %w[rw2 rw2]]
        }
        svg = '<svg xmlns="http://www.w3.org/2000/svg"/>'
        refused = {
          'icon without its extension'  => ['icon.png', icon.call(1, 1, 32)],
          'icon as a cursor'            => ['icon.cur', icon.call(1, 1, 32)],
          'icon with impossible bits'   => ['bits.ico', icon.call(1, 1, 33)],
          'icon without data'           => ['empty.ico', icon.call(1, 1, 32, size: 0)],
          'icon without image'          => ['none.ico', "\0\0\x01\0\0\0".ljust(32, "\0")],
          'PCX without its extension'   => ['pcx.png', "\x0A\x05\x01\x08#{"\x11" * 60}\0\x03"],
          'PCX without planes'          => ['a.pcx', "\x0A\x05\x01\x08#{"\x11" * 60}\0\0"],
          'PCX cut'                     => ['cut.pcx', "\x0A\x05\x01\x08"],
          'word DICM elsewhere'         => ['a.dcm', "#{' ' * 127}DICM"],
          'text that starts as a FITS'  => ['a.fits', 'SIMPLE is better'],
          'text that starts as a PNM'   => ['a.pnm', "P5 is a type of image\n"],
          'PNM without size'            => ['b.pnm', "P5\n0 0\n255\n"],
          'thumbnail of XV'             => ['a.pam', "P7 332\n"],
          'two bytes of SGI'            => ['a.sgi', "\x01\xDA\x01\x01".ljust(200, "\xFF")],
          'other video container'       => ['a.cr3', "\0\0\0\x18ftypisom"],
          'other Fujifilm file'         => ['a.raf', 'FUJIFILM'],
          'compressed SVG'              => ['a.hdr', "\x1F\x8B\x08\0"],
          'PostScript'                  => ['a.ico', "%!PS\n"],
          'MVG'                         => ['a.ppm', "push graphic-context\n"]
        }.merge(%w[dcm ico cur pcx pef cr3 orf raf rw2 xcf hdr fits cin sgi dds sun qoi pnm avif].to_h { |extension| ["SVG named .#{extension}", ["a.#{extension}", svg]] })

        headers.each do |name, (head, expected)|
          it "finds the format of #{name}: #{expected.first}" do
            expect(described_class.find(head.b, "/folder/#{name}")).to(eq(expected))
            expect(described_class.find(head.b, "/folder/#{name.upcase}")).to(eq(expected))
          end
        end

        refused.each do |title, (name, head)|
          it("refuses: #{title}") { expect(described_class.find(head.b, name)).to(be_nil) }
        end

        it 'does not take a long time on comments made for that' do
          start = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          %w[P5 P7].each { |type| expect(described_class.find("#{type}\n#{'# # #' * 100}#{"#\n" * 100}".b, 'a.pnm')).to(be_nil) }
          expect(::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - start).to(be < 1)
        end

        it 'merges the layers of GIMP, else reads the first image only' do
          expect(described_class.input('png', '/tmp/input')).to(eq(['png:/tmp/input[0]']))
          expect(described_class.input('xcf', '/tmp/input')).to(start_with('xcf:/tmp/input').and(include('merge')))
        end

        describe FileTypes do
          let(:folder) { Dir.mktmpdir }

          after { FileUtils.rm_rf(folder) }

          headers.each do |name, (head, _expected)|
            it "takes #{name} as an image" do
              path = File.join(folder, name)
              # Not downloaded yet: name only
              expect(described_class.instance.conversion_type(path, nil)).to(eq(:image))
              File.binwrite(path, head)
              expect(described_class.instance.conversion_type(path, nil)).to(eq(:image))
            end
          end

          it 'takes an image as such without extension, and a text as a text' do
            File.binwrite(File.join(folder, 'scan'), ImageSamples.dicom(1, 1, pixels: 'abc'))
            File.binwrite(File.join(folder, 'raster'), "\x59\xA6\x6A\x95\0\0\0\x10")
            File.binwrite(File.join(folder, 'note'), "P5 is a type of image\n")
            expect(%w[scan raster note].map { |name| described_class.instance.conversion_type(File.join(folder, name), nil) }).to(eq(%i[image image plaintext]))
          end

          it 'refuses other data with the extension of an image without MIME type' do
            path = File.join(folder, 'other.dds')
            File.binwrite(path, "\0\x01\x02\x03")
            expect { described_class.instance.conversion_type(path, nil) }.to(raise_error(Aspera::AssertError, /no MIME type/))
          end
        end
      end
    end
  end
end
