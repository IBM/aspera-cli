# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Result::Image shown with --format=image: the value may come from a server, so a local file and the browser are limited by the security level.

require_relative 'spec_helper'
require_relative '../lib/aspera/cli/formatter'
require_relative '../lib/aspera/cli/result'
require_relative '../lib/aspera/cli/security'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(Result::Image) do
      let(:security) { Security.instance }
      let(:formatter) { instance_double(Formatter, format_type: :image, display_message: nil, image_options: {}) }
      let(:folder) { Dir.mktmpdir }
      let(:image_file) { File.join(folder, 'image.png').tap { |f| File.binwrite(f, 'IMAGE') } }

      before do
        allow(formatter).to(receive(:format_type=))
        allow(formatter).to(receive(:filter_on_fields)) { |data| data }
        allow(TerminalImage).to(receive(:build) { |blob, **| "shown:#{blob}" })
        allow(Environment.instance).to(receive(:open_uri))
      end

      after do
        security.reset
        FileUtils.rm_rf([folder] + (@extra || []))
      end

      def set_security(level, **paths)
        security.reset
        security.options = {'level' => level}.merge(paths.transform_keys(&:to_s))
      end

      describe 'text mode' do
        before { allow(Environment.instance).to(receive(:url_method).and_return(:text)) }

        it 'reads a local file at level low' do
          set_security('low')
          described_class.new(image_file).format(formatter)
          expect(formatter).to(have_received(:display_message).with(:data, 'shown:IMAGE'))
        end

        it 'reads a local file in allowed_paths at level medium, bare path or file: URL' do
          set_security('medium', allowed_paths: [folder])
          [image_file, UriReader.file_url(image_file)].each do |value|
            described_class.new(value).format(formatter)
          end
          expect(formatter).to(have_received(:display_message).with(:data, 'shown:IMAGE').twice)
        end

        it 'refuses a local file outside of allowed_paths at level medium' do
          set_security('medium', allowed_paths: [Dir.mktmpdir.tap { |d| (@extra ||= []) << d }])
          expect { described_class.new(image_file).format(formatter) }.to(raise_error(BadArgument, /allowed_paths/))
          expect { described_class.new(UriReader.file_url(image_file)).format(formatter) }.to(raise_error(BadArgument, /allowed_paths/))
        end

        it 'refuses a local file at level high' do
          set_security('high')
          expect { described_class.new(image_file).format(formatter) }.to(raise_error(BadArgument, /disabled by security level high/))
        end
      end

      describe 'browser mode' do
        before { allow(Environment.instance).to(receive(:url_method).and_return(:graphical)) }

        it 'opens any value at level low' do
          set_security('low')
          described_class.new('--version').format(formatter)
          expect(Environment.instance).to(have_received(:open_uri).with('--version'))
        end

        it 'opens an http(s) URL at level medium' do
          set_security('medium')
          described_class.new('https://example.com/a.png').format(formatter)
          expect(Environment.instance).to(have_received(:open_uri).with('https://example.com/a.png'))
        end

        it 'refuses a local path or an option at level medium' do
          set_security('medium', allowed_paths: [folder])
          [image_file, UriReader.file_url(image_file), '-a'].each do |value|
            expect { described_class.new(value).format(formatter) }.to(raise_error(BadArgument, /http\(s\)/))
          end
          expect(Environment.instance).not_to(have_received(:open_uri))
        end

        it 'refuses the browser at level high' do
          set_security('high')
          expect { described_class.new('https://example.com/a.png').format(formatter) }.to(raise_error(BadArgument, /disabled by security level high/))
          expect(Environment.instance).not_to(have_received(:open_uri))
        end
      end
    end
  end
end
