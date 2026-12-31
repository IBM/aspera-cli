# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative 'folder'
require_relative '../archive'
require_relative '../assert'
require_relative '../rest'
require_relative '../uri_reader'
require 'digest'
require 'fileutils'
require 'tmpdir'

module Aspera
  module Market
    # Market in an archive `.tgz`, e.g. a pack made for a host without access to the markets: the index and the bundles at the root of the archive.
    # Given by a URL `https:` (e.g. an internal mirror), `file:`, or a path; with an optional SHA-256, checked before the archive is read.
    # The archive is extracted (see `Aspera::Archive.extract`: no link, no hidden file, limits) to a temporary folder, read as a `Folder`; `cleanup` deletes it.
    class Archive
      # Most number of redirects of the download of an archive on `https:`
      DOWNLOAD_REDIRECTS = 3

      # @return [String] URL or path of the archive
      attr_reader :url

      # @param url         [String]      `https:` or `file:` URL, or path of the archive
      # @param sha256      [String, nil] SHA-256 of the archive (hexadecimal), checked before it is read; `nil`: not checked
      # @param max_size    [Integer]     Most size of the archive, and of its files
      # @param max_entries [Integer]     Most number of entries of the archive
      def initialize(url, sha256: nil, max_size: Aspera::Archive::MAX_SIZE, max_entries: Aspera::Archive::MAX_ENTRIES)
        Aspera.assert(sha256.nil? || sha256.match?(/\A\h{64}\z/), type: ParameterError) { "sha256 of #{url}: 64 hexadecimal digits expected" }
        # A path has no scheme: a drive letter of Windows (`C:`) is not one
        @remote = url.match?(/\A[a-z][a-z0-9+.-]+:/i) || UriReader.file?(url)
        Aspera.assert(!@remote || UriReader.file?(url) || url.start_with?('https:'), type: ParameterError) { "archive of a market: https: or file: URL expected: #{url}" }
        @url = url
        @sha256 = sha256&.downcase
        @limits = {max_size: max_size, max_entries: max_entries}
        @temp = nil
        @folder = nil
      end

      # @return [Folder] The market, extracted on first use
      # @raise [Error] If the archive cannot be read, its SHA-256 differs, or an entry is refused
      def extracted
        @folder ||= Folder.new(extract)
      end

      # @return [Hash] Index of the market, valid (see `Folder#index`)
      # @raise [Error] If the archive cannot be read, or its index is missing or invalid
      def index = extracted.index

      # @param name [String] File relative to the root of the archive, e.g. `<NAME>/SKILL.md`
      # @return [String, nil] Content of the file, `nil` if not found
      # @raise [Error] If the archive cannot be read
      def file(name) = extracted.file(name)

      # @param name   [String] Name of a bundle
      # @param commit [String] Commit of a version
      # @raise [Error] Always: a pack has one version of each plugin, without `versions`
      def bundle_at(name, commit)
        raise Error, "archive #{@url}: one version of #{name}, not the one of commit #{commit}"
      end

      # Delete the extracted files
      # @return [nil]
      def cleanup
        FileUtils.rm_rf(@temp) unless @temp.nil?
        @temp = nil
        @folder = nil
      end

      private

      # @return [String] Local path of the archive: for `https:`, downloaded in the temporary folder (size limited while received); for `file:`, its path
      def local_path
        return UriReader.expand_home(@url) unless @remote
        return UriReader.file_path(@url) if UriReader.file?(@url)
        path = File.join(@temp, 'download.tgz')
        Market.download(Rest::Client.new(base_url: @url, redirect_max: DOWNLOAD_REDIRECTS), nil, path, max_size: @limits[:max_size], what: 'download')
        path
      end

      # @return [String] Folder of the extracted market
      def extract
        @temp = Dir.mktmpdir('market')
        path = local_path
        # `file:///` is followed by the path as it is: `file:///folder` is relative to the current folder
        raise Error, "archive #{@url}: not found#{": #{File.expand_path(path)}" if UriReader.file?(@url)}" unless File.file?(path)
        raise Error, "archive #{@url}: larger than #{@limits[:max_size]} bytes" if File.size(path) > @limits[:max_size]
        unless @sha256.nil?
          actual = Digest::SHA256.file(path).hexdigest
          raise Error, "archive #{@url}: SHA-256 is #{actual}, expected #{@sha256}" unless actual.eql?(@sha256)
        end
        content = File.join(@temp, 'market')
        Dir.mkdir(content)
        File.open(path, 'rb') { |io| Aspera::Archive.extract(io, folder: content, format: :tgz, hidden: false, **@limits) }
        content
      rescue Error, Rest::CallError => e
        cleanup
        raise Error, e.message.start_with?("archive #{@url}") ? e.message : "archive #{@url}: #{e.message}"
      end
    end
  end
end
