# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/ascp/installation'
require_relative '../../lib/aspera/rest'
require_relative '../../lib/aspera/uri_reader'
require 'json'
require 'stringio'

# Versions of the Aspera Transfer SDK (`transferd`) published by IBM, compared with those known by `ascli` (`docs/sdk_location.yaml`)
module SdkVersions
  # Catalog of IBM API Hub: the web page of the downloads reads its content here
  CATALOG_URL = 'https://developer.ibm.com/rest/api-hub-catalog/hub/products'
  PRODUCT_ID = 'aspera--aspera-transfer-sdk'
  # Titles of the release notes, one per version
  NOTES_VERSION = /Transfer SDK v?(\d+\.\d+\.\d+)/
  # Name of an archive: operating system, architecture
  ARCHIVE_NAME = %r{/ibm-aspera-transfer-sdk-([a-z]+)-([a-z0-9]+)-[0-9.]+\.(?:tar\.gz|zip)\z}
  # Names used by `ascli`, when they are not those of the archives
  OS_NAMES = {'macos' => 'osx'}.freeze
  ARCH_NAMES = {'amd64' => 'x86_64', 'aarch64' => 'arm64', 's390x' => 's390'}.freeze
  # In the archive: executable `ascp`, and in this file its version and commit
  ASCP_FILE = %r{(?:\A|/)bin/ascp(?:\.exe)?\z}
  ASCP_VERSION = /(?<![\d.])(\d+\.\d+\.\d+\.\d+) ([0-9a-f]{7})\b/n
  GLIBC_VERSION = /GLIBC_(\d+\.\d+)/n
  private_constant :CATALOG_URL, :PRODUCT_ID, :NOTES_VERSION, :ARCHIVE_NAME, :OS_NAMES, :ARCH_NAMES, :ASCP_FILE, :ASCP_VERSION, :GLIBC_VERSION

  class << self
    # @return [Hash] `versions`: in the release notes, `urls`: archives by version, on the downloads page (usually only the last version)
    def published
      # The identifier of the content changes when IBM publishes a version
      content_url = "#{CATALOG_URL}/#{read_json("#{CATALOG_URL}/#{PRODUCT_ID}").fetch('contentFetchId')}/content"
      {
        versions: Aspera::UriReader.read("#{content_url}/releaseNotes.md").scan(NOTES_VERSION).flatten.uniq,
        urls:     read_json("#{content_url}/downloads.json").fetch('sections').flat_map { |section| section.fetch('subsections') }.to_h do |version|
          [version.fetch('title'), version.fetch('downloadEntries').map { |entry| entry.fetch('url') }]
        end
      }
    end

    # @param published [Hash] See `published`
    # @return [String] Last version
    def latest(published)
      versions = published[:versions] | published[:urls].keys
      raise 'No version of the Transfer SDK found in the catalog of IBM: has its format changed?' if versions.empty? || published[:urls].values.all?(&:empty?)
      versions.max_by { |version| Gem::Version.new(version) }
    end

    # @param published       [Hash]        See `published`
    # @param locations       [Array<Hash>] Content of `docs/sdk_location.yaml`
    # @param default_version [String]      Version installed by default
    # @return [Array<String>] Problems found, empty if up to date
    def problems(published, locations, default_version)
      latest = latest(published)
      known = locations.map { |location| location['version'] }
      errors = (published[:versions] - known).map { |version| "version #{version} is missing" }
      errors.concat(missing_urls(published, locations).values.flatten.map { |url| "archive is missing: #{url}" })
      errors.push("default version is #{default_version}, the latest is #{latest}") unless default_version.eql?(latest)
      errors
    end

    # @param published [Hash]        See `published`
    # @param locations [Array<Hash>] Content of `docs/sdk_location.yaml`
    # @return [Array<Hash>] Locations to add: archives of the downloads page that are not known
    def new_locations(published, locations)
      # The time is mostly the download of the archives
      missing_urls(published, locations).flat_map { |version, urls| urls.map { |url| Thread.new { location(version, url) } } }.map(&:value)
    end

    private

    # @return [Hash] Content of the URL: already parsed if the server declares its type
    def read_json(url)
      content = Aspera::UriReader.read(url)
      content.is_a?(String) ? JSON.parse(content) : content
    end

    # @return [Hash{String => Array<String>}] Archives that are not known, by version
    def missing_urls(published, locations)
      known = locations.map { |location| location['url'] }
      published[:urls].transform_values { |urls| urls - known }
    end

    # Download an archive, and read the versions in `ascp`, which is not executed (it may be for another system)
    # @return [Hash] Entry of `docs/sdk_location.yaml`
    def location(version, url)
      os, arch = ARCHIVE_NAME.match(url)&.captures
      raise "Unknown name of archive: #{url}" if os.nil?
      os = OS_NAMES.fetch(os, os)
      arch = ARCH_NAMES.fetch(arch, arch)
      ascp = ascp_content(url)
      ascp_version, commit = ASCP_VERSION.match(ascp)&.captures
      raise "Version of ascp not found in #{url}" if ascp_version.nil? && !ascp.empty?
      {
        'version'    => version,
        'os'         => os,
        'arch'       => arch,
        'platform'   => "#{os}-#{arch}",
        'url'        => url,
        'ascp'       => ascp_version,
        'ascp_glibc' => ascp.scan(GLIBC_VERSION).flatten.max_by { |glibc| Gem::Version.new(glibc) },
        'comment'    => ascp.empty? ? 'no ascp in the archive' : "#{ascp_version} #{commit}"
      }.compact
    end

    # @return [String] Content of the executable `ascp` of the archive, empty if there is none (AIX)
    def ascp_content(url)
      archive = StringIO.new
      archive.binmode
      Aspera::Rest::Client.new(base_url: url).call(operation: 'GET', save_to: archive)
      archive.rewind
      content = ''
      Aspera::Ascp::Installation.instance.extract_archive_files(url, archive) do |name, stream, _link, _executable|
        content = stream.read if stream && ASCP_FILE.match?(name)
      end
      content.b
    end
  end
end
