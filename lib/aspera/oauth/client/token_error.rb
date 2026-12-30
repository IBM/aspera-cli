# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../rest/call_error'

module Aspera
  module OAuth
    # No token was obtained: refused by the OAuth server (credentials not accepted, whatever its HTTP code), or answer without token.
    # The API itself was not called: an error of the API is another `Rest::CallError`.
    class TokenError < Rest::CallError
      class << self
        # @param error [Rest::CallError] Error of the call to the OAuth server
        # @return [TokenError] Same message, request, response and data
        def from(error) = error.is_a?(self) ? error : new(error.context)
      end
    end
  end
end
