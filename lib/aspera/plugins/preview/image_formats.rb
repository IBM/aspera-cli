# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  module Plugins
    module Preview
      # Formats of the images that ImageMagick converts, found from the first bytes of the file, never chosen by ImageMagick:
      # else a SVG, a script or a PostScript program named `.png` would be run.
      # The same for `preview server` (`ImageConverter`) and for the generator of previews (`Generator`).
      module ImageFormats
        # First bytes of the file → format for ImageMagick, and codec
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
          /\A.{4}ftyp(?:hei(?:c|x|m|s)|mif1|msf1)/mn => %w[heic hevc]
        }.freeze
        # Camera RAW formats based on TIFF: only the extension tells them from a TIFF
        RAW_EXTENSIONS = %w[dng cr2 nef arw].freeze
        # TGA has no signature: extension, and plausible header (types of color map and of image, width, height, and bits per pixel)
        TGA_HEADER = /\A.[\0\x01][\x01-\x03\x09-\x0B].{9}(?!\0\0)..(?!\0\0)..[\x08\x0F\x10\x18\x20]/mn
        # Number of first bytes that tell the format
        HEAD_SIZE = 32
        # Coders of ImageMagick that read these formats, for its security policy (a format has the name of its coder)
        CODERS = (SIGNATURES.values.map(&:first) + RAW_EXTENSIONS + ['tga']).map(&:upcase).uniq.sort.freeze

        class << self
          # @param head [String] First bytes of the file (at least `HEAD_SIZE`)
          # @param name [String] Name of the file
          # @return [Array(String, String), nil] Format for ImageMagick and codec, `nil` if it is not an image of a supported format
          def find(head, name)
            extension = File.extname(name).delete_prefix('.').downcase
            found = SIGNATURES.find { |signature, _format| signature.match?(head) }&.last
            found = [extension, extension] if found&.first.eql?('tiff') && RAW_EXTENSIONS.include?(extension)
            found = %w[tga targa] if found.nil? && extension.eql?('tga') && TGA_HEADER.match?(head)
            found
          end
        end
      end
    end
  end
end
