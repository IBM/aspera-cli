# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../../cli/plugins/base'
require_relative '../../../cli/process_settings'
require_relative '../api'

module Aspera
  module Plugins
    module Node
      class Commands < Cli::Plugins::Base
        # State of the class `Node::Api` that options `node_api` and `dynamic_key` set: a command of the MCP server does not keep it for the next ones.
        # Required by each command plugin that uses `Node::Api` (`node`, `preview`), not by `api.rb`: the API client is a library file that does not reference `cli/`.
        module ApiSettings
          Cli::ProcessSettings.add('Node::Api.api_options', read: -> { Api.api_options.dup }, write: ->(value) { Api.api_options = value })
          Cli::ProcessSettings.add('Node::Api.dynamic_key', read: -> { Api.dynamic_key }, write: ->(value) { Api.dynamic_key = value })
        end
      end
    end
  end
end
