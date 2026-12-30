# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::OAuth::Jwt: claims and lifetime of the JWT sent to a local token endpoint, cache id.

require 'spec_helper'
require_relative '../lib/aspera/rest'
require_relative '../lib/aspera/oauth/client/jwt'
require_relative 'oauth_token_endpoint_helper'
require 'jwt'
require 'openssl'

RSpec.describe(Aspera::OAuth::Jwt) do
  include_context('with a local OAuth token endpoint')

  let(:private_key) { OpenSSL::PKey::RSA.new(2048) }
  let(:sender) { 'sender@example.com' }
  # Claims of a service account of Google
  let(:payload) do
    {
      iss: 'mailer@project.iam.gserviceaccount.com',
      sub: sender,
      scope: 'https://mail.google.com/',
      aud: 'https://oauth2.googleapis.com/token'
    }
  end

  # @param creator_params [Hash] Other parameters of the creator
  # @return [Aspera::OAuth::Jwt] Token creator with the token endpoint
  def creator(**creator_params)
    described_class.new(private_key_obj: private_key, payload: payload, base_url: token_endpoint_url, **creator_params)
  end

  # @return [Hash] Claims of the JWT of the last token request, signature checked with the public key
  def sent_claims
    expect(token_requests.last[:body]['grant_type']).to(eq(described_class::GRANT_TYPE))
    JWT.decode(token_requests.last[:body]['assertion'], private_key.public_key, true, algorithm: 'RS256').first
  end

  it 'sends a JWT with the claims of the payload, scope in the JWT only' do
    creator(max_lifetime_sec: 3600).token
    expect(token_requests.size).to(eq(1))
    expect(token_requests.first[:body].keys).to(contain_exactly('grant_type', 'assertion'))
    expect(sent_claims).to(include(payload.transform_keys(&:to_s)))
  end

  it 'sends the client secret given, in one way, unless told not to' do
    secret = SecureRandom.alphanumeric(16)
    params = {client_id: 'client', client_secret: secret}
    creator(params: params).token
    creator(params: params.merge(client_id: 'other'), include_secret: false).token
    creator(params: params.merge(client_id: 'basic'), auth: {type: :basic, username: 'basic', password: secret}).token
    expect(token_requests.map { |request| request[:body].slice('client_id', 'client_secret') })
      .to(eq([params.transform_keys(&:to_s), {'client_id' => 'other'}, {'client_id' => 'basic'}]))
    expect(token_requests.map { |request| request[:authorization].nil? }).to(eq([true, true, false]))
  end

  it 'limits the lifetime of the JWT with max_lifetime_sec' do
    creator(max_lifetime_sec: 3600).token
    claims = sent_claims
    expect(claims['exp'] - claims['iat']).to(be <= 3600)
    expect(claims['exp']).to(be > Time.now.to_i)
  end

  it 'keeps the default lifetime of the JWT without max_lifetime_sec' do
    creator.token
    claims = sent_claims
    parameters = Aspera::OAuth::Factory.instance.parameters
    expect(claims['exp'] - claims['iat']).to(eq(parameters[:jwt_expiry_offset_sec] + parameters[:jwt_accepted_offset_sec] - 1))
  end

  it 'has a token for each scope of the payload' do
    creator.token
    payload[:scope] = 'https://www.googleapis.com/auth/gmail.send'
    creator.token
    creator.token
    expect(token_requests.size).to(eq(2))
    expect(token_store.data.size).to(eq(2))
  end

  it 'identifies the token of a payload without scope by its subject' do
    payload.delete(:scope)
    expect(creator.instance_variable_get(:@cached_for)).to(include(grant: :jwt, ids: ['sender@example.com']))
  end
end
