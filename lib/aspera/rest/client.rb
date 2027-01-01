# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../mime'
require_relative 'parameters'
require_relative 'pacer'
require_relative 'session_settings'
require_relative 'util'
require_relative 'call_error'
require_relative 'expect_continue'
require_relative 'network_error'
require_relative 'error_analyzer'
require_relative 'list'
require_relative '../log'
require_relative '../assert'
require_relative '../oauth/client/factory'
require_relative '../timer_limiter'
require_relative '../rainbow'
require 'net/http'
require 'net/https'
require 'json'
require 'securerandom'
require 'fileutils'
require 'pathname'
require 'uri'
using Rainbow

# Cancel method for HTTP
class Net::HTTP::Cancel < Net::HTTPRequest # rubocop:disable Style/ClassAndModuleChildren
  # HTTP method name
  METHOD = 'CANCEL'
  # No request body
  REQUEST_HAS_BODY  = false
  # No response body
  RESPONSE_HAS_BODY = false
end

module Aspera
  module Rest
    # Make HTTP calls, equivalent to rest-client
    # rest call errors are raised as exception CallError
    # and error are analyzed in ErrorAnalyzer
    class Client
      private

      # Create and start keep alive connection on demand
      # @return [Net::HTTP] Started HTTP session
      def http_session = @http_session ||= Rest.start_http_session(@base_url, session: @session_settings)

      # @return [Integer] Times that a request is sent again on error: setting of this client, else the common one
      def retry_max = @session_settings&.retry_max || Parameters.instance.retry_max

      public

      # All original constructor parameters
      attr_reader :auth_params

      # The root URL for the API
      attr_reader :base_url

      # Base common headers of API
      attr_reader :headers

      # Paging protocol of the lists of the API, used by `read_list`
      # @return [Paging::Page, Paging::Offset, nil] `nil`: a list is read with one request
      attr_reader :paging

      # Parameters to create a copy of this object, e.g. `Rest::Client.new(**api.params)`
      # @return [Hash] Creation parameters (copy)
      def params
        return {
          base_url:       @base_url,           # String
          auth:           @auth_params.dup,    # Hash
          not_auth_codes: @not_auth_codes.dup, # Array
          redirect_max:   @redirect_max,       # Integer
          headers:        @headers.dup,        # Hash
          errors:         @errors,             # Array (frozen)
          pace:           @pace,               # Numeric, nil
          paging:         @paging,             # Paging::Position, nil
          session:        @session_settings,   # SessionSettings, nil
          max_retry_delay: @max_retry_delay    # Numeric, nil
        }
      end

      # Create a REST object for API calls
      # An object is used by one thread at a time: its HTTP session is kept open between calls.
      # The parameters of the HTTP session (e.g. validation of certificates) are those of `session`, else common to all clients: see Parameters
      # @param base_url [String] base URL of REST API
      # @param auth [Hash] authentication parameters:
      #     :type (:none, :basic, :url, :oauth2)
      #     :username   [:basic]
      #     :password   [:basic]
      #     :url_query  [:url]    a hash
      #     :*          [:oauth2] see OAuth::Factory class
      # @param not_auth_codes [Array]   codes that trigger a refresh/regeneration of bearer token
      # @param redirect_max   [Integer] max redirection allowed
      # @param headers        [Hash]    default headers to include in all calls
      # @param errors         [Array<String>] Names of the error handlers of the product of the API (`ErrorAnalyzer#add_handler`), tried before the generic ones
      # @param pace           [Numeric, nil] Minimum seconds between the starts of two requests to the host of `base_url`, by all clients
      #   with a pace (see `Pacer`), e.g. for a site used with the session of a user; `nil`: no wait
      # @param paging         [Paging::Page, Paging::Offset, nil] Paging protocol of the lists of the API, see `read_list`; `nil`: none
      # @param session        [Hash, SessionSettings, nil] Settings of the HTTP sessions of this client (and of its login): `tls`, `proxy`, `retry_max` and timeouts, e.g.
      #   `{tls: {trusted_certs: ['DEF', '/path/ca.pem']}, read_timeout: 30}`, see `SessionSettings#initialize`; `nil`: common settings only
      # @param max_retry_delay [Numeric, nil] Longest delay in seconds asked by a server (header `Retry-After`) that this client (and its login) waits before
      #   it sends a request again: beyond, the error is given at once; `nil`: no limit but the common one (`Parameters#retry_delay_cb`)
      # @api public
      def initialize(
        base_url:,
        auth: {type: :none},
        not_auth_codes: ['401'],
        redirect_max: 0,
        headers: {},
        errors: [],
        pace: nil,
        paging: nil,
        session: nil,
        max_retry_delay: nil
      )
        Aspera.assert_type(base_url, String)
        # base url with no trailing slashes (note: string may be frozen)
        @base_url = base_url.chomp('/')
        # remove trailing port if it is 443 and scheme is https
        @base_url = @base_url.gsub(/:443$/, '') if @base_url.start_with?('https://')
        @base_url = @base_url.gsub(/:80$/, '') if @base_url.start_with?('http://')
        Log.log.debug { "Client.new(#{@base_url})" }
        # default is no auth
        @auth_params = auth
        Aspera.assert_type(@auth_params, Hash)
        Aspera.assert(@auth_params.key?(:type), 'no auth type defined')
        @not_auth_codes = not_auth_codes
        Aspera.assert_type(@not_auth_codes, Array)
        # persistent session
        @http_session = nil
        @session_settings = SessionSettings.create(session, url: @base_url)
        @redirect_max = redirect_max
        Aspera.assert_type(@redirect_max, Integer)
        @headers = headers.clone
        Aspera.assert_type(@headers, Hash)
        @headers['User-Agent'] ||= Parameters.instance.user_agent
        @errors = errors.dup.freeze
        ErrorAnalyzer.instance.assert_handlers(@errors)
        Aspera.assert(pace.nil? || (pace.is_a?(Numeric) && !pace.negative?)) { "pace: expecting seconds >= 0, but have #{pace.inspect}" }
        @pace = pace
        # Host of the requests, for the pace
        @pace_host = URI.parse(@base_url).host unless @pace.nil?
        @paging = paging
        Aspera.assert(max_retry_delay.nil? || (max_retry_delay.is_a?(Numeric) && !max_retry_delay.negative?)) { "max_retry_delay: expecting seconds >= 0, but have #{max_retry_delay.inspect}" }
        @max_retry_delay = max_retry_delay
        # OAuth object (created on demand)
        @oauth = nil
      end

      # OAuth object used for authorization, when auth type is `:oauth2`
      # @return [OAuth::Base] the OAuth object (create, or cached if already created)
      # @api public
      def oauth
        if @oauth.nil?
          Aspera.assert(@auth_params[:type].eql?(:oauth2), 'no OAuth defined')
          oauth_parameters = @auth_params.reject { |k, _v| k.eql?(:type) }
          # Same settings for the login: the certificate of a login server on another host is validated
          oauth_parameters[:session] = @session_settings unless @session_settings.nil? || oauth_parameters.key?(:session)
          oauth_parameters[:max_retry_delay] = @max_retry_delay unless @max_retry_delay.nil? || oauth_parameters.key?(:max_retry_delay)
          Log.dump(:oauth_parameters, oauth_parameters)
          @oauth = OAuth::Factory.instance.create(**oauth_parameters)
        end
        return @oauth
      end

      # HTTP/S REST call
      # @param operation    [String] HTTP operation (GET, POST, PUT, DELETE)
      # @param subpath      [String] subpath of REST API
      # @param query        [Hash{String,Symbol => Object}] URL parameters
      # @param content_type [String, nil] Type of body parameters (one of MIME_*) and serialization, `nil` for a raw body (type in `headers`)
      # @param body         [Hash, Array, String, IO, nil] Body parameters (see `build_request`)
      # @param headers      [Hash{String => String}] Additional headers (override Content-Type)
      # @param save_to      [String, Pathname, IO, nil] File path or IO object to save response body; progress bar is used when set
      # @param exception    [Boolean] Whether to raise an exception on HTTP error
      # @param ret          [Symbol] One of :data, :resp, :both - controls return value
      # @param json_opts    [Hash] Options of `JSON.parse` for a JSON response, e.g. `{allow_duplicate_key: true}`
      # @param errors       [Array<String>] Names of error handlers for this call, tried before those of the client, e.g. of a protocol over HTTP (JSON-RPC)
      # @return [Array(Hash, Net::HTTPResponse)] When `ret` is :both
      # @return [Net::HTTPResponse] When `ret` is :resp
      # @return [Hash] When `ret` is :data
      # @raise [CallError] on error if `exception` is true. Also if data is asked and the content, announced as JSON, is not JSON: its `data` is the content
      # @api public
      def call(
        operation:,
        subpath: nil,
        query: nil,
        content_type: nil,
        body: nil,
        headers: nil,
        save_to: nil,
        exception: true,
        ret: :data,
        json_opts: {},
        errors: []
      )
        ErrorAnalyzer.instance.assert_handlers(errors)
        subpath = subpath.to_s if subpath.is_a?(Symbol)
        subpath = '' if subpath.nil?
        # File path (String or Pathname) or stream (responds to `write`)
        # Pathname also responds to `write` (overwrites file), so it must not be taken as a stream
        save_to = save_to.to_s if save_to.is_a?(Pathname)
        Aspera.assert(save_to.nil? || save_to.is_a?(String) || save_to.respond_to?(:write)) { "save_to: unsupported type #{save_to.class}" }
        Log.log.debug { "call #{operation} [#{subpath}]".red.bold.bg(:green) }
        Log.dump(:body, body, level: :trace1)
        Log.dump(:query, query, level: :trace1)
        Log.dump(:headers, headers, level: :trace1)
        Aspera.assert_type(subpath, String)
        # We must have a way to check return code
        Aspera.assert(exception || !ret.eql?(:data), 'ret: :data requires exception handler')
        req_headers, req_query = prepare_call(headers, query)
        Parameters.instance.egress_cb&.call(
          url: @base_url, auth: @auth_params.slice(:username, :password, :url_query), path: subpath, headers: req_headers, query: req_query, body: body
        )
        # Streams of the body are sent again from the same position on retry
        streams = body_streams(body, content_type)
        stream_positions = positions_of(streams)
        # A stream given as `save_to` is written again from the same position on retry (e.g. a network error in the middle of the body): not appended.
        # Not for a stream without position (e.g. a pipe)
        save_start =
          begin
            save_to.pos if %i[write pos seek truncate].all? { |method| save_to.respond_to?(method) }
          rescue IOError, SystemCallError
            nil
          end
        result_http = nil
        result_data = nil
        # number of tries on error (first call included)
        error_tries = 1 + retry_max
        # OAuth token is renewed only once, independently of error retries
        token_renewed = false
        # start a block to be able to retry the actual HTTP request in case of OAuth token expiration
        begin
          Log.log.debug("send request (redirects=#{@redirect_max})")
          stream_positions.each { |stream, position| stream.seek(position) }
          unless save_start.nil?
            save_to.truncate(save_start)
            save_to.seek(save_start)
          end
          req = build_request(operation, subpath, req_query, content_type, body, req_headers)
          result_mime = nil
          file_saved = false
          Pacer.instance.wait(@pace_host, @pace) unless @pace.nil?
          # make http request (pipelined)
          send_request(req, resend: streams.empty?) do |response|
            result_http = response
            result_mime = Rest.parse_header(result_http['Content-Type'] || Mime::TEXT)[:type]
            Log.log.debug { "response: code=#{result_http.code}, mime=#{result_mime}, content-type=#{response['Content-Type']}" }
            # JSON data needs to be parsed, in case it contains an error code
            file_saved = save_response(response, result_mime, save_to)
          end
          Log.log.debug { "result: code=#{result_http.code} mime=#{result_mime}" }
          # sometimes there is a UTF8 char (e.g. (c) )
          # TODO : related to mime type encoding ?
          # result_http.body.force_encoding('UTF-8') if result_http.body.is_a?(String)
          # Log.log.debug{"result: body=#{result_http.body}"}
          result_data, invalid_json = parse_or_body(result_http, mime_type: result_mime, json_opts: json_opts)
          # First the HTTP error, e.g. the page of a proxy announced as JSON
          ErrorAnalyzer.instance.raise_on_error(req, result_data, result_http, handlers: errors + @errors)
          # Not for a file to save, e.g. JSON lines: type JSON comes from its extension
          ErrorAnalyzer.instance.raise_invalid_json(req, result_data, result_http) if invalid_json && save_to.nil? && !ret.eql?(:resp)
          unless file_saved || save_to.nil?
            raise 'save_to: IO object requires a streaming response' if save_to.respond_to?(:write)
            FileUtils.mkdir_p(File.dirname(save_to))
            File.write(save_to, result_http.body, binmode: true)
          end
        rescue *NETWORK_ERRORS => e
          raise unless retry_error?(e, operation) && (error_tries -= 1).positive?
          Log.log.warn { "#{e.class}: #{e.message}: retrying" }
          retry_sleep
          retry
        rescue CallError => e
          # not authorized: OAuth token expired
          if !token_renewed && @not_auth_codes.include?(result_http.code.to_s) && @auth_params[:type].eql?(:oauth2)
            token_renewed = true
            begin
              req_headers['Authorization'] = oauth.renewed_authorization
              Log.log.debug('using new token')
              retry
            rescue StandardError => e_renew
              # The reason why no token could be obtained is more useful than the original error
              raise e_renew if exception
              # No exception requested: the result is the original response
              Log.log.error { "Token renewal failed: #{e_renew.message}" }
            end
          end
          # The server, or a proxy, does not know header `Expect`
          retry if result_http.is_a?(Net::HTTPExpectationFailed) && req_headers.delete(ExpectContinue::HEADER)
          if retry_error?(e, operation) && retry_delay_allowed?(e.response) && (error_tries -= 1).positive?
            retry_sleep(e.response)
            retry
          end
          # redirect ? (any code beginning with 3)
          if e.response.is_a?(Net::HTTPRedirection) && @redirect_max.positive?
            stream_positions.each { |stream, position| stream.seek(position) }
            return redirect_call(
              req.uri,
              e.response['Location'],
              operation:    operation,
              body:         body,
              content_type: content_type,
              save_to:      save_to,
              exception:    exception,
              headers:      headers,
              ret:          ret,
              json_opts:    json_opts,
              errors:       errors
            )
          end
          # raise exception if could not retry and not return error in result
          raise e if exception
        end
        Log.log.debug { "result=http:#{result_http}, data:#{result_data.class}" }
        return case ret
               when :data then result_data
               when :resp then result_http
               when :both then [result_data, result_http]
               else Aspera.error_unexpected_value(ret) { 'Type of result for REST' }
               end
      end

      private

      # Send a request.
      # It is sent again, once, if the connection is lost before the answer (e.g. closed by the server while it was kept alive) and if a second one has no other effect:
      # independent of the retries of Parameters, which are for a server that does not answer, or with an error.
      # @param req    [Net::HTTPRequest] Request
      # @param resend [Boolean]          `false`: not sent again, its body has a stream, already read
      # @yieldparam response [Net::HTTPResponse] Response, body not read yet
      # @return [void]
      def send_request(req, resend: true)
        resent = answered = false
        begin
          http_session.continue_timeout = ExpectContinue::TIMEOUT if req.is_a?(ExpectContinue)
          http_session.request(req) do |response|
            answered = true
            yield(response)
          end
        rescue *LOST_CONNECTION_ERRORS => e
          raise if !resend || resent || answered || !IDEMPOTENT_METHODS.include?(req.method)
          Log.log.debug { "connection lost: #{e.class}: #{e.message}: sent again" }
          resent = true
          retry
        end
      end

      # @param body         [Object]      Body of request, see `build_request`
      # @param content_type [String, nil] Its type
      # @return [Array<IO>] Streams in the body: the body itself, or parts of a form
      def body_streams(body, content_type)
        values =
          case content_type
          when nil then [body]
          when Mime::MULTIPART then body.to_a.map { |part| part[1] }
          else []
          end
        values.select { |value| value.respond_to?(:read) }
      end

      # @param streams [Array<IO>] Streams
      # @return [Array<Array(IO, Integer)>] Streams that can be read again, with their current position: not e.g. a pipe
      def positions_of(streams)
        streams.filter_map do |stream|
          [stream, stream.pos] if stream.respond_to?(:pos) && stream.respond_to?(:seek)
        rescue SystemCallError
          nil
        end
      end

      # Decide if an error is retried, according to Parameters
      # @param error     [Exception] Network error or CallError
      # @param operation [String]    HTTP operation of the request (GET, POST, ...)
      # @return [Boolean] `true` if the request shall be retried
      def retry_error?(error, operation)
        settings = Parameters.instance
        unless error.is_a?(CallError)
          # the request was not sent
          return settings.retry_on_timeout.is_a?(Array) if error.is_a?(Net::OpenTimeout)
          # no response: retried for the HTTP methods given (the server may have processed the request, e.g. created a resource)
          return true if error.is_a?(Net::ReadTimeout) && settings.retry_on_timeout.is_a?(Array) && settings.retry_on_timeout.include?(operation)
          # the result is unknown
          return settings.retry_on_error
        end
        response = error.response
        # a redirect is followed, not retried
        return false if response.is_a?(Net::HTTPRedirection)
        # AoC have some timeout , like Connect to platform.bss.asperasoft.com:443 ...
        (settings.retry_on_timeout && response.body&.include?('failed: connect timed out')) ||
          # AoC sometimes not available
          (settings.retry_on_unavailable && UNAVAILABLE_CODES.include?(response.code.to_s)) ||
          # the server limits the rate of requests
          (settings.retry_on_rate_limit && RATE_LIMIT_CODES.include?(response.code.to_s)) ||
          # possibility to retry anything if it fails
          settings.retry_on_error
      end

      # @param response [Net::HTTPResponse] Response of the request to retry
      # @return [Boolean] `false` if the application does not wait for the delay asked by the server (header `Retry-After`)
      def retry_delay_allowed?(response)
        delay = Rest.retry_after(response)
        return true if delay.nil?
        return true if (@max_retry_delay.nil? || delay <= @max_retry_delay) && (Parameters.instance.retry_delay_cb.nil? || Parameters.instance.retry_delay_cb.call(delay))
        Log.log.warn { "HTTP #{response.code}: not retried, the server asks to wait #{delay.ceil}s (Retry-After)" }
        false
      end

      # Wait before retry: as told by the server (header `Retry-After`), else according to Parameters
      # @param response [Net::HTTPResponse, nil] Response of the request to retry, `nil` for a network error
      # @return [void]
      def retry_sleep(response = nil)
        delay = Rest.retry_after(response)
        if delay.nil?
          delay = Parameters.instance.retry_sleep
        else
          Log.log.warn { "HTTP #{response.code}: retry in #{delay.ceil}s (Retry-After)" }
        end
        sleep(delay) if delay.positive?
      end

      # Forward the call to the location of a redirect response.
      # Same server: same API parameters (auth, headers). Other server: credentials are not forwarded.
      # @param request_uri [URI]       URI of the redirected request
      # @param location    [String]    Header `Location` of redirect response (absolute or relative)
      # @param headers     [Hash, nil] Headers of the call
      # @param call_args   [Hash]      Other arguments of `call`
      # @return [Object] Result of `call` on new location
      def redirect_call(request_uri, location, headers:, **call_args)
        Aspera.assert(!location.nil?) { 'redirect response without Location' }
        new_uri = URI.join(request_uri.to_s, location)
        # query of `Location` is used as call query, so that auth query is added
        query = new_uri.query
        new_uri.query = nil
        new_uri.fragment = nil
        new_url = new_uri.to_s
        Log.log.debug { "redirect to #{new_url}" }
        rest_params = params.merge(base_url: new_url, redirect_max: @redirect_max - 1)
        unless [new_uri.scheme, new_uri.host, new_uri.port].eql?([request_uri.scheme, request_uri.host, request_uri.port])
          Log.log.debug { "redirect to other server: #{new_uri.host}, credentials not forwarded" }
          rest_params[:auth] = {type: :none}
          rest_params[:headers] = headers_for_other_server(@headers)
          headers = headers_for_other_server(headers) unless headers.nil?
        end
        Client.new(**rest_params).call(subpath: new_url.end_with?('/') ? '/' : nil, query: query, headers: headers, **call_args)
      end

      # Any other header can be a credential: its name does not always tell it (e.g. `X-Api-Key`, `Apikey`, `X-Vault-Token`)
      # @param headers [Hash] HTTP headers
      # @return [Hash] Headers that describe the request, with nothing for the first server only
      def headers_for_other_server(headers) = headers.select { |k, _| FORWARDED_HEADERS.match?(k.to_s) }

      # Add base headers and authentication to call parameters
      # @param headers [Hash, nil]              Headers of call
      # @param query   [Hash, String, Array, nil] Query of call
      # @return [Array(Hash, Object)] Headers and query for the request
      def prepare_call(headers, query)
        headers = @headers.merge(headers || {})
        case @auth_params[:type]
        when :none
          # no auth
        when :basic
          Log.log.debug('using Basic auth')
          # done in build_req
        when :oauth2
          headers['Authorization'] = oauth.authorization unless headers.key?('Authorization')
        when :url
          query =
            case query
            when nil then @auth_params[:url_query].dup
            when Hash then query.merge(@auth_params[:url_query])
            when String then [query, URI.encode_www_form(@auth_params[:url_query])].join('&')
            when Array then query + Rest.h_to_query_array(@auth_params[:url_query])
            else Aspera.error_unexpected_value(query.class) { 'query type with url auth' }
            end
        else Aspera.error_unexpected_value(@auth_params[:type])
        end
        [headers, query]
      end

      # Build HTTP request, including body and basic authentication
      # @param operation    [String]                  HTTP operation (GET, POST, ...)
      # @param subpath      [String]                  Subpath of REST API
      # @param query        [Hash, String, Array, nil] Query of request
      # @param content_type [String, nil]             One of Mime::JSON, Mime::WWW, Mime::TEXT, Mime::MULTIPART, or `nil` for a raw body
      # @param body         [Hash, Array, String, IO, nil] Body of request, serialized according to `content_type`
      #   For Mime::MULTIPART: Hash `name => value`, or Array of `[name, value, opts]` with opts `filename`, `content_type` for a file part,
      #   whose value is a String or an IO, read from its current position, e.g. a large file not loaded in memory
      #   For `nil`: no body, or raw body sent as is, `Content-Type` given in `headers`: String (e.g. binary),
      #   or IO (responds to `read`) streamed from its current position, e.g. a large file not loaded in memory
      # @param headers      [Hash]                    Headers of request
      # @return [Net::HTTPRequest] The request
      def build_request(operation, subpath, query, content_type, body, headers)
        # TODO: shall we percent encode subpath (spaces) test with access key delete with space in id
        # URI.escape()
        separator = ['', '/'].include?(subpath) ? '' : '/'
        uri = Rest.build_uri("#{@base_url}#{separator}#{subpath}", query)
        Log.log.debug { "URI=#{uri}" }
        begin
          # instantiate request object based on string name
          req = Net::HTTP.const_get(operation.capitalize).new(uri)
        rescue NameError
          raise "unsupported operation : #{operation}"
        end
        case content_type
        when nil
          case body
          when nil # no body
          when String then req.body = body
          else
            Aspera.assert(body.respond_to?(:read)) { "raw body: String or IO expected, not #{body.class}" }
            req.body_stream = body
            # Net::HTTP needs a length or chunked encoding: length of the rest of the stream, if known
            if body.respond_to?(:size) && body.respond_to?(:pos)
              req['Content-Length'] = (body.size - body.pos).to_s
            else
              req['Transfer-Encoding'] = 'chunked'
            end
          end
        when Mime::JSON
          req.body = JSON.generate(body) # , ascii_only: true
          req['Content-Type'] = Mime::JSON
        when Mime::WWW
          req.body = URI.encode_www_form(body)
          req['Content-Type'] = Mime::WWW
        when Mime::TEXT
          req.body = body
          req['Content-Type'] = Mime::TEXT
        when Mime::MULTIPART
          # values are kept in the request: re-sent on retry
          req.set_form(body.to_a, Mime::MULTIPART)
        else Aspera.error_unexpected_value(content_type) { 'body type' }
        end
        # set headers
        headers.each do |key, value|
          req[key] = value
        end
        req.extend(ExpectContinue) if req[ExpectContinue::HEADER]
        # :type = :basic
        req.basic_auth(@auth_params[:username], @auth_params[:password]) if @auth_params[:type].eql?(:basic)
        Log.dump(:req_body, req.body, level: :trace1)
        req
      end

      # Save response body to file or stream, if successful and not JSON (streamed download with progress)
      # @param response    [Net::HTTPResponse]   Response, body not read yet
      # @param result_mime [String]              Media type of response
      # @param save_to     [String, IO, nil]     File path or IO object
      # @return [Boolean] `true` if body was saved
      def save_response(response, result_mime, save_to)
        return false unless !save_to.nil? && response.code.to_s.start_with?('2') && !Mime.json?(result_mime)

        total_size = response['Content-Length']&.to_i
        Log.log.debug('before write file')
        target_file = save_to
        # override user's path to path in header (only for file path, not for stream)
        if target_file.is_a?(String)
          # name in UTF-8, without folder (a header set by the server must not choose the folder)
          safe_filename = Rest.disposition_filename(response['Content-Disposition'])
          target_file = File.join(File.dirname(target_file), safe_filename) unless safe_filename.nil?
        end
        Log.log.debug { "saving to: #{target_file}" }
        written_size = 0
        session_id = SecureRandom.uuid.freeze
        progress = Parameters.instance.progress_bar
        progress&.event(:session_start, session_id: session_id)
        progress&.event(:session_size, session_id: session_id, info: total_size) if total_size
        limiter = TimerLimiter.new(0.5)
        success = false
        begin
          if target_file.respond_to?(:write)
            # IO object: stream directly into it
            response.read_body do |fragment|
              target_file.write(fragment)
              written_size += fragment.length
              progress&.event(:transfer, session_id: session_id, info: written_size) if limiter.trigger?
            end
          else
            # file path: download to partial name first, then rename atomically
            target_file_tmp = "#{target_file}#{Parameters.instance.download_partial_suffix}"
            FileUtils.mkdir_p(File.dirname(target_file_tmp))
            File.open(target_file_tmp, 'wb') do |file|
              response.read_body do |fragment|
                file.write(fragment)
                written_size += fragment.length
                progress&.event(:transfer, session_id: session_id, info: written_size) if limiter.trigger?
              end
            end
            File.rename(target_file_tmp, target_file)
          end
          success = true
        ensure
          # Last progress may have been skipped by limiter
          progress&.event(:transfer, session_id: session_id, info: written_size)
          progress&.event(:session_end, session_id: session_id)
          progress&.event(:end, info: success)
        end
        true
      end

      # @param http_res [Net::HTTPResponse] Response
      # @param options  [Hash]              Parameters of `parse_response`
      # @return [Array(Object, Boolean)] Data, or body if it is not JSON, whereas its type says it, and then `true`
      def parse_or_body(http_res, **options)
        [parse_response(http_res, **options), false]
      rescue JSON::ParserError
        [http_res.body, true]
      end

      # Parse response body, according to media type
      # @param http_res  [Net::HTTPResponse] Response
      # @param mime_type [String]            Media type of response
      # @param json_opts [Hash]              Options of `JSON.parse`
      # @return [Hash, Array, String, nil] Parsed JSON, or raw body
      def parse_response(http_res, mime_type:, json_opts: {})
        result_data = http_res.body
        Log.dump(:result_data_raw, result_data, level: :trace1)
        # TODO: Remove next 2 lines when bug in async node api is fixed. (Aspera/core/issues/4490)
        node_api_bug = result_data&.index('}HTTP/1.1 400 Bad Request') if result_data.is_a?(String)
        result_data = result_data[0..node_api_bug] if node_api_bug
        mime_type = 'application/xml' if result_data.is_a?(String) && result_data.start_with?('<?xml')
        result_data = JSON.parse(result_data, **json_opts) if Mime.json?(mime_type) && !result_data.nil? && !result_data.empty?
        Log.dump(:result_data, result_data)
        result_data
      end

      public

      # @!group CRUD
      # Simplified methods accepting JSON, and sending JSON body.
      # If specific elements are needed, then use the full `call` method.

      # `POST` JSON body
      # @param subpath [String]  Subpath of REST API
      # @param params  [Hash]    Body
      # @param kwargs  [Hash]    Other arguments of `call`
      # @return [Object] Result of `call`
      # @api public
      def create(subpath, params, **kwargs) = call(operation: 'POST', subpath: subpath, body: params, **json_call_args(kwargs, body: true))

      # `GET`
      # @param subpath [String]    Subpath of REST API
      # @param query   [Hash, nil] Query
      # @param kwargs  [Hash]      Other arguments of `call`
      # @return [Object] Result of `call`
      # @api public
      def read(subpath, query = nil, **kwargs) = call(operation: 'GET', subpath: subpath, query: query, **json_call_args(kwargs))

      # Read all pages of a list, with the paging protocol of the API (`paging`)
      # @param entity    [String]      Path of the list
      # @param query     [Hash, nil]   Query, not modified. Not sent to the API: `max` (number of items) and `pmax` (number of pages)
      # @param items_key [String, nil] Key of the items in the body, `nil`: the one of the protocol
      # @return [Array(Array, Integer)] Items, and total number of items on the server, `nil` if unknown
      def read_list(entity, query: nil, items_key: nil)
        Aspera.assert(!paging.nil?) { "no paging protocol: #{@base_url}" }
        items_key ||= paging.items_key(entity)
        List.read_pages(paging, query: paging.first_query(query), items_key: items_key) do |page_query|
          data, http = read(entity, page_query, ret: :both)
          # No content: no item
          [data || (items_key.nil? ? [] : {items_key => []}), http]
        end
      end

      # `PUT` JSON body
      # @param subpath [String] Subpath of REST API
      # @param params  [Hash]   Body
      # @param kwargs  [Hash]   Other arguments of `call`
      # @return [Object] Result of `call`
      def update(subpath, params, **kwargs) = call(operation: 'PUT', subpath: subpath, body: params, **json_call_args(kwargs, body: true))

      # `DELETE`
      # @param subpath [String]    Subpath of REST API
      # @param params  [Hash, nil] Query
      # @param kwargs  [Hash]      Other arguments of `call`
      # @return [Object] Result of `call`
      def delete(subpath, params = nil, **kwargs) = call(operation: 'DELETE', subpath: subpath, query: params, **json_call_args(kwargs))

      # `CANCEL`
      # @param subpath [String] Subpath of REST API
      # @param kwargs  [Hash]   Other arguments of `call`
      # @return [Object] Result of `call`
      def cancel(subpath, **kwargs) = call(operation: 'CANCEL', subpath: subpath, **json_call_args(kwargs))

      # @!endgroup

      private

      # Defaults of CRUD methods: accept JSON, and send JSON body. Caller's arguments are not modified.
      # @param kwargs [Hash]    Arguments of `call`
      # @param body   [Boolean] `true` if a body is sent
      # @return [Hash] Arguments of `call`
      def json_call_args(kwargs, body: false)
        args = kwargs.merge(headers: {'Accept' => Mime::JSON}.merge(kwargs[:headers] || {}))
        args[:content_type] = Mime::JSON if body && !kwargs.key?(:content_type)
        args
      end

      # HTTP codes of service unavailable
      UNAVAILABLE_CODES = ['503'].freeze
      # HTTP codes of too many requests
      RATE_LIMIT_CODES = ['429'].freeze
      # Network errors that can be retried
      NETWORK_ERRORS = [
        Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout,
        Errno::ECONNRESET, Errno::ECONNREFUSED, Errno::EPIPE, EOFError, OpenSSL::SSL::SSLError
      ].freeze
      # Errors of a connection closed or reset by the server
      LOST_CONNECTION_ERRORS = [IOError, Errno::ECONNRESET, Errno::ECONNABORTED, Errno::EPIPE, Errno::ETIMEDOUT, OpenSSL::SSL::SSLError].freeze
      # HTTP methods of requests that can be sent twice with the same effect as once
      IDEMPOTENT_METHODS = %w[GET HEAD PUT DELETE OPTIONS TRACE].freeze
      # Names of the headers forwarded on redirect to another server
      FORWARDED_HEADERS = /\A(accept(-[a-z]+)?|cache-control|content-[a-z]+|if-[a-z-]+|range|user-agent)\z/i

      private_constant :UNAVAILABLE_CODES, :RATE_LIMIT_CODES, :NETWORK_ERRORS, :LOST_CONNECTION_ERRORS, :IDEMPOTENT_METHODS, :FORWARDED_HEADERS
    end
  end
end
