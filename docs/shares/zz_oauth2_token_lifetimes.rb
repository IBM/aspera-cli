# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# ADDITIVE PATCH for Aspera Shares (Rails 8.1): no existing file is modified.
# Temporary fix until Shares has different lifetimes for the OAuth2 access token and refresh token.
# Install as <shares_rails_root>/config/initializers/zz_oauth2_token_lifetimes.rb and restart:
#   cp zz_oauth2_token_lifetimes.rb /opt/aspera/shares/u/shares/config/initializers/
#   systemctl restart aspera-shares
# Uninstall: delete the file and restart.
# The file is not part of the package: it stays after an upgrade of Shares.
# It does nothing if Oauth2Token::EXPIRATION_WINDOW no longer exists (Shares changed, fix probably included).
#
# Shares gives an access token and a refresh token (POST /auth/oauth2/token) that both expire 24 hours after the login
# or the last refresh (Oauth2Token::EXPIRATION_WINDOW): when the access token expires, the refresh token is expired too,
# and the client must log in again.
# With this patch:
# - access token: ACCESS_TOKEN_LIFETIME, returned in expires_in
# - refresh token: REFRESH_TOKEN_LIFETIME from the login or the last refresh, returned in refresh_expires_in (as Keycloak).
#   A refresh replaces the token pair: the session lasts as long as the client refreshes within this lifetime.
# It applies to all the OAuth2 clients of Shares: a client that does not refresh its token logs in again after ACCESS_TOKEN_LIFETIME.
# Oauth2Token.access_token_lifetime and Oauth2Token.refresh_token_lifetime give the lifetimes (used by zz_saml_cli_relay_state.rb).
# Models are loaded after the initializers: the class is patched in to_prepare (reopening it here would define another class).
module Oauth2TokenLifetimes
  ACCESS_TOKEN_LIFETIME = 1.hour
  REFRESH_TOKEN_LIFETIME = 15.days

  # Instance methods of Oauth2Token (expired? uses expires_at)
  def expires_at
    created_at + ACCESS_TOKEN_LIFETIME
  end

  def as_json(options = {})
    super.merge(expires_in: ACCESS_TOKEN_LIFETIME.to_i, refresh_expires_in: REFRESH_TOKEN_LIFETIME.to_i)
  end

  # Class methods of Oauth2Token
  module ClassMethods
    def access_token_lifetime
      ACCESS_TOKEN_LIFETIME
    end

    def refresh_token_lifetime
      REFRESH_TOKEN_LIFETIME
    end

    # Same as Shares, with the lifetime of the refresh token
    def replacement_token_for(refresh_token)
      token = where(refresh_token: refresh_token)
                .where('created_at > ?', REFRESH_TOKEN_LIFETIME.ago)
                .first

      return unless token

      user = token.user
      token.delete

      create(user: user)
    end
  end
end

Rails.application.config.to_prepare do
  if !Oauth2Token.const_defined?(:EXPIRATION_WINDOW, false)
    Rails.logger.warn('zz_oauth2_token_lifetimes: not applied, Oauth2Token changed (fix included?): remove this file')
  elsif !(Oauth2Token <= Oauth2TokenLifetimes)
    Oauth2Token.prepend(Oauth2TokenLifetimes)
    Oauth2Token.singleton_class.prepend(Oauth2TokenLifetimes::ClassMethods)
    Rails.logger.info("zz_oauth2_token_lifetimes: OAuth2 access token #{Oauth2TokenLifetimes::ACCESS_TOKEN_LIFETIME.inspect}, refresh token #{Oauth2TokenLifetimes::REFRESH_TOKEN_LIFETIME.inspect}")
  end
end
