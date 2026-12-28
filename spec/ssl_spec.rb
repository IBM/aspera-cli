# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/ssl'

RSpec.describe(Aspera::SSL) do
  # @return [Integer] Options of a new context after `set_params`, as `Net::HTTP` calls it
  def context_options
    OpenSSL::SSL::SSLContext.new.tap(&:set_params).options
  end

  # @return [Integer] Same, with the method of gem `openssl` only
  def native_options
    context = OpenSSL::SSL::SSLContext.new
    context.method(:set_params).super_method.call
    context.options
  end

  around do |example|
    saved = described_class.extra_options
    # Initial state, whatever the other specs did
    load(File.expand_path('../lib/aspera/ssl.rb', __dir__))
    example.run
  ensure
    described_class.instance_variable_set(:@extra_options, saved)
  end

  describe '#set_params' do
    it 'keeps the default options of OpenSSL' do
      expect(native_options & OpenSSL::SSL::OP_NO_COMPRESSION).not_to(eq(0))
      expect(context_options).to(eq(native_options))
    end

    it 'keeps the options given by the caller' do
      context = OpenSSL::SSL::SSLContext.new
      context.set_params(options: OpenSSL::SSL::OP_ALL | OpenSSL::SSL::OP_NO_TICKET)
      expect(context.options & OpenSSL::SSL::OP_NO_TICKET).not_to(eq(0))
    end

    it 'adds an option to the default ones' do
      described_class.option_list = ['CIPHER_SERVER_PREFERENCE']
      expect(context_options).to(eq(native_options | OpenSSL::SSL::OP_CIPHER_SERVER_PREFERENCE))
    end

    it 'clears only the option prefixed with a hyphen' do
      described_class.option_list = ['-NO_COMPRESSION']
      expect(context_options).to(eq(native_options & ~OpenSSL::SSL::OP_NO_COMPRESSION))
    end

    it 'replaces all options with an integer' do
      described_class.option_list = [0]
      expect(context_options).to(eq(0))
    end
  end

  describe '.option_list=' do
    it 'sets and clears options by name' do
      described_class.option_list = [0]
      described_class.option_list = ['IGNORE_UNEXPECTED_EOF']
      expect(described_class.extra_options).to(eq(OpenSSL::SSL::OP_IGNORE_UNEXPECTED_EOF))
      described_class.option_list = ['-IGNORE_UNEXPECTED_EOF']
      expect(described_class.extra_options).to(eq(0))
    end

    it 'finds the options whose name has lower case letters, whatever the case' do
      %w[NO_TLSv1_1 NO_TLSV1_1 no_tlsv1_1].each do |name|
        described_class.option_list = [0, name]
        expect(described_class.extra_options).to(eq(OpenSSL::SSL::OP_NO_TLSv1_1))
      end
    end

    it 'raises a framework error for an unknown option' do
      expect { described_class.option_list = ['NO_SUCH_OPTION'] }.to(raise_error(Aspera::ParameterError, /Unknown ssl_option: OP_NO_SUCH_OPTION, use one of: /))
    end
  end
end
