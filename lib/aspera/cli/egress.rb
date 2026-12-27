# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'openssl'
require 'uri'

module Aspera
  module Cli
    # What leaves the process in a request, in a form that can be compared with the secrets of the configuration, see `Security#check_egress`
    module Egress
      # Schemes of the header `Authorization`, whose value follows
      AUTHORIZATION = /\A(?<scheme>Basic|Bearer|Token) +(?<value>\S+)\z/i
      # Max length of a passphrase, for OpenSSL
      PASSPHRASE_MAX_LENGTH = 1024
      private_constant :AUTHORIZATION, :PASSPHRASE_MAX_LENGTH

      class << self
        # @param url [String] URL
        # @return [String, nil] Scheme, host and port, e.g. `https://server.example.com:443`, `nil` if there is no host
        def origin(url)
          uri = URI.parse(url)
          "#{uri.scheme}://#{uri.host}:#{uri.port}".downcase unless uri.host.to_s.empty?
        rescue URI::InvalidURIError
          nil
        end

        # Texts of a part of a request, also as decoded by the server: encoded URL or form, Basic authentication.
        # A stream is not read.
        # @param value [Object] Part of a request: `Hash`, `Array`, `String`...
        # @param path  [String] Name of the part, for the error message
        # @param key   [String] Name of the key that holds the value
        # @return [Array<Array(String, String, String)>] Path of the text, name of its key, text
        def texts(value, path, key = '')
          case value
          when Hash then value.flat_map { |k, v| texts(v, "#{path}.#{k}", k.to_s) }
          when Array then value.flat_map { |v| texts(v, path, key) }
          when String, Symbol then forms(value.to_s).map { |text| [path, key, text] }
          else []
          end
        end

        # A private key is not sent: it signs. So it is compared whatever its format, and the passphrase that protects it.
        # @param text        [String]        Text that may be a private key in PEM format
        # @param passphrases [Array<String>] Passphrases to try
        # @return [String, nil] The key, not encrypted, `nil` if it is not a private key, or none of the passphrases is right
        def private_key(text, passphrases = [])
          return unless text.include?('PRIVATE KEY')
          # An empty passphrase, never `nil`: OpenSSL would ask for it on the terminal
          ['', *passphrases.reject { |passphrase| passphrase.bytesize > PASSPHRASE_MAX_LENGTH }].each do |passphrase|
            return OpenSSL::PKey.read(text, passphrase).private_to_pem
          rescue OpenSSL::PKey::PKeyError, ArgumentError
            next
          end
          nil
        end

        private

        # @param text [String] Text of a request
        # @return [Array<String>] The text, and what it encodes
        def forms(text)
          text = text.dup.force_encoding(Encoding::UTF_8)
          return [text] unless text.valid_encoding?
          forms = [text, decoded(text, :decode_uri_component), decoded(text, :decode_www_form_component)]
          if (m = text.match(AUTHORIZATION))
            forms.push(m[:value])
            forms.concat(m[:value].unpack1('m').force_encoding(Encoding::UTF_8).scrub.split(':', 2)) if m[:scheme].casecmp?('Basic')
          end
          forms.compact.uniq
        end

        # @return [String, nil] Text decoded, `nil` if it is not encoded
        def decoded(text, method)
          result = URI.public_send(method, text)
          result if result.valid_encoding?
        rescue ArgumentError
          nil
        end
      end
    end
  end
end
