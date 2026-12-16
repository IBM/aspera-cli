# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../log'
require_relative '../../servlet_helpers'
require_relative 'stream_engine'
require_relative 'stream_session'
require 'json'
require 'openssl'
require 'webrick'

module Aspera
  module Plugins
    module Preview
      # Web API of command `preview server`:
      # - sessions, for the application: `POST /sessions`, `DELETE /sessions/<id>`, with the key of the API
      # - images, for the application: `POST /images`, with the key of the API, gives the image converted to WebP
      # - HLS, for the browser: `GET /play/<id>/<file>`, the random identifier gives the right to play
      class StreamServlet < WEBrick::HTTPServlet::AbstractServlet
        include ServletHelpers

        PLAYLIST = 'index.m3u8'
        # Exception → HTTP status, and error code for the client. The message is only in the log: it can have local paths.
        ERRORS = {
          StreamEngine::BusyError    => [503, 'engine_busy'],
          StreamSession::FormatError => [422, 'format_not_supported'],
          StreamSession::SlowError   => [504, 'source_too_slow'],
          ParameterError             => [400, 'invalid_source'],
          JSON::ParserError          => [400, 'invalid_request'],
          Errno::ENOENT              => [404, 'not_found'],
          StandardError              => [502, 'source_unavailable']
        }.freeze
        private_constant :PLAYLIST, :ERRORS

        # @param server [WEBrick::HTTPServer]
        # @param engine [StreamEngine]
        # @param config [Hash] `api_key` (bearer token expected from the application) and `allowed_origin` (of the web page that plays the videos), optional
        def initialize(server, engine, config)
          super(server)
          @engine = engine
          @api_key = config[:api_key]
          @allowed_origin = config[:allowed_origin]
        end

        # @param request  [WEBrick::HTTPRequest]
        # @param response [WEBrick::HTTPResponse]
        def service(request, response)
          check_request(request, json: request.request_method.eql?('POST'), allowed_origins: [@allowed_origin].compact)
          super
        rescue WEBrick::HTTPStatus::Error => e
          json_error(response, e.code, e.message)
        end

        def do_GET(request, response)
          return json_response(response, 200, {status: 'ok'}) if request.path_info.eql?('/health')
          id, name = request.path_info[%r{\A/play/(.+)\z}, 1].to_s.split('/', 2)
          session = @engine.session(id)
          response['Access-Control-Allow-Origin'] = @allowed_origin unless @allowed_origin.nil?
          response['Cache-Control'] = 'private, no-store'
          response['X-Content-Type-Options'] = 'nosniff'
          if session && name.eql?(PLAYLIST)
            response['Content-Type'] = 'application/vnd.apple.mpegurl'
            response.body = session.playlist
          elsif session && (path = session.file(name.to_s))
            response['Content-Type'] = 'video/mp4'
            response.content_length = File.size(path)
            response.body = File.open(path, 'rb')
          else
            json_error(response, 404, 'not_found')
          end
        end

        def do_POST(request, response)
          return json_error(response, 404, 'not_found') unless %w[/sessions /images].include?(request.path_info)
          return json_error(response, 401, 'unauthorized') unless authorized?(request)
          spec = JSON.parse(request.body.to_s)
          request.path_info.eql?('/images') ? send_image(response, spec) : open_session(response, spec)
        rescue StandardError => e
          raise if e.is_a?(WEBrick::HTTPStatus::Status)
          Log.log.warn { "preview refused: #{e.class}: #{e.message}" }
          json_error(response, *ERRORS.find { |type, _error| e.is_a?(type) }.last)
        end

        def do_DELETE(request, response)
          return json_error(response, 401, 'unauthorized') unless authorized?(request)
          @engine.close_session(request.path_info[%r{\A/sessions/(\w+)\z}, 1])
          response.status = 204
        end

        private

        def open_session(response, spec)
          id, session = @engine.open(spec)
          json_response(response, 201, {id: id, playlist: "/play/#{id}/#{PLAYLIST}", **session.media})
        end

        def send_image(response, spec)
          image = @engine.image(spec, running: -> { @server.status.eql?(:Running) })
          response['Content-Type'] = 'image/webp'
          response['Cache-Control'] = 'private, no-store'
          response['X-Content-Type-Options'] = 'nosniff'
          response['X-Image-Width'] = image.width
          response['X-Image-Height'] = image.height
          response['X-Image-Codec'] = image.codec
          response.body = image.data
        end

        def authorized?(request) = @api_key.nil? || OpenSSL.secure_compare(authorization(request, 'Bearer').to_s, @api_key)
      end
    end
  end
end
