# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'
require_relative 'log'
require 'fileutils'

module Aspera
  # Reading of archives that come from outside (a download, a file given by the user): `.tar.gz` (`.tgz`) and `.zip`.
  # Each entry is checked before it is given: its name (no absolute path, no `..`, no `\`, `:` nor NUL; hidden names refused on request),
  # its type (regular files and folders, links only on request; devices refused), and the limits of the whole archive (number of entries, size of the files).
  # An entry that is refused makes the whole archive refused (`Error`): nothing is given after it.
  module Archive
    # An entry of an archive, checked
    # @!attribute name [String]        Path in the archive, relative, segments separated by `/` (no `.` segment)
    # @!attribute kind [Symbol]        `:file`, `:directory`, `:symlink` or `:hardlink` (links only if accepted)
    # @!attribute link [String, nil]   Target of a link, as written in the archive (not checked: the caller checks it), else `nil`
    # @!attribute size [Integer]       Size of a file, `0` for other kinds
    # @!attribute io   [IO, nil]       Content of a file, read before the next entry, else `nil`
    # @!attribute executable [Boolean] `true` for a file that its owner can execute
    Entry = Data.define(:name, :kind, :link, :size, :io, :executable)

    # Formats, by extension of the name of the archive
    FORMATS = {'.tar.gz' => :tgz, '.tgz' => :tgz, '.zip' => :zip}.freeze
    # Default limits of an archive: total size of the files, and number of entries
    MAX_SIZE = 1 << 30
    MAX_ENTRIES = 20_000
    # Types of entries of tar, by `typeflag`: regular file (old archives: NUL), folder, symbolic link, hard link
    TAR_KINDS = {'0' => :file, "\0" => :file, '5' => :directory, '2' => :symlink, '1' => :hardlink}.freeze
    # Types of entries of tar that give the name of the next entry: extended header (pax) and long name (GNU)
    TAR_NEXT_NAME = %w[x L].freeze
    # Global extended header (pax): metadata of the archive, e.g. the commit of a `git archive`
    TAR_GLOBAL = 'g'
    # Most size of a header that gives the name of the next entry: read in memory
    MAX_HEADER = 65_536
    private_constant :TAR_KINDS, :TAR_NEXT_NAME, :TAR_GLOBAL, :MAX_HEADER

    class << self
      # @param name [String] Name of the archive, or URL
      # @return [Symbol] Format, see `FORMATS`
      # @raise [Error] If the extension is not one of `FORMATS`
      def format(name)
        path = name[/\A[^?#]*/]
        FORMATS.each { |extension, format| return format if path.end_with?(extension) }
        raise Error, "unknown archive extension: #{name}"
      end

      # Give the entries of an archive, after their checks. Folders are checked, but not given.
      # @param io          [IO]          Content of the archive
      # @param format      [Symbol]      Format, see `FORMATS`
      # @param links       [Boolean]     `true`: links are given (the caller checks the target), `false`: refused
      # @param hidden      [Boolean]     `true`: names with a segment starting with a dot are given, `false`: refused
      # @param max_size    [Integer]     Most total size of the files, uncompressed
      # @param max_entries [Integer]     Most number of entries
      # @param select      [#call, nil]  `(name)`: name of the entry to give (e.g. without a top folder), `nil` to skip it;
      #   called after the checks of the name and of the limits, before the other checks: a skipped entry is not refused for its type or a hidden name
      # @yieldparam entry [Entry] Entry, not a folder
      # @return [nil]
      # @raise [Error] If an entry is refused, or if a limit is reached
      def each_entry(io, format:, links:, hidden:, max_size: MAX_SIZE, max_entries: MAX_ENTRIES, select: nil)
        Aspera.assert(block_given?, 'missing block')
        limits = {size: 0, entries: 0, max_size: max_size, max_entries: max_entries}
        check = lambda do |name, kind, link, size, entry_io, executable|
          entry = checked_entry(name, kind, link, size, entry_io, executable, links: links, hidden: hidden, limits: limits, select: select)
          yield(entry) unless entry.nil? || entry.kind.eql?(:directory)
        end
        case format
        when :tgz then each_tar_entry(io, &check)
        when :zip then each_zip_entry(io, &check)
        else Aspera.error_unexpected_value(format)
        end
        nil
      end

      # Extract the files and folders of an archive in a folder: no link (refused), no file already there (refused).
      # Folders are created with mode `0755`, files with `0644` (umask applied).
      # @param io     [IO]     Content of the archive
      # @param folder [String] Folder, existing
      # @param kwargs [Hash]   `format`, `hidden`, `max_size`, `max_entries`, `select` of `each_entry`
      # @return [Array<String>] Files written, relative to the folder
      # @raise [Error] If an entry is refused (files written before it are left), or if a limit is reached
      def extract(io, folder:, **kwargs)
        written = []
        each_entry(io, links: false, **kwargs) do |entry|
          path = File.join(folder, entry.name)
          begin
            FileUtils.mkdir_p(File.dirname(path), mode: 0o755)
            # Not more than the size declared (checked against the limits): an entry that gives more or less is refused
            copied = File.open(path, File::WRONLY | File::CREAT | File::EXCL | File::BINARY, 0o644) { |file| IO.copy_stream(entry.io, file, entry.size + 1) }
            raise Error, "entry #{entry.name}: #{copied} bytes, #{entry.size} declared" unless copied.eql?(entry.size)
          rescue Errno::EEXIST, Errno::EISDIR, Errno::ENOTDIR
            raise Error, "entry #{entry.name} is given twice, or as a file and a folder"
          end
          written.push(entry.name)
        end
        written
      end

      private

      # @return [Entry, nil] The entry, checked, `nil` if not selected
      # @raise [Error] If the entry is refused, or if a limit is reached
      def checked_entry(name, kind, link, size, io, executable, links:, hidden:, limits:, select:)
        raise Error, "entry #{name.inspect}: invalid name" if name.empty? || name.match?(%r{\A/|[\\:\0]})
        segments = name.split('/').reject { |segment| segment.empty? || segment.eql?('.') }
        raise Error, "entry #{name}: parent folder (..)" if segments.include?('..')
        limits[:entries] += 1
        raise Error, "more than #{limits[:max_entries]} entries" if limits[:entries] > limits[:max_entries]
        size = kind.eql?(:file) ? size : 0
        limits[:size] += size
        raise Error, "files larger than #{limits[:max_size]} bytes" if limits[:size] > limits[:max_size]
        name = segments.join('/')
        # The root folder itself (`./`) has no segment: it is a folder of the archive, not given
        kind = :directory if segments.empty?
        unless select.nil? || segments.empty?
          name = select.call(name)
          return if name.nil?
          segments = name.split('/')
        end
        raise Error, "entry #{name}: hidden name" if !hidden && segments.any? { |segment| segment.start_with?('.') }
        raise Error, "entry #{name}: #{kind} refused" unless %i[file directory].include?(kind) || (links && %i[symlink hardlink].include?(kind))
        Entry.new(name: name, kind: kind, link: link, size: size, io: kind.eql?(:file) ? io : nil, executable: kind.eql?(:file) && executable)
      end

      # @param io [IO] Archive `.tar.gz`
      # @yieldparam name [String], kind [Symbol], link [String, nil], size [Integer], io [IO], executable [Boolean]
      def each_tar_entry(io)
        require 'zlib'
        require 'rubygems/package'
        # Not `wrap`: the IO of the caller is not closed
        gzip = Zlib::GzipReader.new(io)
        begin
          Gem::Package::TarReader.new(gzip) do |tar|
            # Name and link given by the header before the entry (pax extended header or GNU long name)
            next_name = {}
            tar.each do |entry|
              typeflag = entry.header.typeflag
              if TAR_NEXT_NAME.include?(typeflag)
                raise Error, "invalid archive: header #{typeflag} of #{entry.header.size} bytes" if entry.header.size > MAX_HEADER
                next_name = typeflag.eql?('L') ? {'path' => entry.read.to_s.delete_suffix("\0")} : pax_records(entry.read.to_s)
                next
              end
              next if typeflag.eql?(TAR_GLOBAL)
              name = next_name.fetch('path', entry.full_name)
              link = next_name.fetch('linkpath', entry.header.linkname)
              next_name = {}
              yield(name, TAR_KINDS.fetch(typeflag, :"type #{typeflag}"), link.to_s.empty? ? nil : link, entry.header.size, entry, executable_mode?(entry.header.mode))
            end
          end
        ensure
          gzip.finish
        end
      rescue Zlib::Error, Gem::Package::TarInvalidError => e
        raise Error, "invalid archive: #{e.message}"
      end

      # @param mode [Integer, nil] Unix permissions of a file, `nil`: not given (e.g. zip archive created on Windows)
      # @return [Boolean] `true` if the owner can execute the file
      def executable_mode?(mode) = !mode.nil? && mode.anybits?(0o100)

      # @param data [String] Content of a pax extended header: records `<LENGTH> <KEY>=<VALUE>\n`
      # @return [Hash{String => String}] Values, by key
      def pax_records(data)
        records = {}
        position = 0
        while position < data.bytesize
          length = data.byteslice(position, 20)[/\A\d+/].to_i
          raise Error, 'invalid archive: invalid pax header' unless length.positive?
          record = data.byteslice(position, length).b
          key, value = record.sub(/\A\d+ /n, '').delete_suffix("\n").split('=', 2)
          value = value&.force_encoding(Encoding::UTF_8)
          raise Error, 'invalid archive: invalid pax header' if value.nil? || !value.valid_encoding?
          records[key.force_encoding(Encoding::UTF_8)] = value
          position += length
        end
        records
      end

      # @param io [IO] Archive `.zip`
      # @yieldparam name [String], kind [Symbol], link [String, nil], size [Integer], io [IO], executable [Boolean]
      def each_zip_entry(io)
        require 'zip'
        Zip::File.open_buffer(io) do |zip_file|
          zip_file.each do |entry|
            kind = if entry.directory? then :directory
            elsif entry.symlink? then :symlink
            elsif entry.file? then :file
            else :"type #{entry.ftype}"
            end
            if kind.eql?(:file)
              entry.get_input_stream { |stream| yield(entry.name, kind, nil, entry.size, stream, executable_mode?(entry.unix_perms)) }
            else
              yield(entry.name, kind, kind.eql?(:symlink) ? entry.get_input_stream(&:read) : nil, 0, nil, false)
            end
          end
        end
      rescue Zip::Error => e
        raise Error, "invalid archive: #{e.message}"
      end
    end
  end
end
