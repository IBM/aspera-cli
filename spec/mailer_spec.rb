# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Cli::Mailer: login methods of option `smtp`, OAuth token for `xoauth2`. No SMTP server, no token end point.

require 'spec_helper'
require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/cli/mailer'
require_relative '../lib/aspera/schema/registry'
require_relative '../lib/aspera/oauth/client/generic'
require 'json'
require 'net/smtp'
require 'securerandom'

module Aspera
  module Cli
    RSpec.describe(Mailer) do
      let(:sender) { 'sender@example.com' }
      let(:password) { SecureRandom.alphanumeric(16) }
      let(:client_id) { SecureRandom.uuid }
      let(:client_secret) { SecureRandom.alphanumeric(16) }
      let(:tokens) { Array.new(2) { SecureRandom.alphanumeric(16) } }
      # Value of key `oauth`, as read from JSON
      let(:oauth) do
        {
          'grant_method' => 'generic',
          'grant_type'   => 'client_credentials',
          'base_url'     => 'https://login.example.com/oauth2/v2.0',
          'auth'         => {'type' => 'basic', 'username' => client_id, 'password' => client_secret},
          'params'       => {'scope' => 'https://outlook.office365.com/.default'}
        }
      end
      # Token creator returned by the factory: first the cached token, then a new one
      let(:token_creator) { instance_double(OAuth::Generic, token: tokens.first, renew_token: tokens.last) }
      # Arguments of each `Net::SMTP#start`, and messages sent
      let(:starts) { [] }
      let(:sent) { [] }
      # Passwords or tokens refused by the server
      let(:refused) { [] }

      before do
        # Methods of the fake objects run with the fake as `self`: the lists are given as local variables
        start_list, sent_list, refused_list = starts, sent, refused
        allow(Net::SMTP).to(receive(:new)) do |_server, _port|
          session = Object.new
          session.define_singleton_method(:send_message) { |*args| sent_list.push(args) }
          smtp = Object.new
          smtp.define_singleton_method(:enable_starttls) { nil }
          smtp.define_singleton_method(:enable_tls) { nil }
          smtp.define_singleton_method(:start) do |*args, &block|
            start_list.push(args)
            raise Net::SMTPAuthenticationError, '535 5.7.3 Authentication unsuccessful' if refused_list.include?(args[2])
            block.call(session)
          end
          smtp
        end
      end

      # @param smtp [Hash] Value of option `smtp`
      # @return [Mailer] Mailer with option `smtp` given on the command line
      def mailer(smtp)
        parser = Parser.new('test', ["--smtp=@json:#{JSON.generate(smtp)}", '--notify-to=recipient@example.com'])
        parser.declare(:smtp, description: 'Mail server', schema: Schema::Registry::SMTP_OPTIONS)
        parser.declare(:notify_to, description: 'Recipient')
        parser.declare(:notify_template, description: 'Template')
        parser.parse_options!
        described_class.new(parser, nil)
      end

      # @param smtp [Hash] Value of option `smtp`
      def send_email(smtp)
        mailer(smtp).send_email_template(email_template_default: "Subject: test\n\nTo <%= to %>")
      end

      it 'logs in with the password, method login by default' do
        expect(OAuth::Factory.instance).not_to(receive(:create))
        send_email('server' => 'smtp.example.com', 'username' => sender, 'password' => password)
        expect(starts).to(eq([['example.com', sender, password, :login]]))
        expect(sent.size).to(eq(1))
      end

      it 'logs in with the password and the method of auth' do
        send_email('server' => 'smtp.example.com', 'username' => sender, 'password' => password, 'auth' => 'plain')
        expect(starts).to(eq([['example.com', sender, password, :plain]]))
      end

      it 'does not retry when the password is refused' do
        refused.push(password)
        expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'password' => password) }.to(raise_error(Net::SMTPAuthenticationError))
        expect(starts.size).to(eq(1))
      end

      it 'logs in with the token of oauth, given with symbols, the sender in the cache id' do
        expect(OAuth::Factory.instance).to(receive(:create).with(
          grant_method: :generic,
          grant_type:   'client_credentials',
          base_url:     'https://login.example.com/oauth2/v2.0',
          auth:         {type: :basic, username: client_id, password: client_secret},
          params:       {scope: 'https://outlook.office365.com/.default'},
          cache_ids:    [sender]
        ).and_return(token_creator))
        send_email('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => oauth)
        expect(starts).to(eq([['example.com', sender, tokens.first, :xoauth2]]))
        expect(token_creator).not_to(have_received(:renew_token))
        expect(sent.size).to(eq(1))
      end

      it 'retries once with a new token when the token is refused' do
        allow(OAuth::Factory.instance).to(receive(:create).and_return(token_creator))
        refused.push(tokens.first)
        send_email('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => oauth)
        expect(starts.map { |args| args[2] }).to(eq(tokens))
        expect(token_creator).to(have_received(:renew_token).once)
        expect(sent.size).to(eq(1))
      end

      it 'fails when the new token is also refused' do
        allow(OAuth::Factory.instance).to(receive(:create).and_return(token_creator))
        refused.push(*tokens)
        expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => oauth) }
          .to(raise_error(Net::SMTPAuthenticationError))
        expect(starts.size).to(eq(2))
        expect(token_creator).to(have_received(:renew_token).once)
        expect(sent).to(be_empty)
      end

      it 'refuses xoauth2 without oauth' do
        expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2') }
          .to(raise_error(BadArgument, /auth xoauth2 requires username and oauth/))
        expect(starts).to(be_empty)
      end

      it 'refuses oauth without auth xoauth2' do
        expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'oauth' => oauth) }
          .to(raise_error(BadArgument, /set auth to xoauth2/))
        expect(starts).to(be_empty)
      end

      it 'refuses an unknown login method' do
        expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'password' => password, 'auth' => 'digest_md5') }
          .to(raise_error(BadArgument, %r{`/auth` is not one of}))
        expect(starts).to(be_empty)
      end

      it 'shows the settings with oauth, its secret hidden, without creating a token' do
        expect(OAuth::Factory.instance).not_to(receive(:create))
        settings = mailer('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => oauth).email_settings
        expect(settings).to(include(auth: 'xoauth2', oauth: oauth))
        shown = JSON.generate(Secret::Hider.instance.hidden_copy(settings))
        expect(shown).to(include(client_id))
        expect(shown).not_to(include(client_secret))
      end
    end
  end
end
