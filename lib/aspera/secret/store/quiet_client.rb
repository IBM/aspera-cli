# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../mime'
require_relative '../../rest'
require_relative '../reference'
require 'json'

module Aspera
  module Secret
    module Store
      # REST client of a store of secrets: the body of the responses is never in logs, whatever the level.
      # The value of a secret can be in a key that `Secret::Hider` does not know as a secret, e.g. `value`.
      class QuietClient < Rest::Client
        # HTTP session without debug output of `Net::HTTP`
        class Session < Rest::SessionSettings
          def apply(http)
            super
            http.set_debug_output(nil)
            nil
          end
        end
        private_constant :Session

        # @param base_url [String] URL of server
        # @param settings [Hash]   Settings of HTTP session, see `Rest::SessionSettings`
        def initialize(base_url:, settings: {}, **)
          super(base_url: base_url, session: Session.new(url: base_url, **settings), **)
        end

        private

        def parse_response(http_res, mime_type:, json_opts: {})
          body = http_res.body
          return body if body.nil? || body.empty? || !Mime.json?(mime_type)
          JSON.parse(body, **json_opts)
        rescue JSON::ParserError
          # The message of the parser contains a part of the body
          raise Error, "HTTP #{http_res.code}: invalid JSON in response"
        end
      end
    end
  end
end
