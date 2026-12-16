# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'webrick'

module Aspera
  module Plugins
    module Preview
      # Gives the sources of the sessions to `ffmpeg`, with ranges of bytes, on the loopback address (see `StreamEngine`)
      class SourceServlet < WEBrick::HTTPServlet::AbstractServlet
        CHUNK_SIZE = 1024 * 1024
        private_constant :CHUNK_SIZE

        # @param server [WEBrick::HTTPServer]
        # @param engine [StreamEngine]
        def initialize(server, engine)
          super(server)
          @engine = engine
        end

        # @param request  [WEBrick::HTTPRequest] path: `/<session id>`
        # @param response [WEBrick::HTTPResponse]
        def do_GET(request, response)
          source = @engine.session(request.path.delete_prefix('/'))&.source
          raise WEBrick::HTTPStatus::NotFound if source.nil?
          range = /\Abytes=(\d+)-(\d*)\z/.match(request['Range'].to_s)
          first = range ? range[1].to_i : 0
          last = [range && !range[2].empty? ? range[2].to_i : source.size, source.size - 1].min
          raise WEBrick::HTTPStatus::RequestRangeNotSatisfiable if first > last
          response.status = range ? 206 : 200
          response['Accept-Ranges'] = 'bytes'
          response['Content-Type'] = 'application/octet-stream'
          response['Content-Range'] = "bytes #{first}-#{last}/#{source.size}" if range
          response.content_length = last - first + 1
          response.body = ->(output) { copy(source, first, last, output) }
        end

        private

        def copy(source, position, last, output)
          while position <= last
            data = source.read(position, [CHUNK_SIZE, last - position + 1].min)
            output.write(data)
            position += data.bytesize
          end
        end
      end
    end
  end
end
