# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Reading of archives that come from outside: names, types of entries and limits checked before an entry is given (`Archive`),
# used by the installation of the SDK (`Ascp::Installation`) and by the markets of plugins (`Market::Archive`).

require_relative '../lib/aspera/archive'
require 'rubygems/package'
require 'stringio'
require 'tmpdir'
require 'fileutils'
require 'zip'
require 'zlib'

module Aspera
  RSpec.describe(Archive) do
    let(:folder) { Dir.mktmpdir }

    after { FileUtils.rm_rf(folder) }

    # @param entries [Array<Hash>] Entries: `name`, `content` (default empty), `typeflag` (default `0`: file), `linkname`
    # @return [StringIO] Archive `.tar.gz`, with headers written as given (no check of the writer)
    def tgz(*entries)
      io = StringIO.new(''.b)
      gzip = Zlib::GzipWriter.new(io)
      entries.each do |entry|
        content = entry.fetch(:content, '').b
        header = Gem::Package::TarHeader.new(name: entry[:name], size: content.bytesize, prefix: '', mode: 0o644,
          typeflag: entry.fetch(:typeflag, '0'), linkname: entry.fetch(:linkname, ''))
        gzip.write(header.to_s)
        gzip.write(content)
        gzip.write("\0" * ((512 - (content.bytesize % 512)) % 512))
      end
      gzip.write("\0" * 1024)
      gzip.finish
      StringIO.new(io.string)
    end

    # @param records [Hash{String => String}] Values of a pax extended header
    # @return [String] Content of the header: records `<LENGTH> <KEY>=<VALUE>\n`, the length including itself
    def pax(records)
      records.map do |key, value|
        record = " #{key}=#{value}\n"
        length = record.bytesize + 1
        length += 1 while (length.to_s.bytesize + record.bytesize) > length
        "#{length}#{record}"
      end.join
    end

    # @return [Array<Array>] Name, kind and link of the entries given
    def entries_of(io, format: :tgz, links: false, hidden: false, **limits)
      result = []
      described_class.each_entry(io, format: format, links: links, hidden: hidden, **limits) { |entry| result.push([entry.name, entry.kind, entry.link]) }
      result
    end

    describe '.format' do
      it 'gives the format from the extension of a name or a URL, else fails' do
        expect(described_class.format('sdk.tar.gz')).to(eq(:tgz))
        expect(described_class.format('https://example.com/pack.tgz?version=1')).to(eq(:tgz))
        expect(described_class.format('sdk.zip')).to(eq(:zip))
        expect { described_class.format('sdk.rar') }.to(raise_error(Error, 'unknown archive extension: sdk.rar'))
      end
    end

    describe '.each_entry' do
      it 'gives the files, without folders, with names without `.` segments' do
        io = tgz({name: './', typeflag: '5'}, {name: './bundle/', typeflag: '5'}, {name: './bundle/plugin.yaml', content: 'name: bundle'}, {name: 'bundle//lib/./a.rb', content: 'a'})
        expect(entries_of(io)).to(eq([['bundle/plugin.yaml', :file, nil], ['bundle/lib/a.rb', :file, nil]]))
      end

      it 'refuses a parent folder, an absolute path, a name with a backslash, a colon or NUL' do
        expect { entries_of(tgz({name: 'bundle/../../etc/passwd', content: 'x'})) }.to(raise_error(Error, 'entry bundle/../../etc/passwd: parent folder (..)'))
        expect { entries_of(tgz({name: '/etc/passwd', content: 'x'})) }.to(raise_error(Error, 'entry "/etc/passwd": invalid name'))
        expect { entries_of(tgz({name: 'bundle\\..\\x', content: 'x'})) }.to(raise_error(Error, /invalid name/))
        expect { entries_of(tgz({name: 'C:x', content: 'x'})) }.to(raise_error(Error, /invalid name/))
      end

      it 'refuses symbolic and hard links unless accepted, devices always' do
        expect { entries_of(tgz({name: 'bundle/link', typeflag: '2', linkname: '/etc/passwd'})) }.to(raise_error(Error, 'entry bundle/link: symlink refused'))
        expect { entries_of(tgz({name: 'bundle/hard', typeflag: '1', linkname: 'bundle/a'})) }.to(raise_error(Error, 'entry bundle/hard: hardlink refused'))
        expect(entries_of(tgz({name: 'lib/link', typeflag: '2', linkname: 'a.so.1'}, {name: 'lib/hard', typeflag: '1', linkname: 'lib/a'}), links: true))
          .to(eq([['lib/link', :symlink, 'a.so.1'], ['lib/hard', :hardlink, 'lib/a']]))
        expect { entries_of(tgz({name: 'dev/sda', typeflag: '4'}), links: true) }.to(raise_error(Error, 'entry dev/sda: type 4 refused'))
      end

      it 'refuses hidden names unless accepted' do
        hidden_file = {name: 'bundle/.origin.yaml', content: 'market: x'}
        expect { entries_of(tgz(hidden_file)) }.to(raise_error(Error, 'entry bundle/.origin.yaml: hidden name'))
        expect(entries_of(tgz(hidden_file), hidden: true)).to(eq([['bundle/.origin.yaml', :file, nil]]))
      end

      it 'refuses an archive whose files are too large, or with too many entries' do
        expect { entries_of(tgz({name: 'a', content: 'x' * 6}, {name: 'b', content: 'x' * 6}), max_size: 10) }.to(raise_error(Error, 'files larger than 10 bytes'))
        expect { entries_of(tgz({name: 'a/', typeflag: '5'}, {name: 'a/b'}, {name: 'a/c'}), max_entries: 2) }.to(raise_error(Error, 'more than 2 entries'))
      end

      it 'takes the name of the next entry from a pax extended header or a GNU long name, skips a global header' do
        long = "bundle/#{'d' * 120}/file.rb"
        io = tgz(
          {name: 'pax_global_header', typeflag: 'g', content: pax('comment' => '<COMMIT>')},
          {name: 'PaxHeader/x', typeflag: 'x', content: pax('path' => long)},
          {name: 'truncated', content: 'a'},
          {name: '././@LongLink', typeflag: 'L', content: "#{long}2\0"},
          {name: 'truncated2', content: 'b'}
        )
        expect(entries_of(io)).to(eq([[long, :file, nil], ["#{long}2", :file, nil]]))
        expect { entries_of(tgz({name: 'PaxHeader/x', typeflag: 'x', content: pax('path' => '../x')}, {name: 'x'})) }.to(raise_error(Error, 'entry ../x: parent folder (..)'))
      end

      it 'refuses a pax extended header that is malformed' do
        expect { entries_of(tgz({name: 'PaxHeader/x', typeflag: 'x', content: "11 no key\n"}, {name: 'x'})) }.to(raise_error(Error, 'invalid archive: invalid pax header'))
        expect { entries_of(tgz({name: 'PaxHeader/x', typeflag: 'x', content: "12 path=\xFF\xFE\n".b}, {name: 'x'})) }.to(raise_error(Error, 'invalid archive: invalid pax header'))
      end

      it 'refuses an archive that is not one' do
        expect { entries_of(StringIO.new('not an archive')) }.to(raise_error(Error, /\Ainvalid archive: /))
      end

      it 'reads a zip archive with the same checks' do
        zip = Zip::OutputStream.write_buffer do |stream|
          stream.put_next_entry('bundle/plugin.yaml')
          stream.write('name: bundle')
        end
        zip.rewind
        expect(entries_of(zip, format: :zip)).to(eq([['bundle/plugin.yaml', :file, nil]]))
        zip = Zip::OutputStream.write_buffer do |stream|
          stream.put_next_entry('../evil')
          stream.write('x')
        end
        zip.rewind
        expect { entries_of(zip, format: :zip) }.to(raise_error(Error, 'entry ../evil: parent folder (..)'))
      end
    end

    describe '.extract' do
      it 'writes the files in the folder' do
        written = described_class.extract(tgz({name: 'bundle/plugin.yaml', content: 'name: bundle'}, {name: 'bundle/lib/a.rb', content: 'a'}),
          folder: folder, format: :tgz, hidden: false)
        expect(written).to(eq(%w[bundle/plugin.yaml bundle/lib/a.rb]))
        expect(File.read(File.join(folder, 'bundle', 'lib', 'a.rb'))).to(eq('a'))
      end

      it 'refuses a link, an entry given twice, or as a file and a folder' do
        expect { described_class.extract(tgz({name: 'link', typeflag: '2', linkname: 'x'}), folder: folder, format: :tgz, hidden: false) }.to(raise_error(Error, 'entry link: symlink refused'))
        expect { described_class.extract(tgz({name: 'a', content: '1'}, {name: 'a', content: '2'}), folder: folder, format: :tgz, hidden: false) }
          .to(raise_error(Error, 'entry a is given twice, or as a file and a folder'))
        expect { described_class.extract(tgz({name: 'b', content: '1'}, {name: 'b/c', content: '2'}), folder: folder, format: :tgz, hidden: false) }
          .to(raise_error(Error, 'entry b/c is given twice, or as a file and a folder'))
      end
    end
  end
end
