# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  module Plugins
    module Preview
      # Small parts spread along a video that `ffmpeg` reads one after the other when it opens it.
      #
      # When each read is slow, whatever its size (see `AscpSource`), it is faster to ask all of them at once.
      # Their positions are in an index of the file:
      # - MXF: partitions, about one every 10 seconds. Random Index Pack at the end (SMPTE ST 377-1).
      # - fragmented MP4: fragments (`moof`), every few seconds. Box `mfra` at the end (ISO/IEC 14496-12).
      # - AVI over 1 GB: one index per GB and per stream. Chunks `indx` at the beginning (OpenDML).
      #
      # The values come from the file: they can be wrong, then there is no range.
      module IndexRanges
        # What `ffmpeg` reads of a partition or fragment: about 5 KB for 10 seconds of video
        RANGE_SIZE = 32 * 1024
        # `ffmpeg` does not jump to a position closer than that (depends on its socket): it reads the data between
        MIN_JUMP = 256 * 1024
        # Maximum for all the ranges, i.e. 8192 partitions or fragments
        MAX_TOTAL_SIZE = 256 * 1024 * 1024
        # Size of the index at the end of the file
        MIN_INDEX_SIZE = 32
        MAX_INDEX_SIZE = 2 * 1024 * 1024
        # MXF: other data is allowed before the first partition
        MAX_RUN_IN = 64 * 1024
        MXF_HEADER_KEY = ['060e2b34020501010d0102010102'].pack('H*').freeze
        MXF_RANDOM_INDEX_KEY = ['060e2b34020501010d01020101110100'].pack('H*').freeze
        private_constant :RANGE_SIZE, :MIN_JUMP, :MAX_TOTAL_SIZE, :MIN_INDEX_SIZE, :MAX_INDEX_SIZE, :MAX_RUN_IN, :MXF_HEADER_KEY, :MXF_RANDOM_INDEX_KEY

        class << self
          # @param size [Integer] Size of the file in bytes
          # @yield [offset, length] Reads bytes of the file
          # @yieldreturn [String] Exactly the bytes asked
          # @return [Array<Array(Integer, Integer)>] Offset and length of each range, in the order of the reads of `ffmpeg`, empty if there is none
          def find(size, &)
            head = yield(0, [MAX_RUN_IN + MXF_HEADER_KEY.bytesize, size].min)
            ranges =
              if head.start_with?('RIFF') && head[8, 4].eql?('AVI ') then avi(head)
              elsif head[4, 4].eql?('ftyp') then mp4(size, &)
              elsif (run_in = head.index(MXF_HEADER_KEY)) then mxf(size, run_in, &)
              else []
              end
            ranges = ranges.map { |offset, length| [offset, [length, size - offset].min] }
            valid = ranges.all? { |_offset, length| length.positive? } && ranges.sum(&:last) <= MAX_TOTAL_SIZE
            valid ? ranges : []
          end

          private

          # Last partition first: `ffmpeg` goes from each one to the previous one
          def mxf(size, run_in, &)
            index = last_bytes(size, &)
            return [] unless index&.start_with?(MXF_RANDOM_INDEX_KEY)
            # length in BER: one byte, or number of bytes of the length
            length_size = index.getbyte(16)
            start = 17 + (length_size > 127 ? length_size - 128 : 0)
            # stream (4 bytes) and offset (8 bytes) of each partition, then the size of the pack
            count, rest = (index.bytesize - start - 4).divmod(12)
            return [] unless count.positive? && rest.zero?
            offsets = index.unpack("@#{start}#{'x4Q>' * count}")
            return [] unless offsets.each_cons(2).all? { |first, second| first < second }
            offsets.reverse.map { |offset| [run_in + offset, RANGE_SIZE] }
          end

          def mp4(size, &)
            index = last_bytes(size, &)
            return [] unless index && index[4, 4].eql?('mfra')
            offsets = []
            position = 8
            # one box `tfra` per track
            while index[position + 4, 4].eql?('tfra') && position + 24 <= index.bytesize
              box_size, version, number_sizes, count = index.unpack("@#{position}Nx4Cx7NN")
              # time and offset, then 3 numbers of 1 to 4 bytes
              format, entry_size = version.eql?(1) ? ['x8Q>', 16] : ['x4N', 8]
              entry_size += 3 + (number_sizes & 3) + ((number_sizes >> 2) & 3) + ((number_sizes >> 4) & 3)
              return [] if box_size < 24 + (count * entry_size) || position + box_size > index.bytesize
              offsets.concat(Array.new(count) { |entry| index.unpack1("@#{position + 24 + (entry * entry_size)}#{format}") })
              position += box_size
            end
            offsets = offsets.uniq.sort
            offsets.zip(offsets.drop(1)).map do |offset, following|
              jump = following.to_i - offset
              [offset, jump.between?(RANGE_SIZE, MIN_JUMP) ? jump : RANGE_SIZE]
            end
          end

          def avi(head)
            ranges = []
            position = 0
            while (position = head.index('indx', position))
              type, count = head.unpack("@#{position}x11CV") if position + 32 <= head.bytesize
              position += 32
              # type 0: list of the indexes, with offset and size of each one
              next unless type.eql?(0) && position + (count * 16) <= head.bytesize
              ranges.concat(head.unpack("@#{position}#{'Q<Vx4' * count}").each_slice(2).map { |offset, length| [offset, length + RANGE_SIZE] })
            end
            ranges.sort
          end

          # @return [String, nil] Index at the end of the file: its last 4 bytes are its size, `nil` if not possible
          def last_bytes(size)
            return if size < MIN_INDEX_SIZE
            length = yield(size - 4, 4).unpack1('N')
            yield(size - length, length) if length.between?(MIN_INDEX_SIZE, [MAX_INDEX_SIZE, size].min)
          end
        end
      end
    end
  end
end
