# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'assert'
require_relative 'log'
require 'openssl'

module Aspera
  # Give possibility to globally override SSL options
  module SSL
    # `nil`: the options of contexts are not changed
    @extra_options = nil
    class << self
      # @return [Integer, nil] Options set on each context, `nil` to keep the ones of the context
      attr_accessor :extra_options

      # Change the options, starting from the default ones of a context
      # @param options [Array<String, Integer>] Name to set, name prefixed with `-` to clear, or integer to replace all options
      def option_list=(options)
        Aspera.assert_type(options, Array, type: ParameterError) { 'ssl_options' }
        options.each do |opt|
          Aspera.assert_type(opt, String, Integer, type: ParameterError) { 'Expected String or Integer in ssl_options' }
          case opt
          when Integer
            @extra_options = opt
          when String
            name = "OP_#{opt.delete_prefix('-')}"
            names = OpenSSL::SSL.constants.select { |constant| constant.start_with?('OP_') }
            # Some names have lower case letters, e.g. `NO_TLSv1_1`
            constant = names.find { |known| known.to_s.casecmp?(name) }
            Aspera.assert(!constant.nil?, type: ParameterError) { "Unknown ssl_option: #{name}, use one of: #{names.map { |known| known.to_s.delete_prefix('OP_') }.join(', ')}" }
            if opt.start_with?('-')
              @extra_options = current_options & ~OpenSSL::SSL.const_get(constant)
            else
              @extra_options = current_options | OpenSSL::SSL.const_get(constant)
            end
          end
        end
      end

      private

      # Not `DEFAULT_PARAMS[:options]`: OpenSSL also sets options on a new context (e.g. `OP_ENABLE_MIDDLEBOX_COMPAT`)
      # @return [Integer] Options already changed, else the ones of a context with the default parameters
      def current_options
        @extra_options || OpenSSL::SSL::SSLContext.new.tap(&:set_params).options
      end
    end

    def set_params(params = {})
      super(params)
      self.options = Aspera::SSL.extra_options unless Aspera::SSL.extra_options.nil?
      self
    end
  end
end
OpenSSL::SSL::SSLContext.prepend(Aspera::SSL)
