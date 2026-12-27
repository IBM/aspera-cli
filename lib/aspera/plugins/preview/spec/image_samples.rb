# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Images of formats that ImageMagick reads, but does not write

module Aspera
  module Plugins
    module Preview
      module ImageSamples
        # Transfer syntaxes of DICOM: pixels as they are, and JPEG
        DICOM_PLAIN = '1.2.840.10008.1.2.1'
        DICOM_JPEG = '1.2.840.10008.1.2.4.50'
        # Side of a tile of GIMP
        TILE = 64
        private_constant :DICOM_PLAIN, :DICOM_JPEG, :TILE

        class << self
          # DICOM: medical image
          # @param pixels [String, nil] RGB, 3 bytes per pixel
          # @param jpeg   [String, nil] Or a JPEG
          # @param gray   [Boolean] 1 byte per pixel
          def dicom(width, height, pixels: nil, jpeg: nil, gray: false)
            syntax = jpeg.nil? ? DICOM_PLAIN : DICOM_JPEG
            shorts = {0x0002 => gray ? 1 : 3, 0x0006 => 0, 0x0010 => height, 0x0011 => width, 0x0100 => 8, 0x0101 => 8, 0x0102 => 7, 0x0103 => 0}
            elements = shorts.map { |element, value| [element, 'US', [value].pack('v')] }.push([0x0004, 'CS', gray ? 'MONOCHROME2 ' : 'RGB ']).sort_by(&:first)
            meta = dicom_element(0x0002, 0x0010, 'UI', syntax.ljust((syntax.size + 1) / 2 * 2, "\0"))
            [
              "\0" * 128, 'DICM', dicom_element(0x0002, 0x0000, 'UL', [meta.bytesize].pack('V')), meta,
              *elements.map { |element, type, value| dicom_element(0x0028, element, type, value) },
              [0x7FE0, 0x0010, 'OB', 0].pack('vva2v'), *(jpeg.nil? ? [[pixels.bytesize].pack('V'), pixels] : [dicom_fragments(jpeg.b)])
            ].map(&:b).join
          end

          # GIMP
          # @param layers [Array<Hash>] From the top: `:width`, `:height`, `:rgb` (one color), and optionally `:x`, `:y`, `:visible`
          def xcf(width, height, layers)
            head = "gimp xcf file\0".b + [width, height, 0].pack('N3') + [17, 1, 1].pack('NNC') + [0, 0].pack('N2')
            position = head.bytesize + ((layers.size + 2) * 4)
            blocks = layers.map { |layer| xcf_layer(position, **layer).tap { |block| position += block.bytesize } }
            offsets = blocks.each_with_index.map { |_block, index| head.bytesize + ((layers.size + 2) * 4) + blocks.first(index).sum(&:bytesize) }
            head + (offsets + [0, 0]).pack('N*') + blocks.join
          end

          private

          def dicom_element(group, element, type, value) = [group, element, type, value.bytesize].pack('vva2v') + value.b

          # Undefined length, empty table of positions, one fragment, and end
          def dicom_fragments(data)
            data += "\0".b if data.bytesize.odd?
            [0xFFFFFFFF, 0xFFFE, 0xE000, 0, 0xFFFE, 0xE000, data.bytesize].pack('VvvVvvV') + data + [0xFFFE, 0xE0DD, 0].pack('vvV')
          end

          def xcf_layer(position, width:, height:, rgb:, x: 0, y: 0, visible: true)
            head = [width, height, 0, 6].pack('N4') + "layer\0".b +
              [6, 4, 255].pack('N3') + [8, 4, visible ? 1 : 0].pack('N3') + [15, 8, x, y].pack('N4') + [0, 0].pack('N2')
            tiles = [height, width].map { |size| Array.new((size + TILE - 1) / TILE) { |index| [TILE, size - (index * TILE)].min } }
            # each channel: one run of the same value
            tiles = tiles.first.product(tiles.last).map { |rows, columns| rgb.map { |value| [127, rows * columns, value].pack('CnC') }.join }
            hierarchy = position + head.bytesize + 8
            level = hierarchy + 20
            first_tile = level + 8 + ((tiles.size + 1) * 4)
            offsets = tiles.each_index.map { |index| first_tile + tiles.first(index).sum(&:bytesize) }
            head + [hierarchy, 0].pack('N2') + [width, height, 3, level, 0].pack('N5') + ([width, height] + offsets + [0]).pack('N*') + tiles.join
          end
        end
      end
    end
  end
end
