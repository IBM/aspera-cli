# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

module Aspera
  module Plugins
    module Preview
      # Description of a video for the application, from the one of `ffprobe`. Names of codecs, formats and colors are the ones of `ffmpeg`.
      module MediaInfo
        # What `ffprobe` reads
        ENTRIES = [
          'format=duration,bit_rate',
          'format_tags=timecode',
          'stream=codec_type,codec_name,width,height,avg_frame_rate,r_frame_rate,field_order,pix_fmt,color_primaries,color_transfer,channels,sample_rate',
          'stream_tags=timecode,language'
        ].join(':').freeze
        # Values of `field_order`: the other ones are not known
        INTERLACED = {'progressive' => false, 'tt' => true, 'bb' => true, 'tb' => true, 'bt' => true}.freeze
        # Values for something that the file does not tell
        NOT_KNOWN = %w[unknown reserved und N/A].freeze
        # Drop frame: the last separator is `;` (or `.`)
        TIMECODE = /\A\d{2}:\d{2}:\d{2}[:;.]\d{2,3}\z/
        # ISO 639, with an optional region
        LANGUAGE = /\A[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8})*\z/
        private_constant :INTERLACED, :NOT_KNOWN, :TIMECODE, :LANGUAGE

        class << self
          # @param info [Hash] Output of `ffprobe` (JSON) with `ENTRIES`
          # @return [Hash, nil] See `Session` in `schemas/server_api.yaml`: what is not known is absent. `nil` if there is no video, or no duration.
          def from_ffprobe(info)
            streams = info.fetch('streams', [])
            video = streams.find { |stream| stream['codec_type'].eql?('video') }
            duration = info.dig('format', 'duration').to_f
            return if video.nil? || !duration.positive?
            audio = streams.select { |stream| stream['codec_type'].eql?('audio') }
            {
              duration:    duration,
              width:       video['width'],
              height:      video['height'],
              video_codec: video['codec_name'],
              audio:       audio.any?,
              **{
                bit_rate:        positive(info.dig('format', 'bit_rate')),
                frame_rate:      frame_rate(video),
                interlaced:      INTERLACED[video['field_order']],
                pixel_format:    known(video['pix_fmt']),
                color_primaries: known(video['color_primaries']),
                color_transfer:  known(video['color_transfer']),
                timecode:        timecode(info, video)
              }.compact,
              audio_tracks: audio.map { |stream| audio_track(stream) }
            }
          end

          private

          def known(value) = NOT_KNOWN.include?(value) ? nil : value

          # @param value [String, Integer, nil] `ffprobe` gives some of the numbers as text
          def positive(value) = value.to_i.positive? ? value.to_i : nil

          # @return [Float, nil] Frames per second, e.g. 23.976 for `24000/1001`
          def frame_rate(video)
            video.values_at('avg_frame_rate', 'r_frame_rate').each do |fraction|
              frames, seconds = fraction.to_s.split('/').map(&:to_i)
              return (frames.to_f / seconds).round(3) if frames&.positive? && seconds&.positive?
            end
            nil
          end

          # Time code of the first frame: of the video, else of the file (MXF) or of a track of time code (MOV)
          def timecode(info, video)
            [video, info['format'], *info['streams']].filter_map { |part| part.dig('tags', 'timecode') }.find { |value| TIMECODE.match?(value) }
          end

          def audio_track(stream)
            language = known(stream.dig('tags', 'language'))
            {
              codec:       known(stream['codec_name']),
              channels:    positive(stream['channels']),
              sample_rate: positive(stream['sample_rate']),
              language:    (language if LANGUAGE.match?(language.to_s))
            }.compact
          end
        end
      end
    end
  end
end
