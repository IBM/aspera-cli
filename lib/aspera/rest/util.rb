# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'parameters'
require_relative '../log'
require_relative '../assert'
require_relative '../secret/hider'
require 'net/http'
require 'net/https'
require 'uri'
require 'base64'
require 'time'

module Aspera
  # HTTP REST client and helpers
  module Rest
    class << self
      # Build a Basic authentication header value
      # @param user [String] Username
      # @param pass [String] Password
      # @return [String] Basic auth token
      def basic_authorization(user, pass)
        credentials = Base64.strict_encode64("#{user}:#{pass}")
        # Hidden wherever it appears (logs, results)
        Secret::Hider.instance.add_secret_values(credentials)
        "Basic #{credentials}"
      end

      # Indicate that the given Hash query uses php style for array parameters
      # @param query [Hash] A key can have Array value and result will use PHP format: a[]=1&a[]=2
      # @return [Hash] The query parameters.
      def php_style(query)
        Aspera.assert_type(query, Hash) { 'query' }
        query[:x_array_php_style] = true
        query
      end

      # Build URI from URL and parameters and check it is `http` or `https`.
      # Check if php style is specified.
      # `nil` values in query result in key without value, e.g. `?a`, while empty string values result in `?a=`.
      # @param url   [String]            The URL without query.
      # @param query [Hash,Array,String] The query parameters.
      # @return [URI] The built URI.
      def build_uri(url, query)
        uri = URI.parse(url)
        Aspera.assert_values(uri.scheme, %w[http https]) { 'URI scheme' }
        return uri if query.nil? || query.respond_to?(:empty?) && query.empty?
        Log.dump(:query, query)
        uri.query =
          case query
          when String
            query
          when Hash
            URI.encode_www_form(h_to_query_array(query))
          when Array
            Aspera.assert(query.all? { |i| i.is_a?(Array) && i.length.eql?(2) }, 'Query must be array of arrays of 2 elements')
            URI.encode_www_form(query) # remove nil values
          else Aspera.error_unexpected_value(query.class) { 'query type' }
          end.gsub('%5B%5D=', '[]=')
        # [] is allowed in url parameters
        uri
      end

      # Support array for query parameter, there is no standard.
      # Either p=1&p=2 (default)
      # or p[]=1&p[]=2 (if `:x_array_php_style` is set to true in query)
      # @param query [Hash] HTTP query as hash
      # @return [Array<Array>] Array of [key, value] pairs suitable for URI.encode_www_form
      def h_to_query_array(query)
        Aspera.assert_type(query, Hash)
        suffix = query[:x_array_php_style] ? '[]' : nil
        query.each_with_object([]) do |(k, v), query_array|
          next if k.eql?(:x_array_php_style)
          case v
          when Array
            v.each do |e|
              query_array.push(["#{k}#{suffix}", e])
            end
          else
            query_array.push([k, v])
          end
        end
      end

      # Decode query string as Hash
      # if parameter is only once, then it's a scalar
      # if a parameter is several, then it's array
      # if parameter has [] then it's an array, and [] is removed
      # Support arrays in query string, e.g. PHP's way is p[]=1&p[]=2
      # @param query [String] query string as in URI.query
      # @return [Hash] decoded query
      def query_to_h(query)
        URI.decode_www_form(query).each_with_object({}) do |(key, value), h|
          if key.end_with?('[]')
            key = key[..-3]
            h[key] = [] unless h.key?(key)
          end
          if h.key?(key)
            h[key] = [h[key]] if !h[key].is_a?(Array)
            h[key].push(value)
          else
            h[key] = value
          end
        end
      end

      # Start a HTTP/S session, also used for web sockets
      # @param base_url [String]               Base url of HTTP/S session
      # @param session  [SessionSettings, nil] Settings of this session, in addition to the common ones (`Parameters#session_cb`)
      # @return [Net::HTTP] A started HTTP session
      def start_http_session(base_url, session: nil)
        uri = URI.parse(base_url)
        Aspera.assert_values(uri.scheme, %w[http https]) { 'URI scheme' }
        # Proxy: of environment variable `http_proxy`, or set by `session_cb` (option `http.proxy`)
        http_session = Net::HTTP.new(uri.host, uri.port)
        http_session.use_ssl = uri.scheme.eql?('https')
        # Retries are made by `Client#call`: `Net::HTTP` would send again each of them
        http_session.max_retries = 0
        # A body shorter than `Content-Length` is an error (`EOFError`), not a complete body
        http_session.ignore_eof = false
        # Set http options in callback, such as timeout and cert. verification
        Parameters.instance.session_cb&.call(http_session)
        session&.apply(http_session)
        # Manually start session for keep alive (if supported by server, else, session is closed every time)
        http_session.start
        return http_session
      end

      # get Net::HTTP underlying socket i/o
      # little hack, handy because HTTP debug, proxy, etc... will be available
      # used implement web sockets after `start_http_session`
      # @param http_session [Net::HTTP] the session object
      # @return [Net::BufferedIO] The underlying socket i/o
      def io_http_session(http_session)
        Aspera.assert_type(http_session, Net::HTTP)
        # Net::BufferedIO in net/protocol.rb
        result = http_session.instance_variable_get(:@socket)
        Aspera.assert(!result.nil?) { "no socket for #{http_session}" }
        return result
      end

      # Get certificate chain of remote server
      # @param url       [String]  URL of server
      # @param as_string [Boolean] `true` to return PEM string, `false` for certificate objects
      # @return [String, Array<OpenSSL::X509::Certificate>] Certificates of remote server
      def remote_certificate_chain(url, as_string: true)
        result = []
        # initiate a session to retrieve remote certificate
        http_session = Rest.start_http_session(url)
        begin
          # retrieve underlying openssl socket
          result = Rest.io_http_session(http_session).io.peer_cert_chain
        rescue
          result = http_session.peer_cert
        ensure
          http_session.finish
        end
        result = result.map(&:to_pem).join("\n") if as_string
        return result
      end

      # Parses an HTTP Content-Type header string into its media type and parameters
      # according to RFC 9110 and RFC 6838.
      # TODO: use gem: content_type
      #
      # @param header [String] The Content-Type header string, e.g., "application/json; charset=utf-8"
      # @return [Hash] A hash with :type and :parameters keys.
      #   Example:
      #     {
      #       type: "application/json",
      #       parameters: {
      #         charset: "utf-8",
      #         version: "1.0"
      #       }
      #     }
      def parse_header(header)
        parts = split_parameters(header).map(&:strip)
        media_type = parts.shift.to_s.downcase
        parameters = parts.filter_map do |param|
          key, value = param.split('=', 2)
          next unless key && value
          key = key.strip.downcase.to_sym
          value = value.strip
          value = value[1..-2].gsub(/\\(.)/, '\1') if value.length >= 2 && value.start_with?('"') && value.end_with?('"')
          [key, value]
        end.to_h
        {type: media_type, parameters: parameters}
      end

      # File name of a header `Content-Disposition` (RFC 6266): `filename*` (RFC 8187, e.g. `UTF-8''sign%C3%A9.pdf`) first, else `filename`.
      # A `filename` that is not valid UTF-8 is taken as ISO-8859-1 (e.g. Box sends `filename="sign\xE9.pdf"`): a name in UTF-8 in all cases.
      # @param header [String, nil] Value of the header
      # @return [String, nil] File name, in UTF-8, without folder; `nil` if none, or not usable (empty, `.`, `..`)
      def disposition_filename(header)
        return if header.nil?

        parameters = parse_header(header.dup.force_encoding(Encoding::BINARY))[:parameters]
        name = extended_value(parameters[:'filename*'])
        if name.nil? && parameters.key?(:filename)
          name = parameters[:filename].dup.force_encoding(Encoding::UTF_8)
          name = name.force_encoding(Encoding::ISO_8859_1).encode(Encoding::UTF_8) unless name.valid_encoding?
        end
        return if name.nil?

        # only the last part: a name given by the server must not choose the folder
        name = File.basename(name.tr('\\', '/'))
        return if name.empty? || %w[. ..].include?(name) || name.eql?('/')

        name
      end

      private

      # Split a header on `;`, except inside a quoted value (e.g. `filename="a;b.txt"`), in one pass (no regular expression: linear time)
      # @param header [String] Value of the header
      # @return [Array<String>] Parts, quotes and escapes kept
      def split_parameters(header)
        parts = []
        current = +''
        quoted = false
        escaped = false
        header.each_char do |char|
          if escaped
            escaped = false
          elsif quoted && char.eql?('\\')
            escaped = true
          elsif char.eql?('"')
            quoted = !quoted
          elsif !quoted && char.eql?(';')
            parts.push(current)
            current = +''
            next
          end
          current << char
        end
        parts.push(current)
      end

      # @param value [String, nil] Extended value of RFC 8187: `<CHARSET>'<LANGUAGE>'<PERCENT_ENCODED>`
      # @return [String, nil] Decoded value in UTF-8, `nil` if absent or not valid
      def extended_value(value)
        return if value.nil?

        match = value.match(/\A([!#$%&+^`{}~\w-]+)'[^']*'(.*)\z/)
        return if match.nil?

        decoded = match[2].gsub(/%(\h\h)/) { ::Regexp.last_match(1).hex.chr }.force_encoding(match[1])
        decoded.encode(Encoding::UTF_8)
      rescue ArgumentError, EncodingError
        Log.log.debug { "Content-Disposition: filename* not decoded: #{value}" }
        nil
      end

      public

      # Delay asked by the server before a new request: header `Retry-After` (e.g. HTTP 429, 503), seconds or HTTP date
      # @param response [Net::HTTPResponse, nil] Response
      # @return [Numeric, nil] Seconds to wait (`0` for a past date), `nil` if no header, or not valid
      def retry_after(response)
        value = response&.[]('Retry-After')&.strip
        return if value.nil?
        return value.to_i if value.match?(/\A\d+\z/)
        [Time.httpdate(value) - Time.now, 0].max
      rescue ArgumentError
        Log.log.debug { "Retry-After: not a delay: #{value}" }
        nil
      end
    end
  end
end
