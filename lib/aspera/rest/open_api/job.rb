# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'

module Aspera
  module Rest
    module OpenApi
      # State of a work that an API executes after it answered: the API gives an identifier, then the work is read again and again until it ends.
      # How to read it is a description, that can be saved in JSON:
      #
      # | Key | Content |
      # | --- | --- |
      # | `id` | Path of the identifier, in the answer to the submission |
      # | `optional` | `true`: an answer without identifier is not an error, there is nothing to wait for |
      # | `status` | Path of the status, in the answer to a reading |
      # | `success`, `failure` | Statuses that end the work. With any other one, or none, it goes on |
      # | `progress`, `message` | Paths of the percentage done, and of a message, optional |
      #
      # A path has its keys separated by dots, a number is the position in a list: `results.channels.0.id`.
      class Job
        # State of a work
        # @!attribute state    [Symbol]       `:running`, `:success` or `:failure`
        # @!attribute status   [String]       Status given by the API, empty if none
        # @!attribute progress [Numeric, nil] Progress, as given by the API
        # @!attribute message  [String, nil]  Message, `nil` if none
        State = Struct.new(:state, :status, :progress, :message, keyword_init: true)

        class << self
          # @param data [Object] Answer of an API: Hash, Array...
          # @param path [String] Keys separated by dots, empty: the whole answer
          # @return [Object, nil] Value, `nil` if there is none
          def value_at(data, path)
            path.split('.').reduce(data) do |node, key|
              case node
              when Hash then node[key]
              when Array then (node[key.to_i] if key.match?(/\A\d+\z/))
              end
            end
          end
        end

        # @param description [Hash{String => Object}] See class
        def initialize(description)
          @description = description
        end

        # @param data [Object] Answer to the submission, `nil` if it has no content
        # @return [String, nil] Identifier of the work, `nil` if there is none to wait for
        # @raise [Error] No identifier, and the description does not allow it
        def id_of(data)
          id = self.class.value_at(data, @description.fetch('id'))
          return id.to_s unless id.nil? || id.to_s.empty?
          raise Error, "no identifier of the work in the answer: #{@description['id']}" unless @description['optional']
        end

        # @param data [Object] Answer to a reading of the work
        # @return [State] State of the work
        # @raise [Error] Not an object
        def state_of(data)
          raise Error, 'the answer does not describe the work: not an object' unless data.is_a?(Hash)
          status = text_at(data, 'status').to_s
          State.new(state: state_from(status), status: status, progress: progress_of(data), message: text_at(data, 'message'))
        end

        private

        # @param status [String] Status given by the API
        # @return [Symbol] State
        def state_from(status)
          return :success if statuses('success').include?(status)
          statuses('failure').include?(status) ? :failure : :running
        end

        # @param key [String] `success` or `failure`
        # @return [Array<String>] Statuses, also those that are not a text in the API (e.g. `true`)
        def statuses(key) = Array(@description[key]).map(&:to_s)

        # @param data [Hash]   Answer
        # @param key  [String] Key of the description
        # @return [Object, nil] Value of its path
        def at(data, key) = @description[key] && self.class.value_at(data, @description[key])

        # @return [String, nil] Same, as a text, `nil` if it is empty
        def text_at(data, key)
          text = at(data, key).to_s.strip
          text unless text.empty?
        end

        # @return [Numeric, nil] Progress
        def progress_of(data)
          value = at(data, 'progress')
          value.is_a?(String) ? Float(value, exception: false) : (value if value.is_a?(Numeric))
        end
      end
    end
  end
end
