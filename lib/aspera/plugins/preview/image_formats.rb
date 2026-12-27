# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# spellchecker:ignore AFUJIFILMCCD AIIU Aqoif ftypavi ftypcrx MAXVAL MMOR RGBE TUPLTYPE

module Aspera
  module Plugins
    module Preview
      # Formats of the images that ImageMagick converts, found from the first bytes of the file, never chosen by ImageMagick:
      # else a SVG, a script or a PostScript program named `.png` would be run.
      # The same for `preview server` (`ImageConverter`) and for the generator of previews (`Generator`).
      module ImageFormats
        # PNM: after the type, spaces and comments, then width and height, in decimal
        PNM_SIZE = /(?:(?>\#[^\r\n]*[\r\n]|\s)+[1-9]\d{0,8}){2}\s/n
        private_constant :PNM_SIZE

        # First bytes of the file → format for ImageMagick, and codec
        # Only formats that ImageMagick (6 and 7) reads itself: without program, and without opening another file that the content names.
        SIGNATURES = {
          /\A\xFF\xD8\xFF/n                          => %w[jpeg mjpeg],
          /\A\x89PNG\r\n\x1A\n/n                     => %w[png png],
          /\AGIF8[79]a/n                             => %w[gif gif],
          /\ABM.{12}[\x0C\x28\x34\x38\x40\x6C\x7C]\0{3}/mn => %w[bmp bmp],
          /\ARIFF.{4}WEBP/mn                         => %w[webp webp],
          /\A(?:II[\x2A\x2B]\0|MM\0[\x2A\x2B])/n     => %w[tiff tiff],
          /\A8BPS/n                                  => %w[psd psd],
          /\A\0\0\0\x0CjP  \r\n\x87\n/n              => %w[jp2 jpeg2000],
          /\A\xFF\x4F\xFF\x51/n                      => %w[j2k jpeg2000],
          /\A(?:SDPX|XPDS)/n                         => %w[dpx dpx],
          /\A\x76\x2F\x31\x01/n                      => %w[exr exr],
          /\A.{4}ftyp(?:hei(?:c|x|m|s)|mif1|msf1)/mn => %w[heic hevc],
          /\A.{4}ftypavi[fs]/mn                      => %w[avif av1],
          # DICOM (medical images): preamble of 128 bytes, then the magic
          /\A.{128}DICM/mn                           => %w[dcm dicom],
          # GIMP: version `file` or `v<number>`
          /\Agimp xcf (?:file|v\d{3})\0/n            => %w[xcf xcf],
          # Radiance
          /\A\#\?(?:RADIANCE|RGBE)\s/n                => %w[hdr hdr],
          # First card of the header, in fixed format: value in column 30
          /\ASIMPLE  = {20}T/n                       => %w[fits fits],
          # Cineon: most significant byte first, ImageMagick does not read the other order
          /\A\x80\x2A\x5F\xD7/n                      => %w[cin cineon],
          # Compression, bytes per value, number of dimensions, width and height, number of channels, name, and type of color map: none
          /\A\x01\xDA[\0\x01][\x01\x02]\0[\x01-\x03].{4}\0[\x01-\x04].{92}\0{4}/mn => %w[sgi sgi],
          # Sizes of the header, and of its pixel format
          /\ADDS \x7C\0{3}.{68}\x20\0{3}/mn          => %w[dds dds],
          /\A\x59\xA6\x6A\x95/n                      => %w[sun sunrast],
          # Width and height, number of channels, and color space
          /\Aqoif.{8}[\x03\x04][\0\x01]/mn           => %w[qoi qoi],
          # Family PNM: all read by coder PNM
          /\AP[14]#{PNM_SIZE}/n                      => %w[pnm pbm],
          /\AP[25]#{PNM_SIZE}/n                      => %w[pnm pgm],
          /\AP[36]#{PNM_SIZE}/n                      => %w[pnm ppm],
          /\AP7\n(?>\#[^\n]*\n)*(?:WIDTH|HEIGHT|DEPTH|MAXVAL|TUPLTYPE) /n => %w[pnm pam],
          /\AP[Ff]#{PNM_SIZE}/n                      => %w[pnm pfm],
          # Camera RAW formats with their own signature: Canon, Olympus, Fujifilm, Panasonic
          /\A.{4}ftypcrx /mn                         => %w[cr3 cr3],
          /\A(?:IIR[OS]\x08\0{3}|MMOR\0{3}\x08)/n    => %w[orf orf],
          /\AFUJIFILMCCD-RAW /n                      => %w[raf raf],
          /\AIIU\0\x18\0{3}/n                        => %w[rw2 rw2]
        }.freeze
        # Camera RAW formats based on TIFF: only the extension tells them from a TIFF
        RAW_EXTENSIONS = %w[dng cr2 nef arw pef].freeze
        # Formats without a signature that is strict enough: extension → codec and plausible header, used only if no signature matches.
        # The extension is the format for ImageMagick.
        HEADERS = {
          # Types of color map and of image, width, height, and bits per pixel
          'tga' => ['targa', /\A.[\0\x01][\x01-\x03\x09-\x0B].{9}(?!\0\0)..(?!\0\0)..[\x08\x0F\x10\x18\x20]/mn],
          # Type, number of images, then the first one: width, height, colors, reserved, planes, bits per pixel, size, and position
          'ico' => ['ico', /\A\0\0\x01\0(?!\0\0)...{3}\0[\0\x01]\0[\0\x01\x04\x08\x10\x18\x20]\0(?!\0{4}).{4}(?!\0\0)..\0\0/mn],
          # The same, with the position of the pointer instead of planes and bits per pixel
          'cur' => ['cur', /\A\0\0\x02\0(?!\0\0)...{3}\0.{4}(?!\0{4}).{4}(?!\0\0)..\0\0/mn],
          # Version, run-length encoding, bits per pixel, sizes and 16 colors, reserved, and number of planes
          'pcx' => ['pcx', /\A\x0A[\0\x02-\x05]\x01[\x01\x02\x04\x08].{60}\0[\x01-\x04]/mn]
        }.freeze
        # Number of first bytes that tell the format: up to `DICM` of DICOM, and some comments of PNM
        HEAD_SIZE = 512
        # Extensions of the formats that have no known MIME type, or several meanings:
        # the type of a file not downloaded yet, then checked with the content
        EXTENSIONS = %w[dcm dicom avif avifs cur hdr rgbe fits fit fts cin sgi rgba bw dds sun pfm qoi j2k].freeze
        # Module of ImageMagick that contains formats `ico` and `cur`: the policy checks the format, and its module
        MODULES = %w[ICON].freeze
        # Coders of ImageMagick that read these formats, for its security policy (a format has the name of its coder)
        CODERS = (SIGNATURES.values.map(&:first) + RAW_EXTENSIONS + HEADERS.keys + MODULES).map(&:upcase).uniq.sort.freeze
        private_constant :HEADERS, :MODULES

        class << self
          # @param head [String] First bytes of the file (at least `HEAD_SIZE`, if it has them)
          # @param name [String] Name of the file
          # @return [Array(String, String), nil] Format for ImageMagick and codec, `nil` if it is not an image of a supported format
          def find(head, name)
            head = head.byteslice(0, HEAD_SIZE)
            extension = extension(name)
            found = SIGNATURES.find { |signature, _format| signature.match?(head) }&.last
            found = [extension, extension] if found&.first.eql?('tiff') && RAW_EXTENSIONS.include?(extension)
            if found.nil? && HEADERS.key?(extension)
              codec, header = HEADERS[extension]
              found = [extension, codec] if header.match?(head)
            end
            found
          end

          # @param name [String] Name of the file
          # @return [Boolean] `true` if it is the name of an image whose MIME type is not known
          def extension?(name) = EXTENSIONS.include?(extension(name))

          # Arguments of ImageMagick to read one image of a file: the first one.
          # The first image of GIMP is only the lowest layer: all its visible layers are merged.
          # @param format [String] Format for ImageMagick
          # @param path   [String] Path of the file, whose name has no special character
          # @return [Array<String>]
          def input(format, path)
            return ["#{format}:#{path}", '-background', 'none', '-layers', 'merge', '+repage'] if format.eql?('xcf')
            ["#{format}:#{path}[0]"]
          end

          private

          def extension(name) = File.extname(name).delete_prefix('.').downcase
        end
      end
    end
  end
end
