# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative '../../assert'
require_relative '../../bundle_registry'
require_relative 'image_formats'
require_relative 'vector_formats'
require 'pathname'
require 'singleton'
require 'marcel'

module Aspera
  module Plugins
    module Preview
      # function conversion_type returns one of the types: CONVERSION_TYPES
      #
      # @!method self.instance
      #   Returns the singleton instance of FileTypes
      #   @return [FileTypes] the singleton instance
      class FileTypes
        include Singleton

        # values for conversion_type : input format
        CONVERSION_TYPES = %i[image office pdf plaintext video].freeze

        # Special cases for MIME types
        # Images are only the formats of `ImageFormats` and `VectorFormats`, found from the content: fonts, MSL, HPGL... (that ImageMagick
        # converted, also with external programs) are not converted.
        # spellchecker:disable
        SUPPORTED_MIME_TYPES = {
          'application/dicom'                  => :image,
          'application/json'                   => :plaintext,
          'text/plain'                         => :plaintext,
          'application/pdf'                    => :pdf,
          # Also EPS, see `VectorFormats`
          'application/postscript'             => :image,
          'audio/ogg'                          => :video,
          'application/mxf'                    => :video,
          'application/mac-binhex40'           => :office,
          'application/msword'                 => :office,
          'application/vnd.ms-excel'           => :office,
          'application/vnd.ms-powerpoint'      => :office,
          'application/rtf'                    => :office,
          'application/x-abiword'              => :office,
          'application/x-mspublisher'          => :office,
          'image/vnd.dxf'                      => :office,
          'image/x-cmx'                        => :office,
          'image/x-freehand'                   => :office,
          'image/x-pict'                       => :office,
          'text/csv'                           => :office,
          'text/html'                          => :office,
          # An image (not a video), of a format without signature in `ImageFormats`: error image
          'video/x-mng'                        => :image
        }.freeze

        # Older versions (e.g. 1.x, installed with Rails) give a wrong type for some contents, e.g. a video for an AVIF image
        MARCEL_MINIMUM_VERSION = '2.1'

        private_constant :SUPPORTED_MIME_TYPES, :MARCEL_MINIMUM_VERSION

        # `Unavailable`, like a missing gem: the other plugins, and the help, are not affected
        Aspera.assert(Gem::Version.new(Marcel::VERSION) >= Gem::Version.new(MARCEL_MINIMUM_VERSION), type: BundleRegistry::Unavailable) do
          "Plugin preview requires gem marcel #{MARCEL_MINIMUM_VERSION} or later, found #{Marcel::VERSION}"
        end

        # @attr detect_mime [Boolean] `true` to determine real mime type based on file content
        attr_accessor :detect_mime

        def initialize
          @detect_mime = false
        end

        # @param mimetype [String] mime type
        # @return [NilClass,Symbol] file type, one of enum CONVERSION_TYPES, or nil if not found
        def mime_to_type(mimetype)
          Aspera.assert_type(mimetype, String)
          return SUPPORTED_MIME_TYPES[mimetype] if SUPPORTED_MIME_TYPES.key?(mimetype)
          return :office if mimetype.start_with?('application/vnd.ms-')
          return :office if mimetype.start_with?('application/vnd.openxmlformats-officedocument')
          return :video if mimetype.start_with?('video/')
          return :image if mimetype.start_with?('image/')
          return
        end

        # @param filepath [String] Full path to file
        # @param mimetype [String] MIME typre provided by node API
        # @return [Symbol] file type, one of enum CONVERSION_TYPES
        # @raise [RuntimeError] if no conversion type found
        def conversion_type(filepath, mimetype)
          Log.log.debug { "conversion_type(#{filepath},mime=#{mimetype},magic=#{@detect_mime})" }
          # Default type or empty means no type
          mimetype = TYPE_NOT_FOUND if mimetype.nil? || (mimetype.is_a?(String) && mimetype.empty?)
          # A remote file is not downloaded yet when its type is first checked: only its name and MIME type are known
          exists = File.exist?(filepath)
          mimetype = Marcel::MimeType.for(exists ? Pathname.new(filepath) : nil, name: File.basename(filepath), declared_type: mimetype)
          mimetype = 'text/plain' if mimetype.eql?(TYPE_NOT_FOUND) && exists && ascii_text_file?(filepath)
          conversion_type = mime_to_type(mimetype)
          # Formats of images without a known MIME type, or whose extension has another meaning
          conversion_type = :image if conversion_type.nil? && image_format?(filepath, exists)
          Aspera.assert(!(conversion_type.nil? && mimetype.eql?(TYPE_NOT_FOUND))) { "no MIME type found for #{File.basename(filepath)}" }
          Aspera.assert(!conversion_type.nil?) { "no conversion type found for #{File.basename(filepath)}" }
          Log.log.trace1 { "conversion_type(#{File.basename(filepath)}): #{conversion_type.class.name} [#{conversion_type}]" }
          return conversion_type
        end

        private

        TYPE_NOT_FOUND = 'application/octet-stream'
        ACCEPT_CTRL_CHARS = [9, 10, 13].freeze

        # @param exists [Boolean] `false` if the file is not downloaded yet: only its name is known
        # @return [Boolean] `true` if it is an image of `ImageFormats` or `VectorFormats`
        def image_format?(path, exists)
          return ImageFormats.extension?(path) unless exists
          return false unless File.file?(path)
          head = File.binread(path, VectorFormats::HEAD_SIZE).to_s
          !(ImageFormats.find(head, path) || VectorFormats.find(head, path)).nil?
        end

        # Returns true if the file looks like ASCII text (printable ASCII + \t, \r, \n, space).
        # It reads only a small prefix (default: 64KB) and fails fast on the first bad byte.
        def ascii_text_file?(path, sample_size: 64 * 1024)
          File.open(path, 'rb') do |f|
            sample = f.read(sample_size) || ''.b
            sample.each_byte do |b|
              next if b.between?(32, 126) || ACCEPT_CTRL_CHARS.include?(b)
              # Any other control character => not ASCII text
              return false
            end
            true
          end
        end
      end
    end
  end
end
