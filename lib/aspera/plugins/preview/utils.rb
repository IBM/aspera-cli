# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative '../../assert'
require_relative '../../environment'
require 'English'
require 'tmpdir'
require 'fileutils'
require 'open3'

module Aspera
  module Plugins
    module Preview
      class Utils
        # External binaries used
        EXTERNAL_TOOLS = %i[ffmpeg ffprobe magick optipng unoconv soffice pdftoppm].freeze
        # Used when found, not required
        OPTIONAL_TOOLS = %i[pdftoppm].freeze
        # File name format for temporary files, used by both ffmpeg and ruby(Kernel.format)
        TEMP_FORMAT = 'img%04d.jpg'
        # default parameters for ffmpeg
        FFMPEG_DEFAULT_PARAMS = [
          '-y', # overwrite output without asking
          '-loglevel', 'error' # show only errors and up
        ].freeze
        # Preferred H.264 encoders in order: best quality/compatibility first.
        H264_ENCODER_PREFERENCE = %w[libx264 libopenh264 h264_nvenc h264_amf h264_qsv h264_vaapi h264_v4l2m2m].freeze
        # Formats (demuxers) that `ffmpeg` and `ffprobe` may use to read a file of the storage: containers of video and audio.
        # Not those that open other files or URLs (`concat`, `hls`, `dash`, `image2`...): the format is found in the content, not in the name.
        # A name unknown to the installed `ffmpeg` is ignored.
        VIDEO_FORMATS = %w[
          mov mp4 m4a 3gp 3g2 mj2 matroska webm avi mpegts mpeg mpegvideo m4v h264 hevc h263 mjpeg asf mxf ogg flv dv gxf nut rm ivf flic yuv4mpegpipe wtv
          wav mp3 flac aac aiff
        ].freeze
        # Delegates of the PDF coder of ImageMagick, and their program: Ghostscript
        GHOSTSCRIPT_DELEGATES = %w[ps:alpha ps:cmyk ps:color ps:mono gs].freeze
        # Coders always allowed: the previews are PNG
        MAGICK_OUTPUT_CODERS = %w[PNG].freeze
        # Default maximum time of one execution of a tool, in seconds
        TOOL_TIMEOUT = 600
        private_constant :EXTERNAL_TOOLS, :OPTIONAL_TOOLS, :TEMP_FORMAT, :FFMPEG_DEFAULT_PARAMS, :H264_ENCODER_PREFERENCE, :MAGICK_OUTPUT_CODERS

        class << self
          # @param tool [Symbol] either `unoconv` or `soffice`
          attr_accessor :office_tool

          # @param value [Integer] Maximum time of one execution of a tool, in seconds
          attr_writer :tool_timeout

          # @return [Integer] Maximum time of one execution of a tool, in seconds
          def tool_timeout = @tool_timeout || TOOL_TIMEOUT

          # Return the first H.264 encoder available in the local ffmpeg installation.
          # Result is memoized after the first call.
          # @return [String] encoder name (e.g. 'libx264', 'libopenh264')
          # @raise [EnvironmentError] if no supported H.264 encoder is found
          def available_h264_encoder
            return @available_h264_encoder if defined?(@available_h264_encoder)
            stdout, = execute(:ffmpeg, '-encoders', mode: :capture, exception: false)
            available = stdout.lines.grep(/h264/i).map { |l| l.split[1] }
            @available_h264_encoder = H264_ENCODER_PREFERENCE.find { |enc| available.include?(enc) }
            Aspera.assert(@available_h264_encoder, type: EnvironmentError) { "No supported H.264 encoder found in ffmpeg. Available: #{available.join(', ')}" }
            @available_h264_encoder
          end

          # Check that external tools can be executed.
          # @param skip_types [Array<Symbol>] list of tools to skip
          # @param font [String, nil] font used for the previews of texts, `nil`: not checked
          # @raise [EnvironmentError] if a required tool binary, or the font, is missing
          # @return [nil]
          def check_tools(skip_types = [], font: nil)
            tools_to_check = EXTERNAL_TOOLS - OPTIONAL_TOOLS
            tools_to_check.delete(:unoconv) if skip_types.include?(:office) || office_tool.eql?(:soffice)
            tools_to_check.delete(:soffice) if skip_types.include?(:office) || office_tool.eql?(:unoconv)
            # Check for binaries
            tools_to_check.each do |command_sym|
              silent_execute(command_sym, '-h')
            rescue Errno::ENOENT => e
              raise EnvironmentError, "missing #{command_sym} binary: #{e}"
            rescue
              nil
            end
            Log.log.warn('pdftoppm (poppler) not found: PDF converted with ImageMagick and Ghostscript') unless pdftoppm? || (%i[pdf office] - skip_types).empty?
            magick_policy_applied?
            check_font(font) unless font.nil? || skip_types.include?(:plaintext)
            nil
          end

          # @param name [String] Font name
          # @raise [EnvironmentError] if ImageMagick does not have this font
          # @return [nil]
          def check_font(name)
            command = %w[identify -list font]
            fonts = parse_magick_fonts(execute(:magick, *command, mode: :capture).first)[:fonts]
            Aspera.assert(fonts.any? { |font| font[:name].eql?(name) }, type: EnvironmentError) do
              "Missing font #{name} for the previews of texts, not listed by: magick #{command.join(' ')}. Set option thumb_text_font, or skip texts: --skip.types=@list:,plaintext"
            end
            nil
          end

          # @return [Boolean] `true` if `pdftoppm` is found: it converts PDF without a PostScript interpreter
          def pdftoppm?
            return @pdftoppm if defined?(@pdftoppm)
            @pdftoppm =
              begin
                execute(:pdftoppm, '-v', mode: :capture, exception: false)
                true
              rescue SystemCallError
                false
              end
          end

          # Run `magick convert` with the security policy of the generator, on a file of the storage.
          # The policy allows only the coders of the conversion, no external program (except `delegates`), no network,
          # no file name read in a file (`@`).
          # ImageMagick also reads the policy of the system, after this one: it can refuse more, but a rule that allows a format there wins
          # (see `magick_policy_applied?`).
          # @param args      [Array]         Arguments of `magick convert`: input and output with their format (`<FORMAT>:<PATH>`)
          # @param folder    [String]        Existing temporary folder of the conversion: policy and temporary files of ImageMagick
          # @param read      [Array<String>] Coders that read the input (and modules that contain them)
          # @param delegates [Array<String>] Delegates allowed: tags and programs
          # @raise [EnvironmentError] if ImageMagick does not apply the policy
          # @return [nil]
          def magick(*args, folder:, read:, delegates: [])
            Aspera.assert(magick_policy_applied?, type: EnvironmentError) do
              'ImageMagick does not apply the security policy of the plugin (on Windows, or a policy of the system allows all formats): file not converted'
            end
            config = write_magick_policy(File.join(folder, 'magick'), read: read, delegates: delegates)
            silent_execute(:magick, 'convert', *args, env: magick_environment(config, folder))
          end

          # Check that ImageMagick applies the policy of the generator: a format that it refuses must be refused.
          # This finds a policy that is not read (Windows), or another policy that allows all formats; not a rule that allows one format:
          # the format is always given explicitly.
          # Done once per process.
          # @return [Boolean] `true` if the policy is applied, else a warning is logged
          def magick_policy_applied?
            return @magick_policy_applied if defined?(@magick_policy_applied)
            @magick_policy_applied = Dir.mktmpdir('magick_policy') do |folder|
              config = write_magick_policy(File.join(folder, 'magick'), read: [])
              output = File.join(folder, 'test.png')
              _, stderr, status = execute(:magick, 'convert', 'xc:white', "png:#{output}", mode: :capture, exception: false, env: magick_environment(config, folder))
              # IM7: `not authorized by the security policy` (or `not allowed`, e.g. 7.1.1), IM6: `not authorized`
              !status.success? && stderr.match?(/not (?:authorized|allowed)/) && !File.exist?(output)
            end
            Log.log.warn('ImageMagick does not apply the security policy of the plugin (on Windows, or a policy of the system allows all formats): images, text and PDF (without pdftoppm) get the error image') unless @magick_policy_applied
            @magick_policy_applied
          end

          # Execute external command, verify it is in the supported list.
          # @param args [Array] command name followed by CLI arguments
          # @param mode [Symbol] `:capture`: wait for its end, at most `tool_timeout`, see {#capture}. Else, mode of {Environment.secure_execute}: no maximum time
          # @param kwargs [Hash] execution options passed to {Environment.secure_execute}
          # @raise [Aspera::AssertError] if the command is not in {EXTERNAL_TOOLS}
          # @return [Array(String, String, Process::Status), Object] For `:capture`: stdout, stderr and status. Else, result of {Environment.secure_execute}
          def execute(*args, mode: :execute, **kwargs)
            Aspera.assert_values(args.first, EXTERNAL_TOOLS) { 'command' }
            return capture(*args, **kwargs) if mode.eql?(:capture)
            Environment.secure_execute(*args, mode: mode, **kwargs)
          end

          # Execute external command, capturing and discarding output unless it fails.
          # On failure, the captured stderr is included in the raised exception message.
          # @param args [Array] command name followed by CLI arguments
          # @return [nil]
          def silent_execute(*args, **kwargs)
            execute(*args, mode: :capture, **kwargs)
            nil
          end

          # Execute `ffmpeg`, capturing output.
          # On failure, the ffmpeg stderr is logged at debug level and re-raised.
          # The input is read only from a local file, in one of `formats`.
          # @param in [Array] input file path followed by input options
          # @param out [Array] output file path followed by output options
          # @param global [Array<String>] global options for ffmpeg
          # @param formats [Array<String>] Formats (demuxers) allowed for the input
          # @return [nil]
          def ffmpeg(in:, out:, global: FFMPEG_DEFAULT_PARAMS, formats: VIDEO_FORMATS)
            Aspera.assert_type(global, Array)
            # NOTE: cannot use just "in", as it is a reserved word in ruby
            in_args = binding.local_variable_get(:in).dup
            out_args = out.dup
            Aspera.assert_type(in_args, Array)
            Aspera.assert_type(out_args, Array)
            in_file = in_args.shift
            out_file = out_args.shift
            execute(:ffmpeg, *global, *input_options(formats), *in_args, '-i', in_file, *out_args, out_file, mode: :capture)
            nil
          end

          # Get duration of a video file using `ffprobe`.
          # @param input_file [String] path to video file
          # @return [Float] duration in seconds
          def video_get_duration(input_file)
            return execute(
              :ffprobe,
              '-loglevel', 'error',
              *input_options(VIDEO_FORMATS),
              '-show_entries', 'format=duration',
              '-print_format', 'default=noprint_wrappers=1:nokey=1',
              input_file,
              mode: :capture
            ).first.to_f
          end

          # File output pattern for ffmpeg, including temp folder.
          # @param temp_folder [String] path to temp folder
          # @return [String] file path pattern
          def ffmpeg_fmt(temp_folder)
            return File.join(temp_folder, TEMP_FORMAT)
          end

          # Get numbered temporary file path.
          # @param temp_folder [String] path to temp folder
          # @param file_number [Integer] frame index
          # @return [String] file path
          def get_tmp_num_filepath(temp_folder, file_number)
            return File.join(temp_folder, format(TEMP_FORMAT, file_number))
          end

          # Duplicate a video frame by creating symlinks.
          # @param temp_folder [String] path to temp folder
          # @param index [Integer] frame index to duplicate
          # @param count [Integer] number of duplicate frames to create
          # @return [nil]
          def video_dupe_frame(temp_folder, index, count)
            input_file = get_tmp_num_filepath(temp_folder, index)
            1.upto(count) do |i|
              FileUtils.ln_s(input_file, get_tmp_num_filepath(temp_folder, index + i))
            end
            nil
          end

          # Blend transition frames between two keyframes using ImageMagick.
          # @param temp_folder [String] path to temp folder
          # @param index_begin [Integer] starting frame index
          # @param index_end [Integer] ending frame index
          # @return [nil]
          def video_blend_frames(temp_folder, index_begin, index_end)
            img1 = get_tmp_num_filepath(temp_folder, index_begin)
            img2 = get_tmp_num_filepath(temp_folder, index_end)
            count = index_end - index_begin - 1
            1.upto(count) do |i|
              percent = i * 100 / (count + 1)
              filename = get_tmp_num_filepath(temp_folder, index_begin + i)
              # frames written by `ffmpeg`
              silent_execute(:magick, 'composite', '-blend', percent, "jpeg:#{img2}", "jpeg:#{img1}", "jpeg:#{filename}")
            end
            nil
          end

          # Dump a frame from a video file
          # @param input_file [String] the input file path
          # @param offset_seconds [Integer] the offset in seconds
          # @param scale [String] the scale of the output frame
          # @param output_file [String] the output file path
          # @return [nil]
          def video_dump_frame(input_file, offset_seconds, scale, output_file)
            ffmpeg(
              in:  [input_file, '-ss', offset_seconds],
              out: [output_file, '-frames:v', 1, '-filter:v', "scale='#{scale}'"]
            )
          end

          # Parse the output of `magick identify -list font` command
          # @param output [String] the output from `magick -list font`
          # @return [Hash] with keys :path and :fonts
          #   :path [String] the path to the type.xml file
          #   :fonts [Array<Hash>] array of font hashes with keys:
          #     :name, :family, :style, :stretch, :weight, :metrics, :glyphs, :index
          def parse_magick_fonts(output)
            result = {path: nil, fonts: []}
            current_font = nil
            output.each_line do |line|
              line = line.strip
              # Parse the Path line
              if line.start_with?('Path:')
                result[:path] = line.sub(/^Path:\s*/, '')
              # Parse Font name
              elsif line.start_with?('Font:')
                # Save previous font if exists
                result[:fonts] << current_font if current_font
                # Start new font
                current_font = {name: line.sub(/^Font:\s*/, '')}
              # Parse font properties
              elsif current_font && line.include?(':')
                key, value = line.split(':', 2)
                key = key.strip.gsub(/\s+/, '_').to_sym
                value = value.strip
                # Convert numeric values
                value = value.to_i if key == :weight || key == :index
                current_font[key] = value
              end
            end
            # Don't forget the last font
            result[:fonts] << current_font if current_font
            result
          end

          private

          # Execute a tool that reads a file of anybody: the file may be made so that the tool never ends.
          # After `tool_timeout`, or if this process is interrupted, it is stopped with the processes that it started
          # (e.g. LibreOffice by its script, Ghostscript by ImageMagick): they are in its process group.
          # @param args      [Array]   Command name followed by CLI arguments
          # @param exception [Boolean] `true`: raise if the tool fails
          # @param kwargs    [Hash]    Options of {Environment.secure_execute}
          # @raise [Error] if it is not finished after the maximum time
          # @return [Array(String, String, Process::Status)] stdout, stderr, and status
          def capture(*args, exception: true, **kwargs)
            deadline = monotonic_time + tool_timeout
            pipes = Array.new(2) { IO.pipe }
            # A process group that is not the one of the terminal cannot read it: no input
            pid = Environment.secure_execute(*args, mode: :background, in: File::NULL, out: pipes[0].last, err: pipes[1].last, **process_group, **kwargs)
            waiter = ::Process.detach(pid)
            pipes.map(&:last).each(&:close)
            readers = pipes.map { |reader, _| Thread.new { reader.read }.tap { |thread| thread.report_on_exception = false } }
            # The output ends when all the processes that write it have ended
            finished = [waiter, *readers].all? { |thread| thread.join([deadline - monotonic_time, 0].max) }
            Aspera.assert(finished, type: Error) { "#{args.first}: stopped, not finished in #{tool_timeout} seconds" }
            stdout, stderr = readers.map(&:value)
            Log.dump(:stdout, stdout, level: :trace1)
            Log.dump(:stderr, stderr, level: :trace1)
            status = waiter.value
            Log.dump(:status, status)
            raise "Process failed: #{status.exitstatus} (#{stderr})" if exception && !status.success?
            [stdout, stderr, status]
          ensure
            stop(pid, waiter) unless waiter.nil? || finished
            readers&.each(&:kill)
            pipes&.flatten&.each(&:close)
          end

          def monotonic_time = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

          # @return [Hash] Option of `Process.spawn`: the tool is the leader of a new process group (not on Windows)
          def process_group = Environment.instance.os.eql?(Environment::OS_WINDOWS) ? {} : {pgroup: true}

          # Stop a tool and the processes of its group, also if only these still run. Windows: only the tool.
          # @param pid    [Integer] Process of the tool
          # @param waiter [Thread]  Waits for the end of the tool
          def stop(pid, waiter)
            if !process_group.empty?
              ::Process.kill(:KILL, -pid)
            elsif waiter.alive?
              ::Process.kill(:KILL, pid)
            end
            waiter.join
            nil
          rescue Errno::ESRCH, Errno::EPERM
            # ended meanwhile (`EPERM`: macOS, ended but not waited yet)
            nil
          end

          # Input options of `ffmpeg` and `ffprobe`: the input is a local file, of one of the formats
          # @param formats [Array<String>] Formats (demuxers) allowed
          # @return [Array<String>]
          def input_options(formats) = ['-protocol_whitelist', 'file', '-format_whitelist', formats.join(',')]

          # Environment of ImageMagick: its configuration first in `config`, then in the folders of the user (e.g. fonts), its temporary files in `folder`
          def magick_environment(config, folder)
            user_paths = ENV.fetch('MAGICK_CONFIGURE_PATH', '')
            {'MAGICK_CONFIGURE_PATH' => [config, user_paths].reject(&:empty?).join(File::PATH_SEPARATOR), 'MAGICK_TEMPORARY_PATH' => folder}
          end

          # Write the security policy of ImageMagick for the generator.
          # In each domain, the last rule that matches a name decides.
          # @param config    [String]        Folder of the configuration of ImageMagick, created
          # @param read      [Array<String>] Coders allowed to read
          # @param delegates [Array<String>] Delegates allowed
          # @return [String] The folder `config`
          def write_magick_policy(config, read:, delegates: [])
            rules = [
              ['delegate', 'none', '*'],
              (['delegate', 'execute', delegates] unless delegates.empty?),
              ['filter', 'none', '*'],
              ['path', 'none', '@*'],
              ['coder', 'none', '*'],
              (['coder', 'read', read] unless read.empty?),
              ['coder', 'read | write', MAGICK_OUTPUT_CODERS]
            ].compact
            FileUtils.mkdir_p(config)
            File.write(File.join(config, 'policy.xml'), <<~XML)
              <?xml version="1.0" encoding="UTF-8"?>
              <policymap>
              #{rules.map { |domain, rights, pattern| %(  <policy domain="#{domain}" rights="#{rights}" pattern="#{magick_pattern(pattern)}"/>) }.join("\n")}
              </policymap>
            XML
            config
          end

          # @param names [String, Array<String>] One pattern, or names
          # @return [String] Pattern of a rule of the policy
          def magick_pattern(names)
            return names if names.is_a?(String)
            names.each { |name| Aspera.assert(name.match?(/\A[A-Za-z0-9:]+\z/)) { "name of policy: #{name}" } }
            names.size.eql?(1) ? names.first : "{#{names.join(',')}}"
          end
        end
      end
    end
  end
end
