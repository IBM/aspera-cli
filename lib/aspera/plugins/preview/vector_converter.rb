# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# spellchecker:ignore rsvg png16m svgz nlink DIHDR

require_relative '../../assert'
require_relative '../../log'
require_relative 'sandbox'
require_relative 'vector_formats'
require 'fileutils'
require 'zlib'

module Aspera
  module Plugins
    module Preview
      # Converts SVG, PostScript and EPS to PNG, in a sandbox, for the generator of previews only.
      # The PNG is as little trusted as the source: it is only checked and moved, and shall be converted as another image of the storage.
      class VectorConverter
        # Formats → program, see `VectorFormats`
        TOOLS = {svg: 'rsvg-convert', svgz: 'rsvg-convert', ps: 'gs', eps_binary: 'gs'}.freeze
        # Of the source, or of the SVG once decompressed
        MAX_FILE_SIZE = 128 * 1024 * 1024
        # Of the image, as for `ImageConverter`
        MAX_PIXELS = 120_000_000
        MAX_SIDE = 100_000
        # Pixels per inch of a page of PostScript
        RESOLUTION = 144
        # Names in the folder of the sandbox
        INPUT = 'input'
        OUTPUT = 'output.png'
        # Page of Ghostscript: with one name for all pages, some versions would keep the last one
        OUTPUT_PAGES = 'output%d.png'
        OUTPUT_FIRST_PAGE = 'output1.png'
        PNG_HEAD = /\A\x89PNG\r\n\x1A\n\0\0\0\x0DIHDR/n
        CHUNK_SIZE = 1024 * 1024
        # A link is not followed. Not defined on Windows, that has no sandbox.
        NOFOLLOW = File.const_defined?(:NOFOLLOW) ? File::NOFOLLOW : 0
        private_constant :TOOLS, :MAX_PIXELS, :MAX_SIDE, :RESOLUTION, :INPUT, :OUTPUT, :OUTPUT_PAGES, :OUTPUT_FIRST_PAGE, :PNG_HEAD, :CHUNK_SIZE, :NOFOLLOW

        class << self
          # Log what is missing for these formats: they get the error image
          # @return [nil]
          def check
            return unless Sandbox.available?
            missing = {'rsvg-convert' => 'SVG', 'gs' => 'PostScript and EPS'}.select { |tool, _formats| Sandbox.find(tool).nil? }
            missing.each { |tool, formats| Log.log.warn { "#{tool} not found: #{formats} get the error image" } }
            nil
          end
        end

        # @param folder [String] Existing temporary folder: the sandbox has only a sub folder of it
        def initialize(folder)
          @folder = folder
          @work = File.join(folder, 'sandbox')
        end

        # @param source [String]  Path of the file
        # @param size   [Integer] Maximum width and height of a SVG in the result
        # @return [String] Path of a PNG, in the temporary folder
        # @raise [Aspera::Error] if it is not one of the formats, or not converted
        def convert(source, size)
          format = File.open(source, 'rb') { |file| VectorFormats.find(file.read(VectorFormats::HEAD_SIZE).to_s, source) }
          Aspera.assert(!format.nil?, type: Error) { "not an image of a supported format: #{File.basename(source)}" }
          FileUtils.mkdir(@work)
          copy(source, format)
          case format
          when :svg, :svgz
            Sandbox.run(TOOLS[format], '--format', 'png', '--width', size, '--height', size, '--keep-aspect-ratio', '--output', OUTPUT, INPUT, folder: @work)
            result(OUTPUT)
          when :ps, :eps_binary
            Sandbox.run(
              TOOLS[format], '-q', '-P-', '-dSAFER', '-dBATCH', '-dNOPAUSE', '-dEPSCrop', '-dFirstPage=1', '-dLastPage=1',
              '-sDEVICE=png16m', "-r#{RESOLUTION}", '-dTextAlphaBits=4', '-dGraphicsAlphaBits=4', "-sOutputFile=#{OUTPUT_PAGES}", '-f', INPUT, folder: @work
            )
            result(OUTPUT_FIRST_PAGE)
          else Aspera.error_unexpected_value(format) { 'format' }
          end
        end

        private

        # Copy the source to the folder of the sandbox: a SVG is decompressed, and PostScript is taken out of a binary EPS.
        # What was copied is checked: the storage can change meanwhile.
        def copy(source, format)
          input = File.join(@work, INPUT)
          File.open(source, 'rb') do |file|
            case format
            when :svg, :ps then write(input, file)
            when :svgz then Zlib::GzipReader.wrap(file) { |reader| write(input, reader) }
            when :eps_binary
              position, size = file.read(12).to_s.unpack('x4V2')
              Aspera.assert(!size.nil?, type: Error) { 'EPS: no PostScript' }
              file.seek(position)
              write(input, file, size)
            else Aspera.error_unexpected_value(format) { 'format' }
            end
          end
          expected = TOOLS[format].eql?(TOOLS[:svg]) ? :svg : :ps
          found = VectorFormats.find(File.binread(input, VectorFormats::HEAD_SIZE).to_s, INPUT)
          Aspera.assert(found.eql?(expected), type: Error) { "not an image of a supported format: #{File.basename(source)}" }
        rescue Zlib::Error => e
          raise Error, "SVG: #{e.message}"
        end

        # @param size [Integer, nil] Number of bytes, `nil` for all
        def write(path, input, size = nil)
          written = 0
          File.open(path, 'wb') do |output|
            while (data = input.read([CHUNK_SIZE, *(size - written unless size.nil?)].min)) && !data.empty?
              written += output.write(data)
              Aspera.assert(written <= MAX_FILE_SIZE, type: Error) { "image too large: more than #{MAX_FILE_SIZE} bytes" }
            end
          end
        end

        # Take the PNG out of the folder of the sandbox, which can contain anything: a link to a local file, another format, a huge image...
        # @param name [String] Name of the file written by the program
        # @return [String] Path of the PNG
        def result(name)
          path = File.join(@work, name)
          # Neither a link, nor a device
          stat = File.lstat(path)
          Aspera.assert(stat.file? && stat.nlink.eql?(1), type: Error) { "#{name}: not a file" }
          png = File.join(@folder, 'sandbox.png')
          File.open(path, File::RDONLY | NOFOLLOW | File::BINARY) do |file|
            head = file.read(24).to_s
            Aspera.assert(head.bytesize.eql?(24) && PNG_HEAD.match?(head), type: Error) { "#{name}: not a PNG" }
            width, height = head.unpack('x16N2')
            Aspera.assert([width, height].max <= MAX_SIDE && width * height <= MAX_PIXELS, type: Error) { "image too large: #{width}x#{height}" }
            file.rewind
            write(png, file)
          end
          png
        rescue Errno::ENOENT
          raise Error, 'no image written'
        ensure
          FileUtils.rm_rf(@work)
        end
      end
    end
  end
end
