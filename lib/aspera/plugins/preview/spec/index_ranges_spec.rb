# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../index_ranges'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(IndexRanges) do
        range_size = 32 * 1024

        def find(content) = described_class.find(content.bytesize) { |offset, length| content.byteslice(offset, length) }

        # Offsets and sizes are checked with real files
        context 'with videos made by ffmpeg' do
          before(:all) do
            skip('requires ffmpeg') unless system('ffmpeg', '-version', out: File::NULL, err: File::NULL)
          end

          {
            'MXF partitions'          => [%w[-c:v mpeg2video -ar 48000 -c:a pcm_s16le a.mxf], 0, /\x06\x0e\x2b\x34\x02\x05\x01\x01\x0d\x01\x02\x01\x01[\x02-\x04]/n],
            'fragments of MP4 (mfra)' => [%w[-c:v mpeg4 -c:a aac -movflags +frag_keyframe+empty_moov a.mp4], 4, /moof/n]
          }.each do |title, (options, position, mark)|
            it "finds: #{title}" do
              Dir.mktmpdir do |folder|
                file = File.join(folder, options.last)
                system(
                  'ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=160x120:r=25', '-f', 'lavfi', '-i', 'sine', '-t', '35',
                  *options[0..-2], file, exception: true
                )
                content = File.binread(file)
                offsets = find(content).map(&:first)
                expect(offsets.size).to(eq(content.scan(mark).size))
                expect(offsets.size).to(be > 3)
                expect(offsets.map { |offset| content.byteslice(offset + position, 14) }).to(all(match(/\A#{mark}/n)))
              end
            end
          end
        end

        context 'with a MXF' do
          header = ['060e2b34020501010d01020101020400'].pack('H*')
          key = ['060e2b34020501010d01020101110100'].pack('H*')

          # @param ber [String] length of the pack
          define_method(:mxf) do |offsets, run_in: 0, ber: "\x82\x00\x00".b, size: nil, extra: ''|
            entries = offsets.map { |offset| [1, offset].pack('NQ>') }.join + extra
            pack_size = key.bytesize + ber.bytesize + entries.bytesize + 4
            ('x' * run_in).b + header + ("\0" * 100_000).b + key + ber + entries + [size || pack_size].pack('N')
          end

          it 'gives the partitions, last one first, after other data at the beginning' do
            expect(find(mxf([0, 50_000, 100_000]))).to(eq([[100_000, 75], [50_000, range_size], [0, range_size]]))
            expect(find(mxf([0, 50_000], run_in: 1000, ber: "\x18".b))).to(eq([[51_000, range_size], [1000, range_size]]))
          end

          {
            'offset after the end'      => [[0, 200_000]],
            'offset not possible'       => [[0, (2**64) - 1]],
            'offsets not increasing'    => [[0, 50_000, 40_000]],
            'same offset twice'         => [[0, 50_000, 50_000]],
            'no partition'              => [[]],
            'too many partitions'       => [(0..8192).to_a],
            'size of the pack: zero'    => [[0], {size: 0}],
            'size of the pack: too big' => [[0], {size: (2**32) - 1}],
            'size of the pack: wrong'   => [[0], {size: 40}],
            'entry not complete'        => [[0], {extra: 'abc'}],
            'length that has no end'    => [[0], {ber: "\xff".b}]
          }.each do |title, (offsets, options)|
            it "ignores a wrong index: #{title}" do
              expect(find(mxf(offsets, **options.to_h))).to(eq([]))
            end
          end

          it 'ignores a file without index, or cut' do
            content = mxf([0, 50_000])
            expect(find(content[0..-10])).to(eq([]))
            expect(find(content[0, 20])).to(eq([]))
          end
        end

        context 'with a fragmented MP4' do
          define_method(:mp4) do |*tracks, count: nil|
            boxes = tracks.map do |version, offsets|
              # numbers of 1, 2 and 4 bytes
              entries = offsets.map { |offset| [0, offset].pack(version.eql?(1) ? 'Q>Q>' : 'NN') + ("\1" * 7) }.join
              [24 + entries.bytesize, 'tfra', version, 1, 0b000111, count || offsets.size].pack('Na4Cx3NNN') + entries
            end.join
            "\0\0\0\x18ftypisom#{"\0" * 100_000}".b + [8 + boxes.bytesize + 16, 'mfra'].pack('Na4') + boxes + [16, 'mfro', 0, 24 + boxes.bytesize].pack('Na4NN')
          end

          it 'gives the fragments of all the tracks' do
            expect(find(mp4([0, [1000, 30_000]], [1, [1000, 31_000]]))).to(eq([1000, 30_000, 31_000].map { |offset| [offset, range_size] }))
          end

          it 'gives a small fragment with its data' do
            expect(find(mp4([0, [0, 60_000]]))).to(eq([[0, 60_000], [60_000, range_size]]))
          end

          it 'ignores a wrong index' do
            expect(find(mp4([0, [1000, 500_000]]))).to(eq([]))
            expect(find(mp4([0, [1000]], count: (2**32) - 1))).to(eq([]))
            expect(find(mp4)).to(eq([]))
          end
        end

        context 'with an AVI' do
          define_method(:avi) do |indexes, type: 0, count: nil|
            chunk = ['indx', 0, 4, 0, type, count || indexes.size, '00dc'].pack('a4VvCCVa4x12') + indexes.map { |offset, size| [offset, size, 0].pack('Q<VV') }.join
            "RIFF\0\0\0\0AVI #{'h' * 100}".b + chunk + ("\0" * 200_000).b
          end

          it 'gives the indexes' do
            expect(find(avi([[1000, 5000], [100_000, 6000]]))).to(eq([[1000, 5000 + range_size], [100_000, 6000 + range_size]]))
          end

          it 'ignores an index of frames, or a wrong index' do
            expect(find(avi([[1000, 5000]], type: 1))).to(eq([]))
            expect(find(avi([[1000, 5000]], count: (2**32) - 1))).to(eq([]))
            expect(find(avi([[500_000, 5000]]))).to(eq([]))
            expect(find('RIFF____AVI indx')).to(eq([]))
          end
        end

        it 'gives nothing for other files' do
          expect(find('a')).to(eq([]))
          expect(find("\0" * 100_000)).to(eq([]))
        end

        it 'accepts any data at the end of the file' do
          random = Random.new(1)
          marks = ['mfra', 'tfra', ['060e2b34020501010d01020101110100'].pack('H*')]
          ["\0\0\0\x18ftypisom", 'RIFF0000AVI indx', ['060e2b34020501010d01020101020400'].pack('H*')].each do |head|
            200.times do
              data = random.bytes(300)
              index = marks.sample(random: random)
              expect(find("#{head.b}#{data}#{"\0\0\0\x40" if random.rand(2).zero?}#{index}#{data[0, 200]}#{[random.rand(250)].pack('N')}".b)).to(be_an(Array))
            end
          end
        end
      end
    end
  end
end
