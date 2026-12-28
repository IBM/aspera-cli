# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/secret/hider'
require_relative '../../lib/aspera/environment'
require 'bundler/setup'
require 'base64'
require 'securerandom'

RSpec.describe(Aspera::Secret::Hider) do
  let(:hider) { described_class.instance }
  let(:formatter) { hider.log_formatter(proc { |_s, _d, _p, m| m }) }
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(12) }
  let(:other) { SecureRandom.alphanumeric(12) }

  # The placeholder depends on Unicode support: tests use the Unicode one, unless stated otherwise
  around do |example|
    Aspera::Environment.unicode = true
    example.run
  ensure
    Aspera::Environment.unicode = nil
  end

  def log(msg)
    formatter.call('DEBUG', nil, nil, msg)
  end

  it 'uses an ASCII placeholder when Unicode is not supported' do
    Aspera::Environment.unicode = false
    expect(log(%Q({"password":"#{secret}"}))).to(eq('{"password":"***"}'))
    expect(hider.hidden_copy({'password' => secret})).to(eq({'password' => '***'}))
    hider.add_secret_values(secret)
    expect(hider.hidden_copy("a #{secret} b")).to(eq('a *** b'))
  end

  describe '#log_formatter' do
    after { hider.log_secrets = false }

    it 'hides JSON values' do
      expect(log(%Q({"password":"#{secret}"}))).to(eq('{"password":"🔑"}'))
    end

    it 'hides whole JSON value with escaped quote' do
      expect(log(%Q({"password":"#{secret}\\"#{other}"}))).to(eq('{"password":"🔑"}'))
    end

    it 'hides Ruby 3.4+ inspect with string keys' do
      expect(log({'password' => secret}.inspect)).not_to(include(secret))
    end

    it 'hides Ruby 3.4+ inspect with symbol keys' do
      # literal: `inspect` of Ruby < 3.4 gives legacy format
      expect(log(%Q({user: "john", password: "#{secret}"}))).to(eq('{user: "john", password: "🔑"}'))
    end

    it 'hides legacy Ruby inspect' do
      expect(log(%Q({"password"=>"#{secret}", :token=>"#{other}"}))).to(eq('{"password"=>"🔑", :token=>"🔑"}'))
    end

    it 'hides ascp env var in middle and at end of line' do
      expect(log("exec: ASPERA_SCP_PASS=#{secret} ascp")).to(eq('exec: ASPERA_SCP_PASS=🔑 ascp'))
      expect(log("exec: ASPERA_SCP_PASS=#{secret}\nnext")).to(eq("exec: ASPERA_SCP_PASS=🔑\nnext"))
    end

    it 'hides logged data case-insensitively' do
      expect(log("password: #{secret}")).to(eq('password: 🔑'))
      expect(log("Password: #{secret}")).to(eq('Password: 🔑'))
    end

    it 'hides secrets in URL query parameters' do
      expect(log(%Q("POST /processing/x.sh?token=#{secret} HTTP/1.1" 200))).to(eq('"POST /processing/x.sh?token=🔑 HTTP/1.1" 200'))
      # OAuth authorization code: name does not denote a secret, but in a URL query it is a credential
      expect(log(%Q("GET /cb?code=#{other}&client_secret=#{secret}&state=1 HTTP/1.1" 200))).to(eq('"GET /cb?code=🔑&client_secret=🔑&state=1 HTTP/1.1" 200'))
      text = 'URI=https://host/authorize?response_type=code&code_challenge=c1&state=1'
      expect(log(text)).to(eq(text))
    end

    it 'shows the values of keys that are not secrets, as secret? does, and hides the others' do
      # e.g. dump of an OAuth token response, Ruby inspect (legacy and 3.4+, after text), Struct, URL query, logged data
      expect(log(%Q({\n  "access_token": "#{secret}",\n  "token_type": "bearer",\n  "access_key": "#{other}"\n})))
        .to(eq(%Q({\n  "access_token": "🔑",\n  "token_type": "bearer",\n  "access_key": "#{other}"\n})))
      expect(log(%Q({"token_type"=>"bearer", :access_key=>"#{other}", "client_secret"=>"#{secret}"}))).to(eq(%Q({"token_type"=>"bearer", :access_key=>"#{other}", "client_secret"=>"🔑"})))
      expect(log(%Q(data: {token_type: "bearer", public_key: "#{other}", refresh_token: "#{secret}"}))).to(eq(%Q(data: {token_type: "bearer", public_key: "#{other}", refresh_token: "🔑"})))
      expect(log(%Q(#<struct fallback_private_key="#{other}", secret="#{secret}">))).to(eq(%Q(#<struct fallback_private_key="#{other}", secret="🔑">)))
      expect(log("GET https://host/?access_key=#{other}&token_type=bearer&token=#{secret}")).to(eq("GET https://host/?access_key=#{other}&token_type=bearer&token=🔑"))
      expect(log("data: access_key: #{other}")).to(eq("data: access_key: #{other}"))
      # The value of a key that is not a secret may contain a secret
      expect(log("data: access_key: #{other},password:#{secret}")).to(eq("data: access_key: #{other},password:🔑"))
      # Not a false positive: the whole name is checked
      expect(log(%Q({"my-access_key":"#{secret}","token_types":"#{other}"}))).to(eq('{"my-access_key":"🔑","token_types":"🔑"}'))
    end

    it 'hides rendered Ruby Struct and object' do
      expect(log(%Q(#<struct O user="john", password="#{secret}">))).to(eq('#<struct O user="john", password="🔑">'))
      expect(log(%Q(#<C:0x0001 @user="john", @password="#{secret}">))).to(eq('#<C:0x0001 @user="john", @password="🔑">'))
    end

    it 'hides get/set options' do
      expect(log("get password=#{secret}")).to(eq('get password=🔑'))
    end

    it 'hides private keys' do
      pem = "-----BEGIN RSA PRIVATE KEY-----\n#{secret}\n-----END RSA PRIVATE KEY-----\n"
      expect(log("a #{pem}b")).to(eq('a -----BEGIN RSA PRIVATE KEY-----🔑-----END RSA PRIVATE KEY-----b'))
    end

    it 'hides private keys of all kinds, not public keys' do
      ['PRIVATE', 'EC PRIVATE', 'ENCRYPTED PRIVATE', 'OPENSSH PRIVATE'].each do |kind|
        expect(log("-----BEGIN #{kind} KEY-----\n#{secret}\n-----END #{kind} KEY-----\n")).not_to(include(secret))
      end
      ['PUBLIC', 'RSA PUBLIC'].each do |kind|
        pem = "-----BEGIN #{kind} KEY-----\n#{other}\n-----END #{kind} KEY-----\n"
        expect(log(pem)).to(include(other))
        expect(hider.hide_secrets_in_string(pem)).to(include(other))
      end
    end

    it 'hides secrets in exception messages' do
      out = hider.log_formatter(nil).call('ERROR', Time.now, 'test', RuntimeError.new(%Q({"password":"#{secret}"})))
      expect(out).not_to(include(secret))
    end

    it 'shows secrets when log_secrets is set' do
      hider.log_secrets = true
      expect(log(%Q({"password":"#{secret}"}))).to(include(secret))
    end
  end

  describe 'encodings' do
    # Latin-1, and the encoding of a file read with LC_ALL=C
    %w[ISO-8859-1 US-ASCII].each do |encoding|
      it "hides a secret that is not valid UTF-8, read as #{encoding}, also in a text that is not" do
        value = "é#{secret}".encode('ISO-8859-1').force_encoding(encoding)
        hider.add_secret_values(value)
        [value, "a #{value} b".b, "a é#{secret} b"].each do |text|
          expect(hider.hide_secrets_in_log(text)).not_to(include(secret))
        end
        expect(value.encoding.to_s).to(eq(encoding))
      end
    end
  end

  describe '#hide_secrets_in_string' do
    it 'hides only private keys by default' do
      expect(hider.hide_secrets_in_string(%Q({"password":"#{secret}"}))).to(include(secret))
      expect(hider.hide_secrets_in_string("-----BEGIN PRIVATE KEY-----\n#{other}\n-----END PRIVATE KEY-----")).not_to(include(other))
    end

    it 'hides all secrets with all: true' do
      expect(hider.hide_secrets_in_string(%Q({"password":"#{secret}"}), all: true)).not_to(include(secret))
    end

    it 'keeps end of line and following lines after a logged secret' do
      expect(hider.hide_secrets_in_string("a --secret=#{secret}\nnext\n", all: true)).to(eq("a --secret=🔑\nnext\n"))
    end

    it 'hides the value of the last key of a word, and of a key with a long name' do
      expect(hider.hide_secrets_in_string("token:token: #{secret}", all: true)).to(eq('token:token: 🔑'))
      expect(hider.hide_secrets_in_string("?a?access_key=?token=#{secret}#a", all: true)).to(eq('?a?access_key=?token=🔑#a'))
      name = "#{'a b' * 100}_token"
      expect(hider.hide_secrets_in_string(%Q({"#{name}":"#{secret}"}), all: true)).to(eq(%Q({"#{name}":"🔑"})))
    end

    # The text may come from a client of `mcp server` or from a remote server.
    # CPU time, not elapsed time: about 0.1 second for a time linear in the size of the text, minutes (or a stack overflow) if it grows with its square
    {
      'a quote, then names of secrets'                       => ['"', 'token', ''],
      'a quote, then names of secrets with spaces'           => ['"', 'token ', ''],
      'the name of a secret, then spaces'                    => ['"token', ' ', ''],
      'keys without value'                                   => ['', ':token', ' "'],
      'a key, then separators'                               => ['token', ':', '"'],
      'keys that are not secrets, in logged data'            => ['', 'access_key=', 'abcde'],
      'keys that are not secrets, in the query of a URL'     => ['', '?access_key=', 'abcde'],
      'many question marks, without key'                     => ['?token', '?', ''],
      'keys that are not secrets, with characters not ASCII' => ['é', '"token_type":"a",', '']
    }.each do |title, (first, repeated, last)|
      it "reads a long text in a time linear in its size: #{title}" do
        text = "#{first}#{repeated * (200_000 / repeated.length)}#{last}"
        timeout = Regexp.timeout
        # Stops the example if the time is not linear
        Regexp.timeout = 20
        start = Process.times.utime
        expect(hider.hide_secrets_in_string(text, all: true).length).to(be <= text.length)
        expect(Process.times.utime - start).to(be < 5)
      ensure
        Regexp.timeout = timeout
      end
    end
  end

  describe '#secret?' do
    it 'matches keys case-insensitively' do
      expect(hider.secret?('Password', secret)).to(be(true))
      expect(hider.secret?('API_KEY', secret)).to(be(true))
      expect(hider.secret?(:token, secret)).to(be(true))
      # e.g. in the context of a Faspex 5 public link, header `Passcode`
      expect(hider.secret?('passcode', secret)).to(be(true))
      expect(hider.secret?('Passcode', secret)).to(be(true))
    end

    it 'ignores false positives and non-string values' do
      expect(hider.secret?('access_key', secret)).to(be(false))
      expect(hider.secret?('Access_Key', secret)).to(be(false))
      expect(hider.secret?('password', true)).to(be(false))
      expect(hider.secret?('username', secret)).to(be(false))
      expect(hider.secret?('public_key', secret)).to(be(false))
      expect(hider.secret?('token_type', 'Bearer')).to(be(false))
      expect(hider.secret?('token_file', '/run/vault/token')).to(be(false))
      expect(hider.secret?('Secret_ID_File', '/etc/vault/secret_id')).to(be(false))
    end

    it 'matches additional exact keys' do
      expect(hider.secret?('dsa', secret)).to(be(false))
      # The instance is shared: other specs may have added keys before (e.g. `api_key` of the transferd service)
      keys = hider.instance_variable_get(:@additional_keys)
      expect do
        hider.add_secret_keys(%i[dsa])
        hider.add_secret_keys(%i[dsa])
      end.to(change(keys, :size).by(1))
      expect(hider.secret?('dsa', secret)).to(be(true))
    end
  end

  describe '#add_secret_values' do
    it 'hides a declared value in logs, strings and structures' do
      hider.add_secret_values(secret)
      expect(log("got: #{secret} end")).to(eq('got: 🔑 end'))
      expect(hider.hide_secrets_in_string("Bearer #{secret}")).to(eq('Bearer 🔑'))
      expect(hider.hidden_copy({'a' => ["x #{secret} y", 1], 'b' => {'c' => secret}})).to(eq({'a' => ['x 🔑 y', 1], 'b' => {'c' => '🔑'}}))
    end

    it 'hides escaped forms of a declared value' do
      value = "#{secret}\"/ &#{other}"
      hider.add_secret_values(value)
      expect(log(JSON.generate({'v' => value}))).to(eq('{"v":"🔑"}'))
      expect(log("?q=#{URI.encode_www_form_component(value)}&r=1")).to(eq('?q=🔑&r=1'))
      expect(log(value.inspect)).to(eq('"🔑"'))
    end

    it 'hides a short value only as a whole string' do
      short = SecureRandom.alphanumeric(6)
      hider.add_secret_values(short)
      expect(hider.hidden_copy(short)).to(eq('🔑'))
      expect(hider.hidden_copy("x#{short}y")).to(eq("x#{short}y"))
    end

    it 'hides a short value also as a word in a text, with short_in_text' do
      short = SecureRandom.alphanumeric(6)
      hider.add_secret_values(short, "#{short}-#{other}")
      expect(hider.hidden_copy("no such preset: #{short}")).to(eq("no such preset: #{short}"))
      expect(hider.hidden_copy("no such preset: #{short}", short_in_text: true)).to(eq('no such preset: 🔑'))
      expect(hider.hidden_copy({"a_#{short}" => ["#{short}.b", "x#{short}y", "1#{short}"]}, short_in_text: true))
        .to(eq({'a_🔑' => ['🔑.b', "x#{short}y", "1#{short}"]}))
      # A long value that contains a short one is hidden whole
      expect(hider.hidden_copy("a #{short}-#{other} b", short_in_text: true)).to(eq('a 🔑 b'))
    end

    it 'hides the longest declared value first' do
      hider.add_secret_values(secret, "#{secret}#{other}")
      expect(hider.hidden_copy("a #{secret}#{other} b")).to(eq('a 🔑 b'))
    end

    it 'ignores empty and non-string values' do
      expect { hider.add_secret_values('', nil, 12_345_678, true) }.not_to(change { hider.hidden_copy('') })
    end
  end

  describe '#add_secrets_in' do
    it 'declares values found by key name' do
      hider.add_secrets_in({'list' => [{'remote_password' => secret, 'remote_user' => other}]})
      expect(hider.hidden_copy("#{secret} #{other}")).to(eq("🔑 #{other}"))
    end

    it 'declares the secrets of a structure encoded in base64 JSON in a URL query, and the encoded value, not the rest of the URL' do
      # e.g. context of a Faspex 5 public link: base64 with padding, URL-encoded
      encoded = Base64.strict_encode64(JSON.generate({'type' => 'received_package', 'id' => '1', 'passcode' => secret}))
      url = "https://host/aspera/faspex/public/package?context=#{URI.encode_www_form_component(encoded)}&lang=fr"
      hider.add_secrets_in({'url' => url})
      expect(hider.hidden_copy(url)).to(eq('https://host/aspera/faspex/public/package?context=🔑&lang=fr'))
      expect(hider.hidden_copy("state=#{encoded}: #{secret}")).to(eq('state=🔑: 🔑'))
      # URL-safe base64, not URL-encoded
      encoded = Base64.urlsafe_encode64(JSON.generate({'passcode' => other}))
      hider.add_secrets_in("https://host/?a=1&context=#{encoded}")
      expect(hider.hidden_copy("#{encoded} #{other}")).to(eq('🔑 🔑'))
    end

    it 'does not declare a query value that is not a structure with a secret' do
      # e.g. context of a list of contacts of Faspex 5, structure without secret, not a structure, invalid URL encoding
      ['packages', Base64.strict_encode64(JSON.generate({'type' => other})), Base64.strict_encode64(other * 2), "#{other}%ZZ#{other}"].each do |value|
        url = "https://host/contacts?context=#{value}"
        hider.add_secrets_in(url)
        expect(hider.hidden_copy(url)).to(eq(url))
      end
    end
  end

  describe '#add_named_secrets' do
    it 'declares the whole value for a secret name, else values found by key name' do
      nested = SecureRandom.alphanumeric(12)
      hider.add_named_secrets(:vault_password, secret)
      hider.add_named_secrets('vault', {'password' => nested, 'name' => other})
      expect(hider.hidden_copy("#{secret} #{nested} #{other}")).to(eq("🔑 🔑 #{other}"))
    end

    it 'does not declare a boolean value given as text' do
      hider.add_named_secrets(:cache_tokens, 'no')
      expect(hider.hidden_copy('no')).to(eq('no'))
    end
  end

  describe '#hidden_copy' do
    it 'hides secrets in arrays nested in hashes, without modifying them' do
      data = {'items' => [{'name' => 'a', 'password' => secret}], 'sub' => {'Token' => other}}
      original = Marshal.load(Marshal.dump(data))
      expect(hider.hidden_copy(data)).to(eq({'items' => [{'name' => 'a', 'password' => '🔑'}], 'sub' => {'Token' => '🔑'}}))
      expect(data).to(eq(original))
    end

    it 'hides declared values in key names' do
      hider.add_secret_values(secret)
      expect(hider.hidden_copy({secret => 'a', "x #{secret}" => 1, other: 2})).to(eq({'🔑' => 'a', 'x 🔑' => 1, other: 2}))
      expect(hider.contains_secret?({'a' => {secret => 1}})).to(be(true))
    end

    it 'hides a number under a name that is the name of a secret, not of a property of a secret' do
      number = SecureRandom.random_number(10**8)
      expect(hider.hidden_copy({'password' => number, 'n' => [{api_key: 1.5}], 'token_lifetime' => 3600, 'password_enabled' => true, 'token' => nil}))
        .to(eq({'password' => '🔑', 'n' => [{api_key: '🔑'}], 'token_lifetime' => 3600, 'password_enabled' => true, 'token' => nil}))
    end

    it 'hides secrets in a Struct, without modifying it' do
      data = Struct.new(:user, :password).new('a', secret)
      expect(hider.hidden_copy(data).to_a).to(eq(['a', '🔑']))
      expect(data.password).to(eq(secret))
    end

    it 'hides secrets by key name in structures serialized in strings, with serialized' do
      json = JSON.generate({'access_token' => secret, 'token_type' => 'bearer', 'expires_in' => 3600, 'id_token' => other})
      expect(hider.hidden_copy(json)).to(eq(json))
      expect(hider.hidden_copy(json, serialized: true)).to(eq('{"access_token":"🔑","token_type":"bearer","expires_in":3600,"id_token":"🔑"}'))
      expect(hider.hidden_copy(%Q({\n  "password": "#{secret}\\"#{other}"\n}), serialized: true)).to(eq(%Q({\n  "password": "🔑"\n})))
      expect(hider.hidden_copy("client_secret=#{secret}&client_id=app&refresh_token=#{other}", serialized: true)).to(eq('client_secret=🔑&client_id=app&refresh_token=🔑'))
      expect(hider.hidden_copy({'url' => "https://host/cb?state=1&api%5Fkey=#{secret}"}, serialized: true)).to(eq({'url' => 'https://host/cb?state=1&api%5Fkey=🔑'}))
    end

    it 'hides secrets by key name in binary data, e.g. raw HTTP body with non-ASCII characters' do
      expect(hider.hide_serialized_secrets(%Q({"name":"é","password":"#{secret}"}).b)).to(eq('{"name":"é","password":"🔑"}'))
      # not UTF-8: processed as bytes
      expect(hider.hide_serialized_secrets("#{[0xFF].pack('C')}password=#{secret}".b)).to(eq("#{[0xFF].pack('C')}password=#{'🔑'.b}".b))
      # no secret: same string
      body = %Q({"name":"é"}).b
      expect(hider.hide_serialized_secrets(body)).to(be(body))
    end
  end

  describe '#hide_serialized_secrets' do
    it 'hides the OAuth credentials of a form or URL query, though their names do not denote a secret' do
      expect(hider.hide_serialized_secrets("https://host/cb?code=#{secret}&state=s1")).to(eq('https://host/cb?code=🔑&state=s1'))
      expect(hider.hide_serialized_secrets("grant_type=authorization_code&code=#{secret}&code_verifier=#{other}")).to(eq('grant_type=authorization_code&code=🔑&code_verifier=🔑'))
      expect(hider.hide_serialized_secrets("grant_type=jwt&assertion=#{secret}")).to(eq('grant_type=jwt&assertion=🔑'))
      # e.g. body of a redirect
      expect(hider.hide_serialized_secrets(%Q(<a href="https://host/cb?code=#{secret}&amp;state=s1">))).to(eq('<a href="https://host/cb?code=🔑&amp;state=s1">'))
      # not secrets: other keys of the query, and in JSON (e.g. code of an error)
      text = %Q(?response_type=code&code_challenge=c1&country_code=fr {"code":"not_found"})
      expect(hider.hide_serialized_secrets(text)).to(be(text))
    end

    it 'hides a structure encoded in base64 JSON with a secret in a URL query, without declaring it' do
      # e.g. access URL of a Faspex 5 invitation in an API response: base64 with padding, URL-encoded or not, also in JSON with `&` escaped (Go)
      encoded = Base64.strict_encode64(JSON.generate({'type' => 'external_upload_to_user', 'id' => '1', 'passcode' => secret}))
      [URI.encode_www_form_component(encoded), encoded].each do |value|
        url = "https://host/aspera/faspex/public/send?context=#{value}&lang=en"
        expect(hider.hide_serialized_secrets(url)).to(eq('https://host/aspera/faspex/public/send?context=🔑&lang=en'))
        expect(hider.hide_serialized_secrets(%Q({"access_url":"#{url.gsub('&') { '\u0026' }}"})))
          .to(eq('{"access_url":"https://host/aspera/faspex/public/send?context=🔑\u0026lang=en"}'))
        expect(hider.hidden_copy({'access_url' => url}, serialized: true)).to(eq({'access_url' => 'https://host/aspera/faspex/public/send?context=🔑&lang=en'}))
        # Not declared: shown in results
        expect(hider.hidden_copy({'access_url' => url})).to(eq({'access_url' => url}))
      end
      # Not a structure with a secret: same string (values shorter than a token of a URL, see `url_token?`)
      text = "https://host/contacts?context=#{Base64.strict_encode64(JSON.generate({'type' => other}))}&a=#{Base64.strict_encode64(other)}"
      expect(hider.hide_serialized_secrets(text)).to(be(text))
    end

    it 'hides the values of cookies in HTTP headers, and shows their names and attributes' do
      request = "GET / HTTP/1.1\r\nHost: host\r\nCookie: aoc.token=#{secret}; lang=#{other}\r\n\r\n"
      expect(hider.hide_serialized_secrets(request)).to(eq("GET / HTTP/1.1\r\nHost: host\r\nCookie: aoc.token=🔑; lang=🔑\r\n\r\n"))
      expect(hider.hide_serialized_secrets("set-cookie: session_id=#{secret}; Path=/; Max-Age=60; HttpOnly\r\n")).to(eq("set-cookie: session_id=🔑; Path=/; Max-Age=60; HttpOnly\r\n"))
      expect(hider.hide_serialized_secrets("Set-Cookie: #{other}=#{secret}".b)).to(eq("Set-Cookie: #{other}=🔑"))
      # not a header: e.g. cookie of a transfer spec
      text = %Q({"cookie":"aspera.sync"} cookie: a=b)
      expect(hider.hide_serialized_secrets(text)).to(be(text))
    end

    it 'hides the parts of the URLs of a text that look like tokens, e.g. the token and signature of a signed link in an HTML page' do
      # Fictitious signed link: `.../Xb.<TOKEN>/.../XZ.<SIGNATURE>/<FILE>`, mixed case and digits
      token = "#{SecureRandom.urlsafe_base64(42)}x7Q"
      signature = "#{SecureRandom.alphanumeric(29)}a1B"
      file = 'Product_Server_V4.4.x_for_Linux.pdf'
      link = "https://dl.example.com/sdfdl/v2/sar/Xa.2/Xb.#{token}/Xc.CM/OS/#{file}/Xd./Xg.14170963/XZ.#{signature}/#{file}"
      html = %Q(<ul>\n<li><a class="link" href="#{link}">#{file} (296.93 MB)</a></li>\n</ul>)
      expect(hider.hide_serialized_secrets(html)).to(eq(html.sub("Xb.#{token}", '🔑').sub("XZ.#{signature}", '🔑')))
      # Ends of a URL: quote, parenthesis, `<`, escaped quote of a dump, space
      [%Q('#{link}'), "(#{link})", "<#{link}>", %Q(href=\\"#{link}\\"), "see #{link} now"].each do |text|
        hidden = hider.hide_serialized_secrets(text)
        expect(hidden).not_to(include(token, signature))
        expect(hidden).to(include('https://dl.example.com/sdfdl/v2/sar/Xa.2/🔑/Xc.CM/', "/Xg.14170963/🔑/#{file}"))
      end
    end

    it 'finds the URLs of a large text in linear time: long words, many schemes without URL, a scheme longer than 32 characters' do
      token = "#{SecureRandom.urlsafe_base64(42)}x7Q"
      link = "https://dl.example.com/d/Xb.#{token}/file.pdf"
      # JRuby is slower (1.7 s seen in CI); a search in quadratic time takes much longer than both limits
      max_seconds = defined?(JRUBY_VERSION) ? 5 : 1
      # Time of this process only, not of the others of the computer: JRuby does not have it
      clock = defined?(Process::CLOCK_PROCESS_CPUTIME_ID) ? Process::CLOCK_PROCESS_CPUTIME_ID : Process::CLOCK_MONOTONIC
      [
        'a.a-a+' * 180_000, 'a://' * 270_000, "#{'a' * 1_048_576}://x", "#{'a' * 33}://host/#{token}", ' ://x (://) é://x 1a://x',
        # many `://` not after a scheme, in what would be the rest of a URL: the rest is not read again at each one
        '1://' * 270_000, '-a://' * 210_000
      ].each do |text|
        started = Process.clock_gettime(clock)
        expect(hider.hide_serialized_secrets(text)).to(be(text))
        text = "#{text} #{link}"
        expect(hider.hide_serialized_secrets(text)).to(eq(text.sub("Xb.#{token}", '🔑')))
        expect(Process.clock_gettime(clock) - started).to(be < max_seconds)
      end
    end

    it 'keeps ordinary URLs of a text: names with words (also URL-encoded), identifiers in hexadecimal, and a token outside a URL' do
      text = <<~TEXT
        <a href="https://www.example.com/fixes/selectFixes?parent=ibm%2FOther%20software&amp;product=ibm%2FOther%20software%2FProduct%20Server%20V4">
        (https://host/docs/Product_High_Speed_Server_V4.4.x_for_Linux.pdf) https://host/files/#{SecureRandom.uuid}/report.pdf?version=2
        id: #{SecureRandom.alphanumeric(40)}
      TEXT
      expect(hider.hide_serialized_secrets(text)).to(be(text))
    end
  end

  describe '#hide_serialized_secrets with XML' do
    it 'hides the text of an element whose name denotes a secret' do
      # e.g. answer of COS to `faspConnectionInfo`
      xml = %Q(<?xml version="1.0" encoding="UTF-8"?><FASPConnectionInfo><AccessKey><Id>id1</Id><Secret>#{secret}</Secret></AccessKey><ATSEndpoint>https://ats.example.com</ATSEndpoint></FASPConnectionInfo>)
      expect(hider.hide_serialized_secrets(xml)).to(eq(xml.sub(secret, '🔑')))
      expect(hider.hide_serialized_secrets(%Q(<Token type="t">#{secret}</Token>))).to(eq('<Token type="t">🔑</Token>'))
      expect(hider.serialized_secret_ranges(xml.b).map { |r| xml.b.byteslice(r) }).to(eq([secret]))
    end

    it 'keeps other elements, also a key of an object' do
      xml = '<ListBucketResult><Name>b1</Name><Contents><Key>my_key</Key><Size>3</Size></Contents><Code>NoSuchKey</Code></ListBucketResult>'
      expect(hider.hide_serialized_secrets(xml)).to(be(xml))
    end

    it 'is fast on an adversarial text' do
      text = "<a #{'<a x' * 100_000}"
      start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      hider.hide_serialized_secrets(text)
      hider.hide_serialized_secrets("<secret>#{'x' * 200_000}")
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - start).to(be < 1)
    end
  end

  describe '#serialized_secret_ranges' do
    it 'gives the ranges of bytes of the secrets, as hidden by hide_serialized_secrets' do
      text = %Q({"name":"é","password":"#{secret}"} ?code=#{other}&state=s1)
      ranges = hider.serialized_secret_ranges(text.b)
      expect(ranges.map { |r| text.b.byteslice(r) }).to(eq([secret, other]))
      expect(hider.serialized_secret_ranges('{"name":"n1"}')).to(be_empty)
    end
  end

  describe '#url_tokens' do
    it 'finds the random-looking parts of a URL: segments of the path and values of the query' do
      # Fictitious signed URLs: `<TOKEN>` in the path, or in the query
      token = SecureRandom.urlsafe_base64(200)
      expect(hider.url_tokens("https://dl.example.com/d/1/#{token}/download")).to(eq([token]))
      expect(hider.url_tokens("/files/1?sig=#{token}&lang=en")).to(eq([token]))
      # Different characters, and the three kinds: random characters only do not always look like a token (about 1 in 250)
      characters = [*'c'..'z', *'C'..'Z', *'2'..'9']
      expect(hider.url_tokens("https://host/x/#{characters.sample(29, random: SecureRandom).join}a1B").size).to(eq(1))
      # A segment with a short prefix, e.g. the signature of a signed link: `XZ.<SIGNATURE>`
      signature = "#{characters.sample(29, random: SecureRandom).join}a1B"
      expect(hider.url_tokens("https://host/v2/Xg.14170963/XZ.#{signature}/file.pdf")).to(eq(["XZ.#{signature}"]))
    end

    it 'keeps ordinary parts: short ones, identifiers in hexadecimal, names with words, the host' do
      [
        "https://host/files/#{SecureRandom.uuid}/content", "https://host/blobs/#{SecureRandom.hex(32)}", 'https://host/files/report.pdf?version=2',
        'https://host/docs/the-quick-brown-fox-jumps-over-the-lazy-dog', 'https://a-very-long-bucket-name-for-tests.s3.us-east-1.amazonaws.com/f',
        'https://host/d/Product_High_Speed_Server_V4.4.x_for_Linux.pdf', 'https://host/f?product=ibm%2FOther%20software%2FProduct%20Server%20V4'
      ].each { |url| expect(hider.url_tokens(url)).to(be_empty, url) }
    end
  end

  describe '#contains_secret?' do
    it 'detects a secret by key name, or declared value, also nested' do
      expect(hider.contains_secret?({'a' => [{'password' => secret}]})).to(be(true)) # HashiCorpIgnore
      expect(hider.contains_secret?({'a' => ["x #{other} y", 1]})).to(be(false))
      hider.add_secret_values(other)
      expect(hider.contains_secret?({'a' => ["x #{other} y", 1]})).to(be(true))
      expect(hider.contains_secret?(other)).to(be(true))
      expect(hider.contains_secret?(12)).to(be(false))
    end
  end
end
