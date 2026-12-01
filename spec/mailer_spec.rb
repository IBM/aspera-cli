# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Cli::Mailer: login methods of option `smtp`, OAuth token for `xoauth2`.
# With a fake `Net::SMTP`, then with the real one, a local SMTP server and a local token endpoint.
# cspell:ignore AEHLO gsmtp

require 'spec_helper'
require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/cli/mailer'
require_relative '../lib/aspera/schema/registry'
require_relative '../lib/aspera/oauth/client/generic'
require_relative '../lib/aspera/oauth/client/jwt'
require_relative 'oauth_token_endpoint_helper'
require 'base64'
require 'json'
require 'jwt'
require 'net/smtp'
require 'openssl'
require 'securerandom'
require 'socket'
require 'tmpdir'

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
      # Reply of the server when it refuses the login
      let(:refusal_reply) { "535 5.7.3 Authentication unsuccessful\r\n" }

      before do
        # Methods of the fake objects run with the fake as `self`: the lists are given as local variables
        start_list, sent_list, refused_list, refusal = starts, sent, refused, refusal_reply
        allow(Net::SMTP).to(receive(:new)) do |_server, _port|
          session = Object.new
          session.define_singleton_method(:send_message) { |*args| sent_list.push(args) }
          smtp = Object.new
          smtp.define_singleton_method(:enable_starttls) { nil }
          smtp.define_singleton_method(:enable_tls) { nil }
          smtp.define_singleton_method(:start) do |*args, &block|
            start_list.push(args)
            raise Net::SMTPAuthenticationError, Net::SMTP::Response.parse(refusal) if refused_list.include?(args[2])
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

      it 'does not retry when the password is refused, and reports an authentication error' do
        refused.push(password)
        expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'password' => password) }
          .to(raise_error(AuthenticationError, 'SMTP server smtp.example.com refused the login of sender@example.com: 535 5.7.3 Authentication unsuccessful'))
        expect(starts.size).to(eq(1))
      end

      describe 'with a reply of several lines' do
        let(:refusal_reply) { "535-5.7.8 Username and Password not accepted. For more information, go to\r\n535 5.7.8  https://support.google.com/mail/?p=BadCredentials - gsmtp\r\n" }

        it 'reports all the lines of the reply' do
          refused.push(password)
          expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'password' => password) }
            .to(raise_error(AuthenticationError, /: 535 5.7.8 Username and Password not accepted. For more information, go to https:\S+BadCredentials - gsmtp\z/))
        end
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
          .to(raise_error(AuthenticationError, /refused the login of sender@example.com: 535 5.7.3/))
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

      describe 'with grant method jwt' do
        let(:private_key) { OpenSSL::PKey::RSA.new(2048) }
        # Value of key `oauth` for a service account of Google, as read from JSON, without `private_key`
        let(:jwt_oauth) do
          {
            'grant_method'     => 'jwt',
            'base_url'         => 'https://oauth2.googleapis.com',
            'max_lifetime_sec' => 3600,
            'payload'          => {'iss' => 'mailer@project.iam.gserviceaccount.com', 'sub' => sender, 'scope' => 'https://mail.google.com/', 'aud' => 'https://oauth2.googleapis.com/token'}
          }
        end

        after { Security.instance.reset }

        it 'gives the private key of the value to the token creator' do
          expect(OAuth::Factory.instance).to(receive(:create)) do |**params|
            expect(params).not_to(include(:private_key))
            expect(params[:private_key_obj].to_pem).to(eq(private_key.to_pem))
            expect(params).to(include(grant_method: :jwt, max_lifetime_sec: 3600, payload: include(scope: 'https://mail.google.com/'), cache_ids: [sender]))
            token_creator
          end
          send_email('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => jwt_oauth.merge('private_key' => private_key.to_pem))
          expect(starts).to(eq([['example.com', sender, tokens.first, :xoauth2]]))
        end

        it 'refuses jwt without private_key, with a missing file, or a value that is not a key' do
          [
            [jwt_oauth, /oauth.private_key, the value or @file:<path>/],
            [jwt_oauth.merge('private_key' => '@file:/nonexistent/key.pem'), /oauth.private_key: No such file/],
            [jwt_oauth.merge('private_key' => 'not a key'), /oauth.private_key: .*key/]
          ].each do |oauth_value, message|
            expect { send_email('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => oauth_value) }
              .to(raise_error(BadArgument, message))
          end
          expect(starts).to(be_empty)
        end

        it 'refuses the private key at security level high' do
          Security.instance.options = {'level' => 'high'}
          expect { mailer('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => jwt_oauth.merge('private_key' => '@file:/tmp/key.pem')) }
            .to(raise_error(BadArgument, /option smtp.oauth.private_key: disabled by security level high/))
        end
      end

      it 'shows the settings with oauth, its secret hidden, without creating a token' do
        expect(OAuth::Factory.instance).not_to(receive(:create))
        settings = mailer('server' => 'smtp.example.com', 'username' => sender, 'auth' => 'xoauth2', 'oauth' => oauth).email_settings
        expect(settings).to(include(auth: 'xoauth2', oauth: oauth))
        shown = JSON.generate(Secret::Hider.instance.hidden_copy(settings))
        expect(shown).to(include(client_id))
        expect(shown).not_to(include(client_secret))
      end

      describe 'with a local SMTP server and token endpoint' do
        include_context('with a local OAuth token endpoint')

        # Strings received by the SMTP server with `AUTH XOAUTH2`, decoded
        attr_reader :smtp_logins
        # Messages received by the SMTP server
        attr_reader :smtp_messages
        # Tokens that the SMTP server refuses, though issued by the token endpoint
        attr_reader :revoked

        before { allow(Net::SMTP).to(receive(:new).and_call_original) }

        # SMTP server without TLS: `AUTH XOAUTH2` accepted for the sender with a token issued by the token endpoint, and not revoked
        around do |example|
          @smtp_logins = []
          @smtp_messages = []
          @revoked = []
          server = TCPServer.new('127.0.0.1', 0)
          thread = Thread.new do
            loop do
              connection = server.accept
              begin
                smtp_session(connection)
              ensure
                connection.close
              end
            end
          rescue IOError
            # Server closed: end of example
          end
          @smtp_port = server.addr[1]
          example.run
        ensure
          server&.close
          thread&.join
        end

        # @param io [TCPSocket] Connection of the client
        def smtp_session(io)
          reply = ->(line) { io.write("#{line}\r\n") }
          reply.call('220 smtp.example.com ESMTP')
          while (command = io.gets&.chomp)
            case command
            when /\AEHLO /
              reply.call('250-smtp.example.com')
              reply.call('250 AUTH LOGIN XOAUTH2')
            when /\AAUTH XOAUTH2 (\S+)\z/
              login = Base64.strict_decode64(Regexp.last_match(1))
              smtp_logins.push(login)
              user, auth = login.split("\x01").map { |field| field.split('=', 2).last }
              token = auth.delete_prefix('Bearer ')
              accepted = user.eql?(sender) && token_requests.any? { |request| request[:token].eql?(token) } && !revoked.include?(token)
              reply.call(accepted ? '235 2.7.0 Authentication successful' : '535 5.7.3 Authentication unsuccessful')
            when /\A(MAIL FROM|RCPT TO):/
              reply.call('250 OK')
            when 'DATA'
              reply.call('354 End data with <CR><LF>.<CR><LF>')
              message = +''
              while (line = io.gets) && !line.eql?(".\r\n")
                message << line
              end
              smtp_messages.push(message)
              reply.call('250 OK')
            when 'QUIT'
              reply.call('221 Bye')
              break
            else
              reply.call('502 Command not implemented')
            end
          end
        end

        # Send an email with `xoauth2` to the local SMTP server, token of the local token endpoint
        def send_with_token
          send_email(
            'server'   => '127.0.0.1',
            'port'     => @smtp_port,
            'tls'      => false,
            'username' => sender,
            'auth'     => 'xoauth2',
            'oauth'    => oauth.merge('base_url' => token_endpoint_url)
          )
        end

        it 'sends with a token of the token endpoint, the client with HTTP Basic' do
          send_with_token
          expect(token_requests.size).to(eq(1))
          expect(token_requests.first[:authorization]).to(eq("Basic #{Base64.strict_encode64("#{client_id}:#{client_secret}")}"))
          expect(token_requests.first[:body]).to(eq('grant_type' => 'client_credentials', 'scope' => 'https://outlook.office365.com/.default'))
          expect(smtp_logins).to(eq(["user=#{sender}\x01auth=Bearer #{token_requests.first[:token]}\x01\x01"]))
          expect(smtp_messages.size).to(eq(1))
          expect(smtp_messages.first).to(include('To recipient@example.com'))
        end

        it 'reuses the cached token for the next email' do
          2.times { send_with_token }
          expect(token_requests.size).to(eq(1))
          expect(smtp_logins.size).to(eq(2))
          expect(smtp_messages.size).to(eq(2))
        end

        it 'sends with a token of a JWT signed with the private key of a file (service account of Google)' do
          private_key = OpenSSL::PKey::RSA.new(2048)
          Dir.mktmpdir do |folder|
            key_file = File.join(folder, 'service_account.pem')
            File.write(key_file, private_key.to_pem)
            payload = {'iss' => 'mailer@project.iam.gserviceaccount.com', 'sub' => sender, 'scope' => 'https://mail.google.com/', 'aud' => 'https://oauth2.googleapis.com/token'}
            send_email(
              'server'   => '127.0.0.1',
              'port'     => @smtp_port,
              'tls'      => false,
              'username' => sender,
              'auth'     => 'xoauth2',
              'oauth'    => {'grant_method' => 'jwt', 'base_url' => token_endpoint_url, 'private_key' => "@file:#{key_file}", 'max_lifetime_sec' => 3600, 'payload' => payload}
            )
            expect(token_requests.size).to(eq(1))
            expect(token_requests.first[:body]['grant_type']).to(eq(OAuth::Jwt::GRANT_TYPE))
            claims = JWT.decode(token_requests.first[:body]['assertion'], private_key.public_key, true, algorithm: 'RS256').first
            expect(claims).to(include(payload))
            expect(claims['exp'] - claims['iat']).to(be <= 3600)
            expect(smtp_logins).to(eq(["user=#{sender}\x01auth=Bearer #{token_requests.first[:token]}\x01\x01"]))
            expect(smtp_messages.size).to(eq(1))
          end
        end

        it 'gets a new token when the cached one is refused, and logs in again' do
          send_with_token
          revoked.push(token_requests.first[:token])
          send_with_token
          expect(token_requests.size).to(eq(2))
          expect(smtp_logins.map { |login| login[/Bearer ([^\x01]+)/, 1] }).to(eq([token_requests.first[:token], token_requests.first[:token], token_requests.last[:token]]))
          expect(smtp_messages.size).to(eq(2))
        end
      end
    end
  end
end
