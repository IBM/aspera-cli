# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'version'
require_relative 'info'
require_relative '../environment'
require_relative '../persistency_action_once'
require_relative '../rest'
require_relative '../log'
require 'date'

module Aspera
  module Cli
    # Periodic checks of new versions (option `version_check_days`), and check of the version of the gem
    class UpdateChecker
      DATE_FORMAT = '%Y/%m/%d'
      private_constant :DATE_FORMAT

      # @param context [Context] Context of the command
      def initialize(context)
        @context = context
      end

      # @return [Hash] current vs latest gem version info
      def gem_version
        latest_version =
          begin
            Rest::Client.new(base_url: 'https://rubygems.org/api/v1').read("versions/#{Info::GEM_NAME}/latest.json")['version']
          rescue StandardError
            Log.log.warn('Could not retrieve latest gem version on rubygems.')
            '0'
          end
        if Gem::Version.new(Environment.ruby_version) < Gem::Version.new(Info::RUBY_FUTURE_MINIMUM_VERSION)
          Log.log.warn do
            "Note that a future version will require Ruby version #{Info::RUBY_FUTURE_MINIMUM_VERSION} at minimum, " \
              "you are using #{Environment.ruby_version}"
          end
        end
        return {
          name:        Info::GEM_NAME,
          current:     Cli::VERSION,
          latest:      latest_version,
          need_update: Gem::Version.new(Cli::VERSION) < Gem::Version.new(latest_version)
        }
      end

      # A periodic check (option `version_check_days`, `0`: never) is due: the date of the last check, kept in the persistency folder, is old enough.
      # When due, the date of today is saved: the check is done once in the period, also if it fails.
      # @param id [String] Identifier of the date of the last check in the persistency folder
      # @return [Boolean] `true` if the check is due
      def due?(id)
        delay_days = @context.options.get_option(:version_check_days, mandatory: true).to_i
        return false if delay_days.eql?(0)
        last_check_array = []
        check_date_persist = PersistencyActionOnce.new(manager: @context.persistency, data: last_check_array, id: id)
        current_date = Date.today
        last_check_days = (current_date - Date.strptime(last_check_array.first, DATE_FORMAT)) rescue nil
        Log.log.debug { "periodic check #{id}: #{delay_days}, #{last_check_days}, #{current_date}, #{last_check_array}" }
        return false if !last_check_days.nil? && last_check_days < delay_days
        last_check_array[0] = current_date.strftime(DATE_FORMAT)
        check_date_persist.save
        true
      end

      # Check periodically if a newer gem version is available; log a warning if so.
      # Called once per run by Runner, before command execution.
      def check_gem
        return unless due?('version_last_check')
        check_data = gem_version
        Log.log.warn do
          "A new version is available: #{check_data[:latest]}. You have #{check_data[:current]}. Upgrade with: gem update #{check_data[:name]}"
        end if check_data[:need_update]
      end
    end
  end
end
