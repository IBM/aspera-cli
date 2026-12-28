# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# ffmpeg options:
# spellchecker:ignore soffice pauseframes libx264 trunc bufsize muxer apng libmp3lame maxrate posterize movflags faststart
# spellchecker:ignore palettegen paletteuse pointsize bordercolor repage lanczos unoconv optipng reencode conv transframes

require_relative 'utils'
require_relative 'file_types'
require_relative 'image_formats'
require_relative 'vector_converter'
require_relative '../../schema/registry'
require_relative '../../environment'
require_relative '../../log'
require_relative '../../assert'
require 'fileutils'
require 'securerandom'

module Aspera
  module Plugins
    module Preview
      # Generates one preview file for one format for one file at a time.
      class Generator
        # Values for preview_format: output format.
        PREVIEW_FORMATS = %i[png mp4].freeze

        # List of valid ffmpeg option keys for reencode configuration.
        FFMPEG_OPTIONS_LIST = %w[in out].freeze

        # Text preview: number of first lines, and of first bytes, that are rendered
        TEXT_MAX_LINES = 100
        TEXT_MAX_BYTES = 64 * 1024

        # Coders of ImageMagick that read the text file of a text preview (format, and module that contains it)
        TEXT_CODERS = %w[TEXT TXT].freeze

        # Signature of a PDF
        PDF_SIGNATURE = '%PDF-'

        # Coders of ImageMagick for a PDF without `pdftoppm`: PDF, and the formats that Ghostscript writes for ImageMagick
        # (PNG, PAM for CMYK, PBM for black and white, in module PNM)
        PDF_CODERS = %w[PDF PAM PBM PNM].freeze

        # Names of the files given to ImageMagick, in the temporary folder: it expands `*`, `?`, `[...]` and `%d` in a name.
        # The link to the source, and the preview (then moved to the destination)
        MAGICK_INPUT = 'input'
        MAGICK_OUTPUT = 'output.png'

        # Key of the schema of the generator options in the bundle (`schemas/options.yaml`)
        OPTIONS_SCHEMA = 'preview'

        # Generator options, members defined in `schemas/options.yaml`.
        Options = Struct.new(*Schema::Registry.instance.reader(OPTIONS_SCHEMA).current['properties'].keys.map(&:to_sym))

        # CLI needs to know conversion type to know if need skip it.
        # One of CONVERSION_TYPES.
        attr_reader :conversion_type, :destination

        # Node API MIME types are from: http://svn.apache.org/repos/asf/httpd/httpd/trunk/docs/conf/mime.types.
        # The resulting preview file type is taken from destination file extension.
        # Conversion methods are provided by private methods: convert_<conversion_type>_to_<preview_format>.
        #   conversion_type: one of FileTypes::CONVERSION_TYPES.
        #   preview_format: one of Generator::PREVIEW_FORMATS.
        # The conversion video->mp4 is implemented in methods: convert_video_to_mp4_using_<video_conversion>.
        #   conversion method: one of Generator::VIDEO_CONVERSION_METHODS.
        # The source file comes from anybody who can write in the storage: each tool is told its format, found from the content
        # (images, PDF), or reads only some formats (`ffmpeg`), and ImageMagick runs with the security policy of the plugin.
        # @param src [String] Source file path.
        # @param dst [String] Destination file path.
        # @param options [Options] All conversion options.
        # @param main_temp_dir [String] Main temp folder, sub folder will be created for generation.
        # @param mime [String, nil] Optional MIME type as provided by node api (or nil).
        # @raise [Aspera::AssertError] if the type of the file is not supported, or not for this format
        def initialize(src, dst, options, main_temp_dir, mime: nil)
          # Source file path: absolute, a name that starts with `-` is not an option of a tool
          @source = File.expand_path(src)
          # Destination file path
          @destination = dst
          @options = options
          # Temporary folder of this generation: its own name (one from the source file could be the path of the source file)
          @temp_folder = File.join(main_temp_dir, "generator.#{SecureRandom.uuid}")
          # Extract preview format from extension of target file.
          @preview_format_sym = File.extname(@destination).gsub(/^\./, '').to_sym
          @conversion_type = FileTypes.instance.conversion_type(@source, mime)
          @processing_method = "convert_#{@conversion_type}_to_#{@preview_format_sym}"
          if @conversion_type.eql?(:video)
            case @preview_format_sym
            when :mp4
              @processing_method = "#{@processing_method}_using_#{@options.video_conversion}"
            when :png
              @processing_method = "#{@processing_method}_using_#{@options.video_png_conv}"
            end
          end
          @processing_method = @processing_method.to_sym
          Log.log.debug { "method: #{@processing_method}" }
          Aspera.assert(respond_to?(@processing_method, true)) { "no processing known for #{@conversion_type} -> #{@preview_format_sym}" }
        end

        # Creates preview as specified in constructor.
        def generate
          Log.log.debug { "#{@source}->#{@destination} (#{@processing_method})" }
          begin
            send(@processing_method)
            # Check that generated size does not exceed maximum.
            result_size = File.size(@destination)
            Log.log.warn { "preview size exceeds maximum allowed #{result_size} > #{@options.max_size}" } if result_size > @options.max_size
          ensure
            FileUtils.rm_rf(@temp_folder)
          end
        end

        # Path to error image corresponding to preview type.
        # @return [String] The path to the error image.
        def error_asset
          File.expand_path(@preview_format_sym.eql?(:mp4) ? 'video_error.png' : 'image_error.png', File.dirname(__FILE__))
        end

        private

        # Creates a unique temp folder for file.
        # @return [String] The temporary folder path.
        def this_tmpdir
          FileUtils.mkdir_p(@temp_folder)
          return @temp_folder
        end

        # Calculates offset in seconds for video frame extraction.
        # @param duration [Float] Duration of video in seconds.
        # @param start_offset [Numeric] Start offset of parts in seconds.
        # @param total_count [Integer] Total count of parts.
        # @param index [Integer] Index of part (starts at 1).
        # @return [Float] Offset in seconds suitable for ffmpeg -ss option.
        def get_offset(duration, start_offset, total_count, index)
          Aspera.assert_type(duration, Float) { 'duration' }
          return start_offset + ((index - 1) * (duration - start_offset) / total_count)
        end

        # Converts video to MP4 using blend method.
        # Extracts key frames and blends them with transitions.
        def convert_video_to_mp4_using_blend
          p_duration = Utils.video_get_duration(@source)
          p_start_offset = @options.video_start_sec.to_i
          p_key_frame_count = @options.blend_keyframes.to_i
          last_keyframe = nil
          current_index = 1
          frame_rate_hz = 30
          1.upto(p_key_frame_count) do |i|
            Utils.video_dump_frame(
              @source,
              get_offset(p_duration, p_start_offset, p_key_frame_count, i),
              @options.video_scale,
              Utils.get_tmp_num_filepath(this_tmpdir, current_index)
            )
            Utils.video_dupe_frame(this_tmpdir, current_index, @options.blend_pauseframes)
            Utils.video_blend_frames(this_tmpdir, last_keyframe, current_index) unless last_keyframe.nil?
            # Go to last dupe frame.
            last_keyframe = current_index + @options.blend_pauseframes
            # Go after last dupe frame and keep space to blend.
            current_index = last_keyframe + 1 + @options.blend_transframes
          end
          # The frames written above
          Utils.ffmpeg(
            in:      [
              Utils.ffmpeg_fmt(this_tmpdir),
              '-f', 'image2',
              '-framerate', @options.blend_fps
            ],
            formats: %w[image2],
            out:     [
              @destination,
              '-filter:v', "scale='trunc(iw/2)*2:trunc(ih/2)*2'",
              '-codec:v', 'libx264',
              '-r', frame_rate_hz,
              '-pix_fmt', 'yuv420p'
            ]
          )
        end

        # Converts video to MP4 using clips method.
        # Generates n clips starting at offset and concatenates them.
        def convert_video_to_mp4_using_clips
          p_duration = Utils.video_get_duration(@source)
          file_list_file = File.join(this_tmpdir, 'clip_files.txt')
          File.open(file_list_file, 'w+') do |f|
            1.upto(@options.clips_count.to_i) do |i|
              offset_seconds = get_offset(p_duration, @options.video_start_sec.to_i, @options.clips_count.to_i, i)
              tmp_file_name = format('clip%04d.mp4', i)
              Utils.ffmpeg(
                in:  [
                  @source,
                  '-ss', offset_seconds * 0.9
                ],
                out: [
                  File.join(this_tmpdir, tmp_file_name),
                  '-ss', offset_seconds * 0.1,
                  '-t', @options.clips_length,
                  '-filter:v', "scale='#{@options.video_scale}'",
                  '-codec:a', 'libmp3lame'
                ]
              )
              f.puts("file '#{tmp_file_name}'")
            end
          end
          # Concat clips: the list written above, of clips in the same folder
          Utils.ffmpeg(
            in:      [file_list_file, '-f', 'concat', '-safe', 1],
            out:     [@destination, '-codec', 'copy'],
            formats: %w[concat mov]
          )
          File.delete(file_list_file)
        end

        # Converts video to MP4 using re-encoding method.
        # Performs a simple re-encoding with configurable ffmpeg options.
        def convert_video_to_mp4_using_reencode
          options = @options.reencode_ffmpeg
          Aspera.assert_type(options, Hash, type: ParameterError) { 'reencode_ffmpeg' }
          options.each do |k, v|
            Aspera.assert_values(k, FFMPEG_OPTIONS_LIST, type: ParameterError) { 'key' }
            Aspera.assert_type(v, Array, type: ParameterError) { k }
          end
          codec = @options.video_codec || Utils.available_h264_encoder
          in_opts = options['in'] || ['-ss', @options.video_start_sec.to_i * 0.9]
          out_opts = options['out'] || [
            '-t', 60,
            '-codec:v', codec,
            '-profile:v', 'high',
            '-pix_fmt', 'yuv420p',
            '-preset', 'slow',
            '-b:v', '500k',
            '-maxrate', '500k',
            '-bufsize', '1000k',
            '-filter:v', "scale='#{@options.video_scale}'",
            '-threads', '0',
            '-codec:a', 'libmp3lame',
            '-ac', '2',
            '-b:a', '128k',
            '-movflags', 'faststart'
          ]
          Utils.ffmpeg(
            in:  [@source, *in_opts],
            out: [@destination, *out_opts]
          )
        end

        # Converts video to PNG using fixed frame method.
        # Generates a static thumbnail at a specific time offset.
        def convert_video_to_png_using_fixed
          Utils.video_dump_frame(
            @source,
            Utils.video_get_duration(@source) * @options.thumb_vid_fraction,
            @options.thumb_vid_scale,
            @destination
          )
        end

        # Converts video to animated PNG (APNG).
        # Creates an animated thumbnail with looping.
        # @see https://trac.ffmpeg.org/wiki/SponsoringPrograms/GSoC/2015#AnimatedPortableNetworkGraphicsAPNG
        def convert_video_to_png_using_animated
          p_duration = Utils.video_get_duration(@source)
          p_start_offset = @options.video_start_sec.to_i
          p_max_duration = @options.clips_length.to_i
          # If video is shorter than start offset + duration, adjust to capture from start.
          if p_duration <= (p_start_offset + p_max_duration)
            p_start_offset = 0
            p_max_duration = p_duration
          end
          Utils.ffmpeg(
            in:  [
              @source,
              '-ss', p_start_offset,
              '-t', p_max_duration
            ],
            out: [
              @destination,
              '-vf', 'fps=5,scale=120:-1:flags=lanczos',
              '-plays', 0, # Loop forever (0 = infinite loop for APNG).
              '-f', 'apng'
            ]
          )
        end

        # Converts office document to PNG.
        # First converts to PDF, then to PNG image.
        def convert_office_to_png
          tmp_pdf_file = File.join(this_tmpdir, "#{File.basename(@source, File.extname(@source))}.pdf")
          case @options.office_conversion
          when :unoconv
            # `unoconv` is a python wrapper over `soffice`
            Utils.silent_execute(
              :unoconv,
              '-f', 'pdf',
              '-o', tmp_pdf_file,
              @source
            )
          when :soffice
            Utils.silent_execute(
              :soffice,
              '--headless',
              '--invisible',
              '--nocrashreport',
              '--nodefault',
              '--nofirststartwizard',
              '--nologo',
              '--norestore',
              '--convert-to', 'pdf',
              '--outdir', File.dirname(tmp_pdf_file),
              @source
            )
            # soffice creates the file with the source name, so we need to rename it if needed.
            generated_pdf = File.join(File.dirname(tmp_pdf_file), "#{File.basename(@source, File.extname(@source))}.pdf")
            FileUtils.mv(generated_pdf, tmp_pdf_file) if generated_pdf != tmp_pdf_file
          else Aspera.error_unexpected_value(@options.office_conversion) { 'office_conversion' }
          end
          convert_pdf_to_png(tmp_pdf_file)
        end

        # Converts PDF to PNG image: first page.
        # With `pdftoppm` (poppler) when found, else ImageMagick and Ghostscript (which also runs PostScript programs).
        # @param source_file_path [String, nil] Optional source file path, defaults to @source.
        def convert_pdf_to_png(source_file_path = nil)
          source_file_path ||= @source
          Aspera.assert(File.binread(source_file_path, PDF_SIGNATURE.length).eql?(PDF_SIGNATURE), type: Error) { "not a PDF: #{File.basename(source_file_path)}" }
          if Utils.pdftoppm?
            page = File.join(this_tmpdir, 'page')
            Utils.silent_execute(:pdftoppm, '-png', '-singlefile', '-f', 1, '-l', 1, '-scale-to', @options.thumb_img_size, source_file_path, page)
            FileUtils.mv("#{page}.png", @destination)
          else
            magick(
              '-size', "x#{@options.thumb_img_size}",
              '-background', 'white',
              '-flatten',
              "pdf:#{magick_input(source_file_path)}[0]",
              read:      PDF_CODERS,
              delegates: Utils::GHOSTSCRIPT_DELEGATES
            )
          end
        end

        # Converts image to PNG thumbnail.
        # Applies auto-orientation, resizing, and optimization.
        # Only the formats of `ImageFormats`, found from the content. Those of `VectorFormats` (SVG, PostScript) read other files,
        # or are programs: converted to PNG in a sandbox, then this PNG is converted as if it came from the storage.
        def convert_image_to_png
          source = @source
          format, = ImageFormats.find(File.binread(source, ImageFormats::HEAD_SIZE).to_s, source)
          if format.nil?
            source = VectorConverter.new(this_tmpdir).convert(source, @options.thumb_img_size)
            format = 'png'
          end
          magick(
            *ImageFormats.input(format, magick_input(source)),
            '-auto-orient',
            '-thumbnail', "#{@options.thumb_img_size}x#{@options.thumb_img_size}>",
            '-quality', 95,
            '+dither',
            '-posterize', 40,
            read: ImageFormats::CODERS
          )
          Utils.silent_execute(:optipng, @destination)
        end

        # Converts plain text to PNG image.
        # Renders the first lines of the text file as an image.
        # The text is written to a file read by ImageMagick as text: on the command line (`-annotate`),
        # a text starting with `@` would be the name of a file to read, and `%` escapes would be interpreted.
        def convert_plaintext_to_png
          text = String.new(File.binread(@source, TEXT_MAX_BYTES).to_s, encoding: Encoding::UTF_8).scrub('?')
          text_file = File.join(this_tmpdir, 'text.txt')
          File.write(text_file, text.lines.first(TEXT_MAX_LINES).join)
          magick(
            # Size of the page of the text: the rest is not rendered
            '-page', "#{@options.thumb_img_size}x#{@options.thumb_img_size}",
            '-background', 'white',
            '-font', @options.thumb_text_font,
            '-pointsize', 12,
            '-fill', 'black', # Font color.
            # Characters of a page, also those cut at its width: ImageMagick refuses more than 32768 by default (e.g. minified JSON).
            # The text has at most `TEXT_MAX_BYTES`, and the line breaks that ImageMagick adds
            '-define', "text:max-glyphs=#{2 * TEXT_MAX_BYTES}",
            # First page only
            "text:#{text_file}[0]",
            '+page',
            '-trim', # Avoid large blank regions.
            '-bordercolor', 'white',
            '-border', 8,
            '+repage',
            read: TEXT_CODERS
          )
        end

        # Run ImageMagick on a file of the storage, see `Utils.magick`.
        # The preview is written in the temporary folder, then moved to the destination.
        # @param args [Array] Arguments of `magick convert`, without the output
        def magick(*args, read:, delegates: [])
          output = File.join(this_tmpdir, MAGICK_OUTPUT)
          Utils.magick(*args, "png:#{output}", folder: this_tmpdir, read: read, delegates: delegates)
          FileUtils.mv(output, @destination)
        end

        # The name of the file is chosen by anybody: ImageMagick reads it through a link with a fixed name.
        # Else a name with `*`, `?`, `[...]` or `%d` reads other files of its folder.
        # On Windows a hard link: through a symbolic link, ImageMagick read no image data (insufficient image data).
        # @param path [String] Path of the file to give to ImageMagick
        # @return [String] Path of the link (a copy where links cannot be created: other volume, no privilege, JRuby)
        def magick_input(path)
          input = File.join(this_tmpdir, MAGICK_INPUT)
          FileUtils.rm_f(input)
          begin
            case Environment.instance.os
            when Environment::OS_WINDOWS then File.link(path, input)
            when Environment::OS_MACOS, Environment::OS_LINUX, Environment::OS_AIX then File.symlink(File.expand_path(path), input)
            else Aspera.error_unexpected_value(Environment.instance.os) { 'OS' }
            end
          rescue NotImplementedError, SystemCallError
            FileUtils.cp(path, input)
          end
          input
        end
      end
    end
  end
end
