# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../environment'
require_relative '../log'
require_relative '../assert'
require_relative '../secret/hider'
require_relative 'error'
require_relative 'security'
require_relative '../hash_ext'
require 'erb'
require 'openssl'
using Aspera::HashExt

module Aspera
  module Cli
    # Email service injected into Context as :mailer so that any component
    # (TransferAgent, plugins, ...) can send emails via SMTP and ERB templates.
    # Reads options `smtp` and `notify` (and deprecated `notify_to`, `notify_template`) via the Options manager.
    class Mailer
      # Prefix of `oauth.private_key` to read the key from a file (syntax of extended values, only this one in the key)
      FILE_PREFIX = '@file:'
      # Key of option `notify` => deprecated option that it replaces
      NOTIFY_DEPRECATED = {'to' => :notify_to, 'template' => :notify_template}.freeze
      private_constant :FILE_PREFIX, :NOTIFY_DEPRECATED

      class << self
        # Value of a key of option `notify`, else of the deprecated option that it replaces (if declared).
        # @param options [Parser] Options, with option `notify` declared
        # @param key     [String] Key of option `notify`: `to` or `template`
        # @return [String, nil] Value, `nil` if not set
        def notify_value(options, key)
          value = options.get_option(:notify).transform_keys(&:to_s)[key]
          deprecated = NOTIFY_DEPRECATED.fetch(key)
          value.nil? && options.option_declared?(deprecated) ? options.get_option(deprecated) : value
        end

        # @param options [Parser] Options, with option `notify` declared
        # @return [String, nil] Recipient of notifications (`notify.to`): notifications are sent only when set
        def notify_to(options) = notify_value(options, 'to')
      end

      # @param options     [Parser]  CLI options manager (provides :smtp, :notify)
      # @param main_folder [String]   application main folder (unused directly but kept for symmetry)
      def initialize(options, main_folder)
        @options     = options
        @main_folder = main_folder
      end

      # @return [Parser]
      attr_reader :options

      # @return [Hash] email server settings with defaults applied
      def email_settings
        # Keys and types of values: see schema `SmtpOptions`
        smtp = options.get_option(:smtp, mandatory: true, complete: true)
        # Change keys from string into symbol, a `nil` value is a removed key
        smtp = smtp.symbolize_keys.compact
        # smtp[:ssl] = nil (false)
        smtp[:tls] = !smtp[:ssl] unless smtp.key?(:tls)
        smtp[:port] ||= if smtp[:tls]
          587
        elsif smtp[:ssl]
          465
        else
          25
        end
        smtp[:from_email] ||= smtp[:username] if smtp.key?(:username)
        smtp[:from_name] ||= smtp[:from_email].sub(/@.*$/, '').gsub(/[^a-zA-Z]/, ' ').capitalize if smtp.key?(:username)
        smtp[:domain] ||= smtp[:from_email].sub(/^.*@/, '') if smtp.key?(:from_email)
        smtp[:auth] ||= 'login' if smtp.key?(:username)
        Aspera.assert(smtp.key?(:domain), type: BadArgument) { 'Option smtp: missing domain: set domain, from_email or username' }
        if smtp[:auth].eql?('xoauth2')
          Aspera.assert(smtp.key?(:username) && smtp[:oauth].is_a?(Hash), type: BadArgument) { 'Option smtp: auth xoauth2 requires username and oauth' }
        else
          Aspera.assert(!smtp.key?(:oauth), type: BadArgument) { 'Option smtp: oauth is used only with auth xoauth2: set auth to xoauth2' }
        end
        Log.dump(:smtp, smtp)
        return smtp
      end

      # Send email using ERB template
      # @param email_template_default [String] default template, can be overridden by option
      # @param values [Hash] values to be used in template, keys with default: to, from_name, from_email
      def send_email_template(email_template_default: nil, values: {})
        values[:to] ||= self.class.notify_to(options)
        Aspera.assert(!values[:to].nil?, type: BadArgument) { 'Missing mandatory option: notify.to' }
        notify_template = self.class.notify_value(options, 'template') || email_template_default
        Aspera.assert(!notify_template.nil?, type: BadArgument) { 'Missing mandatory option: notify.template' }
        mail_conf = email_settings
        values[:from_name] ||= mail_conf[:from_name]
        values[:from_email] ||= mail_conf[:from_email]
        %i[to from_email].each do |n|
          Aspera.assert_type(values[n], String, type: Cli::BadArgument) { "Missing email parameter: #{n} in config" }
        end
        start_options = [mail_conf[:domain]]
        # Token creator for `xoauth2`, used to renew the token if the server refuses it
        token_creator = nil
        if mail_conf.key?(:username)
          case mail_conf[:auth]
          when 'xoauth2'
            token_creator = oauth_token_creator(mail_conf)
            start_options.push(mail_conf[:username], token_creator.token, :xoauth2)
          when 'login', 'plain', 'cram_md5'
            start_options.push(mail_conf[:username], mail_conf[:password], mail_conf[:auth].to_sym) if mail_conf.key?(:password)
          else Aspera.error_unexpected_value(mail_conf[:auth], type: BadArgument) { 'Option smtp: auth' }
          end
        end
        template_binding = Environment.empty_binding
        values.each do |k, v|
          Aspera.assert_type(k, Symbol)
          template_binding.local_variable_set(k, v)
        end
        msg_with_headers = ERB.new(notify_template).result(template_binding)
        Log.dump(:msg_with_headers, msg_with_headers)
        Security.instance.check_egress(host: mail_conf[:server], auth: mail_conf.slice(:username, :password), body: {to: values[:to], message: msg_with_headers})
        require 'net/smtp'
        token_renewed = false
        begin
          smtp = Net::SMTP.new(mail_conf[:server], mail_conf[:port])
          smtp.enable_starttls if mail_conf[:tls]
          smtp.enable_tls if mail_conf[:ssl]
          smtp.start(*start_options) do |smtp_session|
            smtp_session.send_message(msg_with_headers, values[:from_email], values[:to])
          end
        rescue Net::SMTPAuthenticationError => e
          # Credentials refused by the server, not a bug: e.g. a revoked password, the exit code tells it
          raise AuthenticationError, "SMTP server #{mail_conf[:server]} refused the login of #{mail_conf[:username]}: #{smtp_reply(e)}" if token_creator.nil? || token_renewed
          # The cached token may be refused before its expiry (e.g. revoked): one retry with a new token
          Log.log.debug { "SMTP authentication failed: #{e.message.strip}: new token" }
          start_options[2] = token_creator.renew_token
          token_renewed = true
          retry
        end
        nil
      end

      private

      # `Exception#message` of an error of `Net::SMTP` is the first line of the reply, e.g. without the help URL of Gmail on the next line.
      # @param error [Net::SMTPError] Error of `Net::SMTP`
      # @return [String] All the lines of the reply, on one line, reply code and enhanced status code once
      def smtp_reply(error)
        return error.message.strip if error.response.nil?
        first, *others = error.response.string.lines.map(&:strip).reject(&:empty?)
        [first.sub(/\A(\d{3})-/, '\1 '), *others.map { |line| line.sub(/\A\d{3}[- ](?:\d\.\d{1,3}\.\d{1,3} +)?/, '') }].join(' ')
      end

      # @param mail_conf [Hash] Email server settings, see {#email_settings}, with key `oauth`
      # @return [OAuth::Base] Token creator of `oauth`, its cache id includes the sender `username`
      def oauth_token_creator(mail_conf)
        require_relative '../oauth/client/generic'
        require_relative '../oauth/client/jwt'
        oauth = symbolized(mail_conf[:oauth])
        # From JSON or YAML: Strings, compared with Symbols by the factory and by `Rest::Client`
        oauth[:grant_method] = oauth[:grant_method].to_sym if oauth[:grant_method].is_a?(String)
        oauth[:auth] = oauth[:auth].merge(type: oauth[:auth][:type].to_sym) if oauth[:auth].is_a?(Hash) && oauth[:auth][:type].is_a?(String)
        oauth[:private_key_obj] = private_key(oauth.delete(:private_key)) if oauth[:grant_method].eql?(:jwt)
        OAuth::Factory.instance.create(**oauth, cache_ids: [*oauth[:cache_ids], mail_conf[:username]])
      end

      # @param text [String, nil] `oauth.private_key` from JSON or YAML: private key in PEM format, the value or `@file:<path>`
      # @return [OpenSSL::PKey::RSA] Private key, for grant method `jwt`
      # @raise [BadArgument] Missing, file not readable, or not a private key
      def private_key(text)
        Aspera.assert_type(text, String, type: BadArgument) { "Option smtp: oauth.private_key, the value or #{FILE_PREFIX}<path>" }
        configured = Security.instance.configured?(text)
        text = File.read(text.delete_prefix(FILE_PREFIX)) if text.start_with?(FILE_PREFIX)
        Security.instance.add_configured(text, key: 'private_key') if configured
        Secret::Hider.instance.add_secret_values(text)
        OpenSSL::PKey::RSA.new(text)
      rescue SystemCallError, OpenSSL::PKey::PKeyError => e
        raise BadArgument, "Option smtp: oauth.private_key: #{e.message}"
      end

      # @param value [Object] Value from JSON or YAML
      # @return [Object] Copy of value, with keys of `Hash` as Symbols at all levels
      def symbolized(value)
        case value
        when Hash then value.to_h { |k, v| [k.to_sym, symbolized(v)] }
        when Array then value.map { |v| symbolized(v) }
        else value
        end
      end
    end
  end
end
