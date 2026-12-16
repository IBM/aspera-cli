# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../media_info'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(MediaInfo) do
        video = {'codec_type' => 'video', 'codec_name' => 'prores', 'width' => 1920, 'height' => 1080}
        describe = lambda do |stream = {}, format: {}, others: []|
          described_class.from_ffprobe({'streams' => [video.merge(stream), *others], 'format' => {'duration' => '10.5'}.merge(format)})
        end

        it 'describes a camera file' do
          info = describe.call(
            {'avg_frame_rate' => '24000/1001', 'field_order' => 'progressive', 'pix_fmt' => 'yuv422p10le', 'color_primaries' => 'bt2020', 'color_transfer' => 'smpte2084'},
            format: {'bit_rate' => '183500000'},
            others: [
              {'codec_type' => 'audio', 'codec_name' => 'pcm_s24le', 'channels' => 2, 'sample_rate' => '48000', 'tags' => {'language' => 'eng'}},
              {'codec_type' => 'audio', 'codec_name' => 'pcm_s24le', 'channels' => 1, 'sample_rate' => '48000', 'tags' => {'language' => 'und'}},
              {'codec_type' => 'data', 'tags' => {'timecode' => '10:00:00;00'}}
            ]
          )
          expect(info).to(eq(
            duration: 10.5, width: 1920, height: 1080, video_codec: 'prores', audio: true, bit_rate: 183_500_000, frame_rate: 23.976, interlaced: false,
            pixel_format: 'yuv422p10le', color_primaries: 'bt2020', color_transfer: 'smpte2084', timecode: '10:00:00;00',
            audio_tracks: [{codec: 'pcm_s24le', channels: 2, sample_rate: 48_000, language: 'eng'}, {codec: 'pcm_s24le', channels: 1, sample_rate: 48_000}]
          ))
        end

        it 'leaves out what is not known' do
          info = describe.call(
            {'avg_frame_rate' => '0/0', 'r_frame_rate' => '0/0', 'field_order' => 'unknown', 'color_primaries' => 'unknown', 'color_transfer' => 'reserved', 'tags' => {'timecode' => 'none'}},
            format: {'bit_rate' => 'N/A'}
          )
          expect(info).to(eq(duration: 10.5, width: 1920, height: 1080, video_codec: 'prores', audio: false, audio_tracks: []))
        end

        it 'takes the other frame rate when there is no average, and the time code of the file' do
          info = describe.call({'avg_frame_rate' => '0/0', 'r_frame_rate' => '25/1', 'field_order' => 'tt'}, format: {'tags' => {'timecode' => '00:59:50:00'}})
          expect(info).to(include(frame_rate: 25.0, interlaced: true, timecode: '00:59:50:00'))
        end

        it 'is nothing without video or duration' do
          expect(described_class.from_ffprobe({})).to(be_nil)
          expect(describe.call(format: {'duration' => 'N/A'})).to(be_nil)
        end
      end
    end
  end
end
