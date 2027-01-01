# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'

module Aspera
  module Rest
    module OpenApi
      # Document, value of a parameter, or answer that is not valid or not supported: message for users
      class Error < Aspera::Error
      end
    end
  end
end
