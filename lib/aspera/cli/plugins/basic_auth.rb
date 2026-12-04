# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../rest'
require_relative 'base'

module Aspera
  module Cli
    module Plugins
      # Module for plugins of applications supporting basic authentication: `include Cli::Plugins::BasicAuth` in a plugin class.
      # Its `included` hook gives the options of the module to the plugin class (`use_options`); `Oauth` includes this module and adds the options itself.
      # @api public
      module BasicAuth
        extend Option::Declarator

        class << self
          # @param base [Class] Plugin class that includes the module
          def included(base)
            super
            base.use_options(self) if base.is_a?(Class)
          end
        end

        # Generic descriptions: a plugin gives its own with `describe_option`
        option :url,      description: 'URL of the application, e.g. https://app.example.com'
        option :username, description: 'User name'
        option :password, description: 'Password of the user'

        # Parameters of a REST client of the application, with Basic authentication: options `url`, `username` and `password`
        # @param subpath [String, nil] Path added to the URL
        # @return [Hash] Parameters of `Rest::Client.new`
        def basic_auth_params(subpath = nil)
          api_url = options.get_option(:url, mandatory: true)
          api_url = "#{api_url}/#{subpath}" unless subpath.nil?
          return {
            base_url: api_url,
            auth:     {
              type:     :basic,
              username: options.get_option(:username, mandatory: true),
              password: options.get_option(:password, mandatory: true)
            }
          }
        end

        # REST client of the application, with Basic authentication: options `url`, `username` and `password`
        # @param subpath [String, nil] Path added to the URL
        # @return [Rest::Client] The client
        def basic_auth_api(subpath = nil)
          return Rest::Client.new(**basic_auth_params(subpath))
        end
      end
    end
  end
end
