# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Command `transferd install`: nothing is done if the version is already installed

require 'spec_helper'
require_relative '../../../cli/runner'
require_relative '../commands'
require 'tmpdir'
require 'fileutils'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Transferd::Commands) do
      let(:installation) { Ascp::Installation.instance }
      let(:plugin) { described_class.allocate }
      let(:sdk_url) { nil }
      let(:archive_url) { 'https://sdk.example/sdk.zip' }

      around do |example|
        Dir.mktmpdir do |dir|
          @sdk_dir = dir
          previous = Products::Transferd.instance_variable_get(:@sdk_dir)
          Products::Transferd.sdk_directory = dir
          example.run
        ensure
          Products::Transferd.instance_variable_set(:@sdk_dir, previous)
        end
      end

      before do
        allow(plugin).to(receive(:sdk_url_option).and_return(sdk_url))
        allow(installation).to(receive(:sdk_location_for_platform)) { |version:, **| {'version' => version || '2.0.0', 'url' => archive_url} }
        allow(installation).to(receive(:install_sdk).and_return(['IBM Aspera Transfer SDK', '1.1.9', @sdk_dir]))
      end

      describe 'action_install' do
        it 'does not install if the version is already installed' do
          allow(installation).to(receive(:installed_sdk_version).and_return('1.1.9'))
          result = plugin.action_install(version: '1.1.9')
          expect(installation).not_to(have_received(:sdk_location_for_platform))
          expect(installation).not_to(have_received(:install_sdk))
          expect(result.instance_variable_get(:@data)).to(eq("Version 1.1.9 is already installed in #{@sdk_dir}"))
        end

        it 'installs if another version is installed' do
          allow(installation).to(receive(:installed_sdk_version).and_return('1.1.3'))
          plugin.action_install(version: '1.1.9')
          expect(installation).to(have_received(:sdk_location_for_platform).once)
          expect(installation).to(have_received(:install_sdk).with(url: archive_url, version: '1.1.9'))
        end

        it 'installs if nothing is installed' do
          allow(installation).to(receive(:installed_sdk_version).and_return(nil))
          plugin.action_install(version: '1.1.9')
          expect(installation).to(have_received(:install_sdk))
        end

        it 'uses the default version without argument' do
          allow(installation).to(receive(:installed_sdk_version).and_return(Info::SDK_VERSION))
          plugin.action_install
          expect(installation).not_to(have_received(:install_sdk))
        end

        it 'compares with the latest version for LATEST' do
          allow(installation).to(receive(:installed_sdk_version).and_return('2.0.0'))
          plugin.action_install(version: SpecialValues::LATEST)
          expect(installation).not_to(have_received(:install_sdk))
        end

        context 'with an explicit URL' do
          let(:sdk_url) { 'file:///sdk.tar.gz' }

          it 'always installs' do
            allow(installation).to(receive(:installed_sdk_version).and_return('1.1.9'))
            plugin.action_install(version: '1.1.9')
            expect(installation).to(have_received(:install_sdk).with(url: sdk_url, version: '1.1.9'))
          end
        end
      end

      describe 'action_download' do
        let(:folder) { File.join(@sdk_dir, 'complete') }

        before do
          allow(plugin).to(receive(:transfer).and_return(instance_double(Aspera::Plugins::Xfer::TransferAgent, destination_folder: folder)))
          allow(installation).to(receive(:sdk_url_for_platform).and_return(archive_url))
          allow(installation).to(receive(:download_sdk)) do |folder:, **, &block|
            FileUtils.mkdir_p(folder)
            %w[sdk-1.1.9/api/transferd.proto sdk-1.1.9/sbin/transferd other].filter_map(&block).each do |path|
              FileUtils.mkdir_p(File.dirname(File.join(folder, path)))
              FileUtils.touch(File.join(folder, path))
            end
          end
        end

        it 'keeps the folders of the archive, without its main folder' do
          result = plugin.action_download(version: '1.1.9')
          expect(installation).to(have_received(:sdk_url_for_platform).with(version: '1.1.9'))
          expect(installation).to(have_received(:download_sdk).with(folder: folder, url: archive_url, backup: false))
          expect(Dir.glob('**/*', base: folder)).to(contain_exactly('api', 'api/transferd.proto', 'sbin', 'sbin/transferd'))
          expect(result.instance_variable_get(:@data)).to(eq("Downloaded sdk.zip to #{folder}"))
        end

        it 'uses the default version without argument, and the latest one for LATEST' do
          plugin.action_download
          expect(installation).to(have_received(:sdk_url_for_platform).with(version: Info::SDK_VERSION))
          FileUtils.rm_rf(folder)
          plugin.action_download(version: SpecialValues::LATEST)
          expect(installation).to(have_received(:sdk_url_for_platform).with(version: nil))
        end

        it 'accepts an empty folder' do
          Dir.mkdir(folder)
          expect { plugin.action_download }.not_to(raise_error)
        end

        it 'refuses a folder that is not empty, and changes nothing in it' do
          Dir.mkdir(folder)
          File.write(File.join(folder, 'mine'), 'content')
          expect { plugin.action_download }.to(raise_error(BadArgument, /Not an empty folder: .*to-folder/))
          expect(installation).not_to(have_received(:download_sdk))
          expect(Dir.children(folder)).to(eq(['mine']))
        end

        it 'refuses a file as destination' do
          File.write(folder, 'content')
          expect { plugin.action_download }.to(raise_error(BadArgument, /Not an empty folder/))
        end

        context 'with an explicit URL' do
          let(:sdk_url) { 'file:///sdk.tar.gz' }

          it 'uses it' do
            plugin.action_download
            expect(installation).not_to(have_received(:sdk_url_for_platform))
            expect(installation).to(have_received(:download_sdk).with(folder: folder, url: sdk_url, backup: false))
          end
        end
      end
    end

    RSpec.describe(Ascp::Installation) do
      describe 'installed_sdk_version' do
        around do |example|
          Dir.mktmpdir do |dir|
            @sdk_dir = dir
            previous = Products::Transferd.instance_variable_get(:@sdk_dir)
            Products::Transferd.sdk_directory = dir
            example.run
          ensure
            Products::Transferd.instance_variable_set(:@sdk_dir, previous)
          end
        end

        def write_meta(version)
          File.write(File.join(@sdk_dir, Products::INFO_META_FILE), "<product><name>SDK</name><version>#{version}</version></product>")
        end

        it 'is nil if transferd is not installed' do
          write_meta('1.1.9')
          expect(described_class.instance.installed_sdk_version).to(be_nil)
        end

        it 'is nil without meta data file' do
          FileUtils.touch(Products::Transferd.transferd_path)
          expect(described_class.instance.installed_sdk_version).to(be_nil)
        end

        it 'is the version of the meta data file' do
          FileUtils.touch(Products::Transferd.transferd_path)
          write_meta('1.1.9')
          expect(described_class.instance.installed_sdk_version).to(eq('1.1.9'))
        end
      end
    end
  end
end
