# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../log'
require_relative 'utils'
require 'fileutils'
require 'json'
require 'timeout'

module Aspera
  module Plugins
    module Preview
      # One video opened by a player: HLS segments made by `ffmpeg` when they are asked (see `StreamEngine`)
      class StreamSession
        # The file is not a video that `ffmpeg` reads
        class FormatError < StandardError; end
        # The description of the video takes too long to read
        class SlowError < StandardError; end

        SEGMENT_SEC = 6
        # `ffmpeg` is paused when it is that number of segments ahead of the player
        AHEAD = 10
        # A segment that close is waited for, a farther one restarts `ffmpeg` there
        NEAR = 3
        SEGMENT_TIMEOUT_SEC = 60
        POLL_SEC = 0.02
        INIT_FILE = 'init.mp4'
        # - containers of videos only: `ffmpeg` follows the paths found in a playlist, also if it is named `.mp4`
        # - no local file
        # - fixed receive buffer: `ffmpeg` reads the data up to a position that is closer than this size, and the system can grow it to several MB
        INPUT_OPTIONS = ['-protocol_whitelist', 'http,tcp', '-recv_buffer_size', 128 * 1024, '-format_whitelist', 'mov,mp4,mxf,matroska,webm,avi,mpegts,mpeg,asf'].freeze
        VIDEO_FILTER = "bwdif=deint=interlaced,scale=-2:'min(720,ih)',format=yuv420p"
        private_constant :SEGMENT_SEC, :AHEAD, :NEAR, :SEGMENT_TIMEOUT_SEC, :POLL_SEC, :INIT_FILE, :INPUT_OPTIONS, :VIDEO_FILTER

        # @return [#read, #size, #close] Where the bytes of the video come from
        attr_reader :source
        # @return [Hash] `duration`, `width`, `height`, `video_codec`, `audio`
        attr_reader :media

        # @param source  [#read, #size, #close]
        # @param url     [String]  URL where `ffmpeg` reads the source
        # @param folder  [String]  Folder for the segments, deleted at the end
        # @param threads [Integer] Number of threads of `ffmpeg`
        def initialize(source:, url:, folder:, threads:)
          @source = source
          @url = url
          @folder = folder
          @threads = threads
          @mutex = Mutex.new
          @used_at = now
          @closed = false
          # thread that waits for the end of `ffmpeg`
          @ffmpeg = nil
          @paused = false
          # next segment that `ffmpeg` makes, and last one asked by the player
          @next = 0
          @asked = 0
        end

        # Read the description of the video
        # @param timeout_sec [Float] Maximum time
        # @raise [FormatError] if it is not a video
        # @raise [SlowError] if it takes too long
        # @return [nil]
        def probe(timeout_sec)
          output = File.join(@folder, 'probe.json')
          pid = Utils.execute(
            :ffprobe, '-v', 'error', '-show_entries', 'format=duration:stream=codec_type,codec_name,width,height', '-of', 'json', *INPUT_OPTIONS, '-i', @url,
            mode: :background, in: :close, out: output, err: File::NULL
          )
          waiter = ::Process.detach(pid)
          if waiter.join([timeout_sec, 0].max).nil?
            ::Process.kill(:KILL, pid)
            waiter.join
            raise SlowError, 'description of the video not read in time'
          end
          info = waiter.value.success? ? JSON.parse(File.read(output)) : {}
          video = info['streams']&.find { |stream| stream['codec_type'].eql?('video') }
          duration = info.dig('format', 'duration').to_f
          raise FormatError, 'no video, or no duration' if video.nil? || !duration.positive?
          @media = {
            duration:    duration,
            width:       video['width'],
            height:      video['height'],
            video_codec: video['codec_name'],
            audio:       info['streams'].any? { |stream| stream['codec_type'].eql?('audio') }
          }
          nil
        end

        # Playlist of the whole video, before any segment is made: the player can seek anywhere
        # @return [String]
        def playlist
          touch
          lines = ['#EXTM3U', '#EXT-X-VERSION:7', "#EXT-X-TARGETDURATION:#{SEGMENT_SEC}", '#EXT-X-PLAYLIST-TYPE:VOD', %Q(#EXT-X-MAP:URI="#{INIT_FILE}")]
          segment_count.times do |number|
            lines.push(format('#EXTINF:%.3f,', [SEGMENT_SEC, @media[:duration] - (number * SEGMENT_SEC)].min), "#{number}.m4s")
          end
          lines.push('#EXT-X-ENDLIST', '').join("\n")
        end

        # Wait for a file of the playlist, and make it if needed
        # @param name [String] `init.mp4` or `<number>.m4s`
        # @return [String, nil] Path of the file, `nil` if there is no such file
        def file(name)
          touch
          # the init segment comes with any segment
          return File.join(@folder, INIT_FILE) if name.eql?(INIT_FILE) && (made?(INIT_FILE) || segment(@asked))
          number = name[/\A(\d{1,6})\.m4s\z/, 1]&.to_i
          segment_path(number) if number && number < segment_count && segment(number)
        end

        # Follow the segments made, and pause `ffmpeg` when it is far enough ahead of the player. To be called regularly.
        # @return [nil]
        def progress = @mutex.synchronize { update }

        # @return [Float] Number of seconds since the last request of the player
        def idle_sec = now - @used_at

        # End `ffmpeg` and the source, and delete the files
        # @return [nil]
        def close
          @mutex.synchronize do
            @closed = true
            stop
          end
          @source.close
          FileUtils.rm_rf(@folder)
          nil
        end

        private

        def now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

        def touch = @used_at = now

        def segment_count = (@media[:duration] / SEGMENT_SEC).ceil

        def segment_path(number) = File.join(@folder, "#{number}.m4s")

        def made?(name) = File.size?(File.join(@folder, name)) ? true : false

        # @return [Boolean] `true` when the segment is made, by the `ffmpeg` that runs if it is close, else by a new one
        def segment(number)
          limit = now + SEGMENT_TIMEOUT_SEC
          started = false
          @mutex.synchronize { @asked = number }
          while now < limit
            @mutex.synchronize do
              return false if @closed
              update
              return true if made?("#{number}.m4s")
              if !@ffmpeg&.alive? || number < @next || number > @next + NEAR
                # `@asked` changed: the player went elsewhere, its other request decides
                return false if started || !@asked.eql?(number)
                start(number)
                started = true
              end
            end
            sleep(POLL_SEC)
          end
          Log.log.warn { "preview: segment #{number} not made in #{SEGMENT_TIMEOUT_SEC} s" }
          false
        end

        # Methods below: with the mutex held

        def update
          @next += 1 while made?("#{@next}.m4s")
          far = @next > @asked + AHEAD
          return if @ffmpeg.nil? || far.eql?(@paused)
          signal(far ? :STOP : :CONT)
          @paused = far
        end

        # Start `ffmpeg` at a segment
        def start(number)
          stop
          encoder = Utils.available_h264_encoder
          pid = Utils.execute(
            :ffmpeg, '-nostdin', '-v', 'error', '-threads', @threads, '-ss', number * SEGMENT_SEC, *INPUT_OPTIONS, '-i', @url,
            '-map', '0:v:0', '-map', '0:a:0?', '-map_metadata', '-1', '-write_tmcd', '0', '-vf', VIDEO_FILTER,
            '-c:v', encoder, *(encoder.eql?('libx264') ? %w[-preset veryfast -profile:v high] : []), '-threads', @threads,
            '-b:v', '3M', '-maxrate', '3500k', '-bufsize', '6M', '-force_key_frames', "expr:gte(t,n_forced*#{SEGMENT_SEC})", '-sc_threshold', '0',
            '-c:a', 'aac', '-ac', '2', '-ar', '48000', '-b:a', '128k', '-output_ts_offset', number * SEGMENT_SEC,
            # `frag_discont`: the time of a segment is in the segment, not in the init file, which is the same for every start
            '-f', 'hls', '-hls_time', SEGMENT_SEC, '-hls_segment_type', 'fmp4', '-hls_segment_options', 'movflags=+frag_discont',
            '-hls_playlist_type', 'vod', '-hls_flags', 'temp_file', '-start_number', number, '-hls_fmp4_init_filename', INIT_FILE,
            '-hls_segment_filename', File.join(@folder, '%d.m4s'), File.join(@folder, 'ffmpeg.m3u8'),
            mode: :background, in: :close, out: File::NULL, err: File.join(@folder, 'ffmpeg.log')
          )
          @ffmpeg = ::Process.detach(pid)
          @paused = false
          @next = number
        end

        def stop
          return if @ffmpeg.nil?
          signal(:KILL)
          @ffmpeg.join
          @ffmpeg = nil
        end

        def signal(name)
          ::Process.kill(name, @ffmpeg.pid)
        rescue Errno::ESRCH, ArgumentError
          # ended, or signal unknown on this system (Windows): not paused
          nil
        end
      end
    end
  end
end
