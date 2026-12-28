# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/uri_reader'
require_relative '../lib/aspera/ascp/installation'
require 'bundler/setup'
require 'tmpdir'
require 'zlib'
require 'rubygems/package'
require 'zip'

RSpec.describe(Aspera::Ascp::Installation) do
  # @param path [String] Path of archive to create, with a file in a sub folder, like the SDK
  def write_tar_gz(path)
    File.open(path, 'wb') do |file|
      Zlib::GzipWriter.wrap(file) do |gz|
        Gem::Package::TarWriter.new(gz) do |tar|
          tar.add_file_simple('sdk/bin/ascp', 0o755, 'ascp content'.bytesize) { |io| io.write('ascp content') }
        end
      end
    end
  end

  # @param path [String] Path of archive to create, with a file in a sub folder, like the SDK
  def write_zip(path)
    Zip::File.open(path, create: true) { |zip| zip.get_output_stream('sdk/bin/ascp') { |io| io.write('ascp content') } }
  end

  %w[tar.gz zip].each do |extension|
    it "extracts SDK from a local .#{extension} file" do
      Dir.mktmpdir do |dir|
        archive = File.join(dir, "sdk.#{extension}")
        extension.eql?('zip') ? write_zip(archive) : write_tar_gz(archive)
        folder = File.join(dir, 'install')
        described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { '/' }
        expect(File.read(File.join(folder, 'ascp'))).to(eq('ascp content'))
      end
    end
  end

  describe 'extraction with the folders of the archive' do
    # `[name, mode]`
    let(:entries) { [['sdk/api/README.md', 0o644], ['sdk/api/java/README.md', 0o644], ['sdk/sbin/transferd', 0o755]] }

    # @param path [String] Path of archive to create: the content of each file is its name
    def write_entries(path)
      if path.end_with?('.zip')
        Zip::File.open(path, create: true) do |zip|
          entries.each { |name, mode| zip.get_output_stream(name, permissions: mode) { |io| io.write(name) } }
        end
      else
        File.open(path, 'wb') do |file|
          Zlib::GzipWriter.wrap(file) do |gz|
            Gem::Package::TarWriter.new(gz) { |tar| entries.each { |name, mode| tar.add_file_simple(name, mode, name.bytesize) { |io| io.write(name) } } }
          end
        end
      end
    end

    %w[tar.gz zip].each do |extension|
      it "keeps files with the same name in different folders, and the execution right (#{extension})" do
        Dir.mktmpdir do |dir|
          archive = File.join(dir, "sdk.#{extension}")
          write_entries(archive)
          folder = File.join(dir, 'install')
          described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { |name| name }
          entries.each do |name, mode|
            path = File.join(folder, name)
            expect(File.read(path)).to(eq(name))
            expect(File.stat(path).mode.anybits?(0o100)).to(eq(mode.eql?(0o755))) unless Gem.win_platform?
          end
        end
      end
    end

    it 'keeps the first of files extracted to the same path' do
      Dir.mktmpdir do |dir|
        archive = File.join(dir, 'sdk.tar.gz')
        write_entries(archive)
        folder = File.join(dir, 'install')
        described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { '/' }
        expect(File.read(File.join(folder, 'README.md'))).to(eq('sdk/api/README.md'))
      end
    end
  end

  describe 'archive with links' do
    # Security advisory GHSA-mjf3-ccfm-5rwp # cspell:disable-line
    # @param path    [String] Path of archive to create
    # @param entries [Array<Array>] `[:link, name, target]` or `[:file, name, content]`
    def write_tar_gz_entries(path, entries)
      File.open(path, 'wb') do |file|
        Zlib::GzipWriter.wrap(file) do |gz|
          Gem::Package::TarWriter.new(gz) do |tar|
            entries.each do |type, name, value|
              if type.eql?(:link)
                tar.add_symlink(name, value, 0o755)
              else
                tar.add_file_simple(name, 0o755, value.bytesize) { |io| io.write(value) }
              end
            end
          end
        end
      end
    end

    it 'does not write through a symlink to a file outside of the install folder' do
      Dir.mktmpdir do |dir|
        victim = File.join(dir, 'victim.sh')
        File.write(victim, 'SAFE')
        archive = File.join(dir, 'sdk.tar.gz')
        write_tar_gz_entries(archive, [[:link, 'pkg/bin/ascp', victim], [:file, 'pkg/lib/ascp', 'PWNED']])
        folder = File.join(dir, 'install')
        described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { '/' }
        expect(File.read(victim)).to(eq('SAFE'))
        expect(File.symlink?(File.join(folder, 'ascp'))).to(be(false))
      end
    end

    it 'does not write through a link to a folder outside of the install folder, when folders are kept' do
      Dir.mktmpdir do |dir|
        outside = File.join(dir, 'outside')
        Dir.mkdir(outside)
        archive = File.join(dir, 'sdk.tar.gz')
        write_tar_gz_entries(archive, [[:link, 'pkg/bin', outside], [:file, 'pkg/bin/ascp', 'PWNED']])
        described_class.instance.download_sdk(folder: File.join(dir, 'install'), url: Aspera::UriReader.file_url(archive), backup: false) { |name| name }
        expect(Dir.children(outside)).to(be_empty)
      end
    end

    it 'does not create a symlink to a sibling folder sharing the name prefix of the install folder' do
      Dir.mktmpdir do |dir|
        archive = File.join(dir, 'sdk.tar.gz')
        write_tar_gz_entries(archive, [[:link, 'pkg/bin/other', File.join(dir, 'install_evil', 'x')]])
        folder = File.join(dir, 'install')
        described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { '/' }
        expect(File.symlink?(File.join(folder, 'other'))).to(be(false))
      end
    end

    it 'does not create a relative symlink leaving the install folder' do
      Dir.mktmpdir do |dir|
        archive = File.join(dir, 'sdk.tar.gz')
        write_tar_gz_entries(archive, [[:link, 'pkg/bin/up', '../../outside']])
        folder = File.join(dir, 'install')
        described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { '/' }
        expect(File.symlink?(File.join(folder, 'up'))).to(be(false))
      end
    end

    it 'keeps a symlink inside the install folder' do
      Dir.mktmpdir do |dir|
        archive = File.join(dir, 'sdk.tar.gz')
        write_tar_gz_entries(archive, [[:file, 'pkg/bin/real', 'content'], [:link, 'pkg/bin/alias', 'real']])
        folder = File.join(dir, 'install')
        described_class.instance.download_sdk(folder: folder, url: Aspera::UriReader.file_url(archive), backup: false) { '/' }
        expect(File.read(File.join(folder, 'alias'))).to(eq('content'))
      end
    end
  end

  describe 'sdk_locations' do
    let(:locations) { [{'version' => '1.1.9', 'platform' => 'linux-x86_64', 'url' => 'https://sdk.example/sdk.tar.gz'}] }
    let(:referer_url) { 'https://app.example/versions/1.0' }

    around do |example|
      previous = described_class.instance.referer_url
      described_class.instance.referer_url = referer_url
      example.run
    ensure
      described_class.instance.referer_url = previous
    end

    before { allow(Aspera::UriReader).to(receive(:read_first).and_return(locations)) }

    it 'identifies the application when the list is read' do
      described_class.instance.sdk_locations
      expect(Aspera::UriReader).to(have_received(:read_first).with(anything, what: 'SDK locations', headers: {'Referer' => referer_url}))
    end

    it 'tells the version and platform for a download' do
      described_class.instance.sdk_location_for_platform(platform: 'linux-x86_64', version: '1.1.9')
      expect(Aspera::UriReader).to(have_received(:read_first).with(anything, what: 'SDK locations', headers: {'Referer' => "#{referer_url}?sdk=1.1.9&platform=linux-x86_64"}))
    end

    it 'tells latest when no version is given' do
      described_class.instance.sdk_location_for_platform(platform: 'linux-x86_64')
      expect(Aspera::UriReader).to(have_received(:read_first).with(anything, what: 'SDK locations', headers: {'Referer' => "#{referer_url}?sdk=latest&platform=linux-x86_64"}))
    end

    context 'without application URL' do
      let(:referer_url) { nil }

      it 'sends no Referer' do
        described_class.instance.sdk_locations
        expect(Aspera::UriReader).to(have_received(:read_first).with(anything, what: 'SDK locations', headers: {}))
      end
    end
  end

  describe 'install_sdk with folder' do
    around do |example|
      previous = Aspera::Products::Transferd.instance_variable_get(:@sdk_dir)
      Aspera::Products::Transferd.sdk_directory = '/sdk/default'
      example.run
    ensure
      Aspera::Products::Transferd.instance_variable_set(:@sdk_dir, previous)
    end

    it 'installs in the given folder and sets back the SDK folder, also on error' do
      seen = nil
      allow(described_class.instance).to(receive(:download_sdk)) do |folder:, **|
        seen = [folder, Aspera::Products::Transferd.sdk_directory]
        raise 'stop'
      end
      expect { described_class.instance.install_sdk(folder: '/sdk/1.1.9') }.to(raise_error('stop'))
      expect(seen).to(eq(['/sdk/1.1.9', '/sdk/1.1.9']))
      expect(Aspera::Products::Transferd.sdk_directory).to(eq('/sdk/default'))
    end

    it 'installs in the SDK folder without folder' do
      seen = nil
      allow(described_class.instance).to(receive(:download_sdk)) do |folder:, **|
        seen = folder
        raise 'stop'
      end
      expect { described_class.instance.install_sdk }.to(raise_error('stop'))
      expect(seen).to(eq('/sdk/default'))
    end
  end
end
