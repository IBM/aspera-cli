# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error_analyzer'

module Aspera
  module Rest
    # REST error handlers for the shapes of error of REST APIs (JSON paths), registered on require
    # Each handler is named after the JSON path of the message. Products that return the shape are given in comment.
    # The first handler that finds an error gives it: these generic shapes are tried in this order (most specific first),
    # after the handlers of a specific API, registered by its bundle (`ErrorAnalyzer#add_handler`) when its code is loaded,
    # e.g. Node API (`failure` of `license`, errors of `transfer_specs`), Orchestrator (XML, `error.description`, work order).
    # `{"error":{"code":..,"reason":..,"user_message":..}}`: Node API, its emulations (Shares, Console, Faspex 5), Connect.
    # Also with code 200: Shares (Node API emulation), Faspex 4 (`/send`: failed package creation, cause in `internal_message`; sign-on)
    ErrorAnalyzer.instance.add_simple_handler(name: 'error.user_message', path: %w[error user_message], always: true, generic: true)
    # Node API (proxy errors) and its emulations, with `user_message`
    ErrorAnalyzer.instance.add_simple_handler(name: 'error.internal_message', path: %w[error internal_message], generic: true)
    # OAuth 2 (RFC 6749 §5.2), with `error` (code): AoC, Faspex 4, Faspex 5, Shares
    ErrorAnalyzer.instance.add_simple_handler(name: 'error_description', path: ['error_description'], code: 'error', generic: true)
    # IBM Cloud IAM (token, used by bundles cos and ats): `{"errorCode":"BXNIM..","errorMessage":..,"errorDetails":..,"context":{..}}`
    ErrorAnalyzer.instance.add_simple_handler(name: 'errorMessage', path: ['errorMessage'], code: 'errorCode', generic: true)
    # Faspex 4: errors of `ErrorRenderer` (`code`) and of the API (`code`, `internal_message`), Faspex 4 gateway
    ErrorAnalyzer.instance.add_simple_handler(name: 'user_message', path: ['user_message'], generic: true)
    # AoC API v1 (`code`, `request_id`), Faspex 5 API (`status`, `code`, `trace`), HTTP Gateway (`code`, `description`)
    ErrorAnalyzer.instance.add_simple_handler(name: 'message', path: ['message'], generic: true)
    # Message only: AoC API v2 (`code`, `request_id`), AoC login, AoC Automation, Console, Faspex 4 API, OAuth 2 (code of error only)
    ErrorAnalyzer.instance.add_simple_handler(name: 'error', path: ['error'], generic: true)
    # Validation errors of a Rails model (`errors.as_json`: attribute -> messages): Shares API
    ErrorAnalyzer.instance.add_handler('errors{}', generic: true) do |context|
      data = context[:data]
      next unless data.is_a?(Hash) && data['errors'].is_a?(Hash)
      # special for Shares: false positive ? (update global transfer_settings)
      next if data.key?('min_connect_version')
      {messages: data['errors'].map { |k, v| "#{k}: #{v}" }}
    end
  end
end
