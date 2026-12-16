# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../log'
require_relative '../../temp_file_manager'
require_relative '../../web_server_simple'
require_relative 'ascp_source'
require_relative 'file_source'
require_relative 'image_converter'
require_relative 'source_servlet'
require_relative 'stream_session'
require 'fileutils'
require 'securerandom'
require 'tmpdir'
require 'uri'

module Aspera
  module Plugins
    module Preview
      # Sessions of command `preview server`: each one plays one video, transcoded on demand. Also converts images, without session.
      #
      # `ffmpeg` reads every source through a web server on the loopback address, with ranges of bytes:
      # it is the same for all types of source, and `ffmpeg` opens no file itself.
      class StreamEngine
        # Maximum number of sessions, or of images, reached
        class BusyError < StandardError; end

        TICK_SEC = 1
        # Maximum time to open a video, or to convert an image: the application waits for the answer, for 30 seconds typically
        OPEN_TIMEOUT_SEC = 24
        private_constant :TICK_SEC, :OPEN_TIMEOUT_SEC

        # @param docroot       [String, nil] Folder of the sources of type `file`, refused if `nil`
        # @param max_sessions  [Integer] Maximum number of sessions at the same time
        # @param max_images    [Integer] Maximum number of images converted at the same time
        # @param threads       [Integer] Number of threads of each `ffmpeg` and ImageMagick
        # @param idle_sec      [Integer] A session without request for that time is closed
        # @param agent_options [Hash]    Parameters of agent `direct` for the sources of type `ascp`
        def initialize(max_sessions:, max_images:, threads:, idle_sec:, docroot: nil, agent_options: {})
          @docroot = docroot
          @max_sessions = max_sessions
          @max_images = max_images
          @threads = threads
          @idle_sec = idle_sec
          @agent_options = agent_options
          # id → session, `nil` while the source is opened
          @sessions = {}
          # number of images being converted
          @images = 0
          # threads that delete the files of the images
          @cleanings = []
          @images_available = ImageConverter.available?
          @mutex = Mutex.new
          @source_server = WebServerSimple.new(URI.parse('http://127.0.0.1:0'))
          @source_server.mount('/', SourceServlet, self)
          @threads_running = [Thread.new { @source_server.start }, Thread.new { tick }]
        end

        # @param id [String]
        # @return [StreamSession, nil]
        def session(id) = @mutex.synchronize { @sessions[id] }

        # Open a video
        # @param spec [Hash] `type` (`file` or `ascp`) and `path`, with `ascp`: `size` and parameters of the transfer spec
        # @return [Array(String, StreamSession)] Identifier, and session
        # @raise [BusyError, ParameterError, StreamSession::FormatError, StreamSession::SlowError, Transfer::Error, Errno::ENOENT]
        def open(spec)
          limit = now + OPEN_TIMEOUT_SEC
          id = SecureRandom.alphanumeric(40)
          @mutex.synchronize do
            raise BusyError, 'too many sessions' if @sessions.size >= @max_sessions
            @sessions[id] = nil
          end
          folder = Dir.mktmpdir('preview', TempFileManager.instance.global_temp)
          source = open_source(spec, File.join(folder, 'source'))
          # A source that cannot be read is not a problem of format
          source.read(0, 1)
          session = StreamSession.new(source: source, url: "#{@source_server.uri}/#{id}", folder: folder, threads: @threads)
          @mutex.synchronize { @sessions[id] = session }
          session.probe(limit - now)
          [id, session]
        rescue StandardError => e
          close_session(id) unless id.nil?
          source&.close if session.nil?
          FileUtils.rm_rf(folder) unless folder.nil?
          raise StreamSession::FormatError, 'empty file' if e.is_a?(EOFError)
          raise
        end

        # Convert an image to WebP. Nothing is kept.
        # @param spec    [Hash] As for `open`
        # @param running [Proc] Gives `false` when the server stops: the conversion ends
        # @return [ImageConverter::Image]
        # @raise [BusyError, ParameterError, StreamSession::FormatError, StreamSession::SlowError, Transfer::Error, Errno::ENOENT]
        def image(spec, running: -> { true })
          limit = now + OPEN_TIMEOUT_SEC
          Aspera.assert(@images_available, type: StreamSession::FormatError) { 'images are not converted by this server (reason in its log)' }
          check = lambda do
            raise StreamSession::SlowError, 'image not converted in time' if now > limit
            raise BusyError, 'the server stops' unless running.call
          end
          take_image_place
          begin
            folder = Dir.mktmpdir('preview', TempFileManager.instance.global_temp)
            # before `ascp` is started
            ImageConverter.check_size(spec['size']) if spec.is_a?(Hash) && spec['size'].is_a?(Integer)
            source = open_source(spec, File.join(folder, 'source'))
            converter = ImageConverter.new(folder: folder, threads: @threads, check: check)
            converter.receive(source, spec['path'])
            converter.convert
          ensure
            @mutex.synchronize { @images -= 1 }
            clean_image(source, folder)
          end
        end

        # @param id [String]
        # @return [nil]
        def close_session(id)
          @mutex.synchronize { @sessions.delete(id) }&.close
          nil
        end

        # Close all the sessions, and wait for the end of the images
        # @return [nil]
        def close
          @mutex.synchronize { @sessions.keys }.each { |id| close_session(id) }
          @mutex.synchronize { @cleanings.dup }.each(&:join)
          @source_server.shutdown
          @threads_running.each(&:kill)
          nil
        end

        private

        def now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

        def open_source(spec, folder)
          Aspera.assert_type(spec, Hash, type: ParameterError)
          values = spec.except('type', 'path', 'size')
          case spec['type']
          when 'file'
            Aspera.assert(!@docroot.nil? && values.empty?, type: ParameterError) { 'source of type file' }
            FileSource.new(docroot: @docroot, path: spec['path'])
          when 'ascp' then AscpSource.new(path: spec['path'], size: spec['size'], transfer_spec: values, folder: folder, agent_options: @agent_options)
          else raise ParameterError, 'type'
          end
        end

        # @raise [BusyError] if there are too many images
        def take_image_place
          @mutex.synchronize do
            raise BusyError, 'too many images' if @images >= @max_images
            @images += 1
          end
        end

        # Close the source of an image, and delete its files, in the background: the end of `ascp` takes 1 or 2 seconds, the answer does not wait for it
        def clean_image(source, folder)
          cleaning = Thread.new do
            source&.close
          ensure
            FileUtils.rm_rf(folder) unless folder.nil?
          end
          @mutex.synchronize do
            @cleanings.select!(&:alive?)
            @cleanings.push(cleaning)
          end
        end

        def tick
          loop do
            sleep(TICK_SEC)
            @mutex.synchronize { @sessions.compact }.each do |id, session|
              session.idle_sec > @idle_sec ? close_session(id) : session.progress
            rescue StandardError => e
              Log.log.error { "preview session: #{e.message}" }
            end
          end
        end
      end
    end
  end
end
