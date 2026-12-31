# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'
require_relative 'log'
require_relative 'rest'
require_relative 'temp_file_manager'
require 'uri'
require 'base64'

module Aspera
  # Read content from a URI; supported schemes: file:, http:, https:, data:
  #
  # == file: URL convention
  # Two equivalent forms are accepted:
  #
  #   file:///relative/path    -> relative path "relative/path"
  #   file:////absolute/path   -> absolute path "/absolute/path"
  #   file:///~/path           -> path in the home folder
  #
  # A shorter form is also accepted (no authority component):
  #
  #   file:relative/path       -> relative path "relative/path"
  #   file:/absolute/path      -> absolute path "/absolute/path"
  #
  # The short form is consistent with RFC 8089 (file:///<path> = absolute,
  # file:<path> = relative).  Both forms are handled identically by this module.
  # The canonical form built by {file_url} uses the `file:///` prefix.
  module UriReader
    SCHEME_FILE = 'file'
    SCHEME_FILE_PFX1 = "#{SCHEME_FILE}:".freeze
    # Canonical prefix for file: URLs (no host, three slashes).
    # What follows is the literal path: relative or absolute (starting with a second slash).
    SCHEME_FILE_PFX2 = "#{SCHEME_FILE_PFX1}///".freeze
    # Timeout in seconds when another URL remains to be tried
    FAIL_FAST_TIMEOUT = 10
    # Absolute path of Windows with a drive letter (`D:/folder/file`, `D:\folder\file`): not a URI with scheme `d`
    DRIVE_PATH = %r{\A[A-Za-z]:[\\/]}
    # Start of a path in the home folder of the user
    HOME_PREFIX = '~/'
    private_constant :SCHEME_FILE, :SCHEME_FILE_PFX1, :SCHEME_FILE_PFX2, :FAIL_FAST_TIMEOUT, :DRIVE_PATH, :HOME_PREFIX
    class << self
      # @return [Boolean] true if `url` uses the file: scheme recognized by this module
      def file?(url)
        url.start_with?(SCHEME_FILE_PFX1)
      end

      # Build a file: URL from `path`.
      # A relative path yields `file:///path`; an absolute path yields `file:////path`.
      # @param path [String] relative or absolute file-system path
      # @return [String] corresponding file: URL
      def file_url(path)
        return "#{SCHEME_FILE_PFX2}#{path}"
      end

      # Extract the file-system path from a file: URL.
      # Accepts both the canonical `file:///` form and the short `file:` form.
      # Returns the literal path (relative or absolute) without working-directory expansion, except `~/` at its start: the home folder.
      # @param url [String] a file: URL (canonical or short form)
      # @return [String] the path encoded in the URL
      def file_path(url)
        Aspera.assert(file?(url), type: ParameterError) { "use format: #{file_url('<path>')}" }
        # Strip canonical prefix "file:///" first (covers relative and absolute canonical forms).
        # If absent, strip only the short "file:" prefix.
        expand_home(url.delete_prefix(url.start_with?(SCHEME_FILE_PFX2) ? SCHEME_FILE_PFX2 : SCHEME_FILE_PFX1))
      end

      # @param path [String] Path
      # @return [String] The path, with `~/` at its start replaced by the home folder of the user
      def expand_home(path) = path.start_with?(HOME_PREFIX) ? File.join(Dir.home, path.delete_prefix(HOME_PREFIX)) : path

      # Local file read by {read} for this URI: `file:` URL or bare path (also a Windows path with a drive letter, on any OS).
      # Callers that get the URI from the user shall check this path against the security level (`Cli::Security#readable_path`) before {read}.
      # @param uri_to_read [String] URI to read
      # @return [String, nil] path of the local file, or nil if the URI is not a local file (http, https, data)
      def local_path(uri_to_read)
        return file_path(uri_to_read) if file?(uri_to_read)
        # URI.parse gives scheme `d` to `D:/folder`, and refuses `D:\folder`
        return uri_to_read if DRIVE_PATH.match?(uri_to_read)
        uri = URI.parse(uri_to_read)
        return unless uri.scheme.nil?
        local_file_path = uri.path
        Aspera.assert(!local_file_path.nil?, type: ParameterError) { 'URL shall have a path, check syntax' }
        local_file_path = File.expand_path(local_file_path.delete_prefix('/')) if %r{\A/(~|\.|\.\.)/}.match?(local_file_path)
        return local_file_path
      end

      # Read content from a URI and return it as a String.
      # Supported schemes: `http`, `https`, `data`, `file`, and bare paths (no scheme).
      # For file: URLs the path is extracted via {file_path} to respect the module convention
      # (see module-level documentation).  Ruby's URI parser is not used for file: URLs because
      # it interprets the three-slash prefix differently (it always produces an absolute path).
      # Bare paths (no scheme) are passed to File.read directly; leading `/~/`, `/./`, `/../`
      # are expanded via `File.expand_path` after stripping the synthetic leading slash added by
      # URI.
      # Security: no check of the security level here (library): a URI given by the client of `ascli` can read any local file.
      # Callers check {local_path} first (`Cli::Security#readable_path`), or the extended value `@uri:` is refused (level `low` only).
      # @param uri_to_read [String] URI to read
      # @param headers [Hash{String => String}] Additional HTTP request headers (schemes `http` and `https` only)
      # @return [String] content
      def read(uri_to_read, headers: {})
        # Handle file: URLs directly to honour the file:///relative vs file:////absolute convention.
        local_file_path = local_path(uri_to_read)
        return File.read(local_file_path) unless local_file_path.nil?
        uri = URI.parse(uri_to_read)
        case uri.scheme
        when 'http', 'https'
          return Rest::Client.new(base_url: uri_to_read, redirect_max: 5).read(nil, headers: {'Accept' => '*/*'}.merge(headers))
        when 'data'
          metadata, encoded_data = uri.opaque.split(',', 2)
          if metadata.end_with?(';base64')
            Base64.decode64(encoded_data)
          else
            URI.decode_www_form_component(encoded_data)
          end
        else Aspera.error_unexpected_value(uri.scheme) { "scheme for [#{uri_to_read}]" }
        end
      end

      # Read URL with a short timeout and no retry (temporarily changes global HTTP parameters)
      # @param url [String] URL to read
      # @param read_options [Hash] Options of {read} (e.g. `headers`)
      # @return [String] content
      def read_fail_fast(url, **read_options)
        parameters = Rest::Parameters.instance
        session_cb = parameters.session_cb
        retry_max = parameters.retry_max
        parameters.retry_max = 0
        parameters.session_cb = lambda do |http_session|
          session_cb&.call(http_session)
          http_session.open_timeout = [http_session.open_timeout, FAIL_FAST_TIMEOUT].compact.min
          http_session.read_timeout = [http_session.read_timeout, FAIL_FAST_TIMEOUT].compact.min
        end
        read(url, **read_options)
      ensure
        parameters.session_cb = session_cb
        parameters.retry_max = retry_max
      end

      # Read the first URL that provides valid content.
      # All but the last URL are read with a short timeout and no retry, so that fallback is quick.
      # On failure of a URL (read error, or validation error), a warning is logged and the next URL is tried.
      # The failure of the last URL is raised.
      # @param urls [Array<String>] URLs, in order of preference
      # @param what [String] description of the content, for messages
      # @param read_options [Hash] Options of {read} (e.g. `headers`)
      # @yield [content] Optional: validates and converts content, shall raise on invalid content
      # @yieldparam content [String] content read
      # @yieldreturn [Object] value returned by this method
      # @return [Object] result of block if given, else content
      def read_first(urls, what: 'content', **read_options)
        Aspera.assert(!urls.empty?) { "no URL for #{what}" }
        urls.each_with_index do |url, index|
          last = index.eql?(urls.length - 1)
          Log.log.debug { "Retrieving #{what} from #{url}" }
          begin
            content = last ? read(url, **read_options) : read_fail_fast(url, **read_options)
            return block_given? ? yield(content) : content
          rescue StandardError => e
            raise if last
            Log.log.warn { "Failed to retrieve #{what} from #{url}: #{e.message}, trying next" }
          end
        end
      end

      # Return the local file-system path for the content at `url`, downloading to a temp file if needed.
      # For file: URLs the path is extracted directly (no download).
      # For data: and http(s): URLs the content is written to a temporary file and its path is returned.
      # @return [String] local path to a file containing the URL content
      def read_as_file(url)
        if url.start_with?(SCHEME_FILE_PFX1)
          # file: scheme: extract the literal path encoded in the URL (relative or absolute).
          return file_path(url)
        elsif url.start_with?('data:')
          # download to temp file
          # auto-delete on exit
          temp_file = TempFileManager.instance.new_file_path_global('uri_reader')
          File.write(temp_file, read(url), binmode: true)
          return temp_file
        else
          # download to temp file
          # auto-delete on exit
          temp_file = TempFileManager.instance.new_file_path_global(suffix: File.basename(url))
          # An open file: with a path, the name of header `Content-Disposition` would be used, not this one
          File.open(temp_file, 'wb') { |io| Aspera::Rest::Client.new(base_url: url, redirect_max: 3).call(operation: 'GET', save_to: io) }
          return temp_file
        end
      end
    end
  end
end
