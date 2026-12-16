# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../environment'
require_relative '../../log'
require_relative 'stream_session'
require_relative 'utils'
require 'fileutils'

module Aspera
  module Plugins
    module Preview
      # Converts one image to WebP for a browser, with ImageMagick 6 or 7 (see `StreamEngine#image`).
      #
      # The images come from anybody, so ImageMagick chooses nothing itself:
      # - the format is found here from the first bytes, and given explicitly: else a SVG or a script named `.png` would be run
      # - the file read has a fixed name
      # - its security policy is the one of this plugin: no other format, no external program, no network.
      #   ImageMagick also reads the policy of the system, after this one: it can refuse more, but a rule that allows a format there wins.
      # - memory, number of pixels and time are limited
      class ImageConverter
        # WebP, size of the original as displayed, and name of its codec for `ffmpeg` (name of the format for camera RAW)
        Image = Struct.new(:data, :width, :height, :codec)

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
          /\A.{4}ftyp(?:hei(?:c|x|m|s)|mif1|msf1)/mn      => %w[heic hevc]
        }.freeze
        # Camera RAW formats based on TIFF: only the extension tells them from a TIFF
        RAW_EXTENSIONS = %w[dng cr2 nef arw].freeze
        # TGA has no signature: extension, and plausible header (types of color map and of image, width, height, and bits per pixel)
        TGA_HEADER = /\A.[\0\x01][\x01-\x03\x09-\x0B].{9}(?!\0\0)..(?!\0\0)..[\x08\x0F\x10\x18\x20]/mn
        # Position in a DPX of its transfer characteristic, and values of logarithmic images (film scans), which ImageMagick converts.
        # Version 6 takes all the others for linear light: they would be too bright.
        DPX_TRANSFER = 801
        DPX_LOGARITHMIC = [1, 3].freeze
        # Values of the EXIF orientation that swap width and height
        QUARTER_TURNS = %w[LeftTop RightTop RightBottom LeftBottom].freeze
        MAX_FILE_SIZE = 512 * 1024 * 1024
        MAX_SIDE = 2560
        # - `area` is the maximum number of pixels: a larger image would go to the disk, which is refused
        # - `memory`: ImageMagick uses 10 to 16 bytes per pixel
        # - `time` in seconds: only if this process is killed, else it stops ImageMagick earlier
        LIMITS = {width: '100KP', height: '100KP', area: '120MP', memory: '2GiB', map: '2GiB', disk: 0, time: 30}.freeze
        # Of ImageMagick: security policy, and sRGB color profile (made by Little CMS)
        CONFIG_FILES = %w[policy.xml srgb.icc].map { |name| File.join(__dir__, 'magick', name) }.freeze
        QUALITY = 82
        CHUNK_SIZE = 1024 * 1024
        POLL_SEC = 0.1
        MAX_LOG_SIZE = 1000
        private_constant :SIGNATURES, :RAW_EXTENSIONS, :TGA_HEADER, :DPX_TRANSFER, :DPX_LOGARITHMIC, :QUARTER_TURNS, :MAX_FILE_SIZE, :MAX_SIDE, :LIMITS, :CONFIG_FILES, :QUALITY, :CHUNK_SIZE, :POLL_SEC, :MAX_LOG_SIZE

        class << self
          # @return [Boolean] `true` if images can be converted, else the reason is in the log
          def available?
            if Environment.instance.os.eql?(Environment::OS_WINDOWS)
              # ImageMagick converted formats that the security policy of this plugin refuses (seen on Windows Server, reason not known)
              Log.log.warn('Images are not converted on Windows: the security policy of ImageMagick is not applied')
              return false
            end
            Utils.silent_execute(:magick, 'convert', '-version')
            true
          rescue StandardError => e
            Log.log.warn { "ImageMagick cannot be executed, images will not be converted: #{e.message}" }
            false
          end

          # @param size [Integer] Size of the file in bytes
          # @raise [StreamSession::FormatError] if the file is too large
          def check_size(size)
            Aspera.assert(size <= MAX_FILE_SIZE, type: StreamSession::FormatError) { "image too large: #{size} bytes" }
          end

          # @param head [String] First bytes of the file
          # @param name [String] Name of the file
          # @return [Array(String, String)] Format for ImageMagick, and codec
          # @raise [StreamSession::FormatError] if it is not an image of a supported format
          def format(head, name)
            extension = File.extname(name).delete_prefix('.').downcase
            found = SIGNATURES.find { |signature, _format| signature.match?(head) }&.last
            found = [extension, extension] if found&.first.eql?('tiff') && RAW_EXTENSIONS.include?(extension)
            found = %w[tga targa] if found.nil? && extension.eql?('tga') && TGA_HEADER.match?(head)
            Aspera.assert(!found.nil?, type: StreamSession::FormatError) { 'not an image of a supported format' }
            found
          end
        end

        # @param folder  [String]  Existing folder for the temporary files, deleted by the caller
        # @param threads [Integer] Number of threads of ImageMagick
        # @param check   [Proc]    Called regularly, raises an exception to stop the conversion
        def initialize(folder:, threads:, check:)
          @folder = folder
          @threads = threads
          @check = check
          @format = nil
          @codec = nil
        end

        # Copy the image in the temporary folder.
        # If it is stopped by `check`, the copy ends when the caller closes the source.
        # @param source [#read, #size]
        # @param name   [String] Name of the file
        # @return [nil]
        def receive(source, name)
          self.class.check_size(source.size)
          copy = Thread.new { copy(source, name) }
          copy.report_on_exception = false
          wait(copy)
          nil
        end

        # Convert the image received
        # @return [Image]
        # @raise [StreamSession::FormatError] if ImageMagick cannot read it
        def convert
          status = run_magick
          width, height, orientation = File.read(path('size')).split
          valid = status.success? && !orientation.nil? && File.size?(path('webp'))
          Aspera.assert(valid, type: StreamSession::FormatError) { "#{@format}: #{status}: #{messages}" }
          width, height = height, width if QUARTER_TURNS.include?(orientation)
          Image.new(data: File.binread(path('webp')), width: width.to_i, height: height.to_i, codec: @codec)
        end

        private

        def path(name) = File.join(@folder, name)

        # @return [String] Error messages of ImageMagick, without the one of version 7 on the name of its command
        def messages
          lines = File.read(path('log'), MAX_LOG_SIZE, encoding: Encoding::UTF_8).to_s.scrub('?').lines(chomp: true)
          lines.reject { |line| line.empty? || line.start_with?('WARNING: The convert command') }.join(' | ')
        end

        # Wait for the end of a thread, and call `check` meanwhile
        # @return [Object] Value of the thread
        def wait(thread)
          @check.call until thread.join(POLL_SEC)
          thread.value
        end

        def copy(source, name)
          position = 0
          File.open(path('image'), 'wb') do |file|
            while position < source.size
              data = source.read(position, CHUNK_SIZE)
              # known from the first part: the rest is not read for nothing
              @format, @codec = self.class.format(data, name) if position.zero?
              position += file.write(data)
            end
          end
          Aspera.assert(position.positive?, type: StreamSession::FormatError) { 'empty file' }
        end

        # @return [Boolean] `true` for a DPX that is not logarithmic
        def video_dpx? = @format.eql?('dpx') && !DPX_LOGARITHMIC.include?(File.binread(path('image'), 1, DPX_TRANSFER)&.ord)

        # @return [Process::Status]
        def run_magick
          config = path('config')
          FileUtils.mkdir(config)
          FileUtils.cp(CONFIG_FILES, config)
          group = Environment.instance.os.eql?(Environment::OS_WINDOWS) ? {} : {pgroup: true}
          pid = Utils.execute(
            :magick, 'convert', *arguments,
            # no configuration of the user
            env:  {'MAGICK_CONFIGURE_PATH' => config, 'MAGICK_TEMPORARY_PATH' => @folder, 'HOME' => config, 'XDG_CONFIG_HOME' => config},
            mode: :background, in: File::NULL, out: path('size'), err: path('log'), **group
          )
          waiter = ::Process.detach(pid)
          wait(waiter)
        ensure
          if waiter&.alive?
            # the group: also the processes that it started
            ::Process.kill(:KILL, group.empty? ? pid : -pid)
            waiter.join
          end
        end

        # Reduced first: the next operations are then faster, and need less memory
        # @return [Array] Arguments of `magick convert`
        def arguments
          [
            *LIMITS.flat_map { |name, value| ['-limit', name, value] }, '-limit', 'thread', @threads,
            # first image only, for a PSD: all its layers merged
            "#{@format}:#{path('image')}[0]",
            *(video_dpx? ? %w[-set colorspace sRGB] : []),
            '-print', '%w %h %[orientation]\n',
            '-resize', "#{MAX_SIDE}x#{MAX_SIDE}>",
            # a color profile in the image is applied, then CMYK without profile, linear light (EXR)... are converted
            '-profile', File.join(path('config'), 'srgb.icc'), '-colorspace', 'sRGB',
            '-auto-orient', '-strip', '-quality', QUALITY, "webp:#{path('webp')}"
          ]
        end
      end
    end
  end
end
