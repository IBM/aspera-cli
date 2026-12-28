# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Cli::Http option handling — no server, no config file needed.

require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/cli/http'
require 'tmpdir'
require 'fileutils'
require 'net/http'
require 'securerandom'

module Aspera
  module Cli
    RSpec.describe(Http) do
      let(:tmpdir) { Dir.mktmpdir('http_spec') }

      after { FileUtils.rm_rf(tmpdir) }

      # @return [String] path of a new folder containing one certificate file
      def cert_folder(name)
        folder = File.join(tmpdir, name)
        FileUtils.mkdir_p(folder)
        FileUtils.touch(File.join(folder, "#{name}.pem"))
        File.realpath(folder)
      end

      # @return [Http] http configuration bound to a parser with the given command line
      def build_http(argv)
        parser = Parser.new('test', argv)
        http = described_class.new
        described_class.declare_options(parser, target: http)
        parser.parse_options!
        http
      end

      describe 'option tls.trusted_certs' do
        it 'uses the given locations only' do
          folder = cert_folder('a')
          http = build_http(["--tls.trusted_certs=@json:[\"#{folder}\"]"])
          expect(http.trusted_cert_locations).to(eq([File.join(folder, 'a.pem')]))
        end

        it 'accepts a single location' do
          folder = cert_folder('a')
          expect(build_http(["--tls.trusted_certs=#{folder}"]).trusted_cert_locations).to(eq([File.join(folder, 'a.pem')]))
        end

        it 'is also set by deprecated option cert_stores' do
          folder = cert_folder('a')
          http = build_http(["--cert-stores=@json:[\"#{folder}\"]"])
          expect(http.trusted_cert_locations).to(eq([File.join(folder, 'a.pem')]))
        end

        it 'replaces previous locations' do
          http = described_class.new
          http.trusted_cert_locations = [cert_folder('a')]
          http.trusted_cert_locations = [cert_folder('b')]
          expect(http.trusted_cert_locations.map { |f| File.basename(f) }).to(eq(['b.pem']))
        end

        it 'uses system default when empty' do
          http = described_class.new
          default = http.trusted_cert_locations
          http.trusted_cert_locations = [cert_folder('a')]
          http.trusted_cert_locations = []
          expect(http.trusted_cert_locations).to(eq(default))
        end

        it 'adds system default with DEF' do
          http = described_class.new
          default = http.trusted_cert_locations
          folder = cert_folder('a')
          http.trusted_cert_locations = [folder, SpecialValues::DEF]
          expect(http.trusted_cert_locations).to(include(File.join(folder, 'a.pem')))
          expect(http.trusted_cert_locations).to(include(*default)) unless default.empty?
        end

        it 'raises for a missing location' do
          http = described_class.new
          expect { http.trusted_cert_locations = [File.join(tmpdir, 'missing')] }.to(raise_error(/No such file or folder/))
        end
      end

      describe 'option tls.ignore' do
        it 'ignores certificate only for given URLs' do
          http = build_http(['--tls.ignore=@json:["https://a.example.com:8443"]', '--tls.warn=no'])
          expect(http.ignore_cert?('a.example.com', 8443)).to(be(true))
          expect(http.ignore_cert?('a.example.com', 443)).to(be(false))
          expect(http.ignore_cert?('b.example.com', 8443)).to(be(false))
        end

        it 'accepts a single URL' do
          http = build_http(['--tls.ignore=https://a.example.com:8443', '--tls.warn=no'])
          expect(http.ignore_cert?('a.example.com', 8443)).to(be(true))
        end

        it 'is also set by deprecated options ignore_certificate and warn_insecure' do
          http = build_http(['--ignore-certificate=https://a.example.com:8443', '--warn-insecure=no'])
          expect(http.ignore_cert_host_port).to(eq(build_http(['--tls.ignore=https://a.example.com:8443']).ignore_cert_host_port))
          expect(http.warn_insecure).to(be(false))
        end

        it 'replaces previous URLs, and accepts empty list' do
          http = described_class.new
          http.ignore_cert_host_port = ['https://a.example.com']
          http.ignore_cert_host_port = ['https://b.example.com']
          expect(http.ignore_cert_host_port).to(eq([['b.example.com', 443]]))
          http.ignore_cert_host_port = []
          expect(http.ignore_cert_host_port).to(eq([]))
        end

        it 'rejects a non https URL' do
          http = described_class.new
          expect { http.ignore_cert_host_port = ['http://a.example.com'] }.to(raise_error(/Expecting https scheme/))
        end
      end

      describe 'option http' do
        around do |example|
          oauth = OAuth::Factory.instance.parameters
          saved_oauth = oauth.dup
          saved_sleep = Rest::Parameters.instance.retry_sleep
          saved_timeout = Rest::Parameters.instance.retry_on_timeout
          example.run
        ensure
          oauth.replace(saved_oauth)
          Rest::Parameters.instance.retry_sleep = saved_sleep
          Rest::Parameters.instance.retry_on_timeout = saved_timeout
        end

        it 'accepts durations as number of seconds or string' do
          http = build_http(['--http=@json:{"token_refresh_max_age":"12h","token_cache_max_age":86400,"retry_sleep":"2s","read_timeout":"1m 30s","open_timeout":"0.5"}'])
          expect(OAuth::Factory.instance.parameters).to(include(token_refresh_max_age: 43_200, token_cache_max_age: 86_400))
          expect(Rest::Parameters.instance.retry_sleep).to(eq(2))
          expect(http.session_options).to(eq('read_timeout' => 90, 'open_timeout' => 0.5))
        end

        it 'accepts a duration in dot notation' do
          build_http(['--http.token_refresh_max_age=1d'])
          expect(OAuth::Factory.instance.parameters[:token_refresh_max_age]).to(eq(86_400))
        end

        it 'rejects an invalid duration' do
          expect { build_http(['--http=@json:{"retry_sleep":"abc"}']) }.to(raise_error(BadArgument, /retry_sleep: Invalid duration: abc/))
        end

        it 'accepts an integer in SSL options' do
          saved = Aspera::SSL.extra_options
          build_http(['--http=@json:{"ssl_options":[0,"NO_TICKET"]}'])
          expect(Aspera::SSL.extra_options).to(eq(OpenSSL::SSL::OP_NO_TICKET))
        ensure
          Aspera::SSL.extra_options = saved
        end

        it 'rejects an unknown SSL option as a command line error' do
          expect { build_http(['--http=@json:{"ssl_options":["NO_SUCH_OPTION"]}']) }.to(raise_error(BadArgument, /Unknown ssl_option: OP_NO_SUCH_OPTION/))
        end

        it 'gives a key not in the schema to the Net::HTTP session' do
          http = build_http(['--http=@json:{"verify_hostname":false}'])
          expect(http.session_options).to(eq('verify_hostname' => false))
        end

        it 'does not set a callback of Rest::Parameters' do
          session_cb = Rest::Parameters.instance.session_cb
          http = build_http(['--http=@json:{"session_cb":"x"}'])
          expect(Rest::Parameters.instance.session_cb).to(equal(session_cb))
          expect(http.session_options).to(eq('session_cb' => 'x'))
        end

        it 'accepts a boolean for retry_on_timeout: true is GET' do
          build_http(['--http.retry_on_timeout=no'])
          expect(Rest::Parameters.instance.retry_on_timeout).to(be(false))
          build_http(['--http.retry_on_timeout=yes'])
          expect(Rest::Parameters.instance.retry_on_timeout).to(eq(%w[GET]))
        end

        it 'accepts a list of HTTP methods for retry_on_timeout' do
          build_http(['--http.retry_on_timeout=@list:,GET,POST'])
          expect(Rest::Parameters.instance.retry_on_timeout).to(eq(%w[GET POST]))
        end

        it 'rejects an unknown HTTP method in retry_on_timeout' do
          expect { build_http(['--http.retry_on_timeout=@list:,GET,FETCH']) }.to(raise_error(BadArgument, /retry_on_timeout/))
        end

        it 'rejects a folder separator in download_partial_suffix' do
          ['/../x', '\\..\\x'].each do |suffix|
            expect { build_http(["--http.download_partial_suffix=#{suffix}"]) }.to(raise_error(BadArgument, /download_partial_suffix/))
          end
        end
      end

      describe 'deprecated option http_options' do
        it 'sets the same state as option http, merged' do
          http = build_http(['--http-options=@json:{"read_timeout":10,"verify_hostname":false}', '--http.read_timeout=20'])
          expect(http.session_options).to(eq('read_timeout' => 20, 'verify_hostname' => false))
        end
      end

      describe 'option http, key proxy' do
        # Generated: no secret in the repository
        let(:password) { "#{SecureRandom.alphanumeric(12)}@:" }

        around do |example|
          saved = %w[no_proxy NO_PROXY].to_h { |name| [name, ENV.delete(name)] }
          example.run
        ensure
          saved.each { |name, value| value.nil? ? ENV.delete(name) : ENV[name] = value }
        end

        # @return [Net::HTTP] session configured by `http`, not started
        def session_of(http, host: 'server.example.com')
          session = Net::HTTP.new(host, 443)
          session.use_ssl = true
          http.update_session(session)
          session
        end

        it 'sets the proxy and its credentials on the session' do
          http = build_http(['--http.proxy.url=http://proxy.example.com:3128', '--http.proxy.username=user1', "--http.proxy.password=#{password}"])
          session = session_of(http)
          expect(session.proxy?).to(be(true))
          expect(session.proxy_from_env?).to(be(false))
          expect([session.proxy_address, session.proxy_port, session.proxy_user, session.proxy_pass]).to(eq(['proxy.example.com', 3128, 'user1', password]))
        end

        it 'refuses to send a password of the configuration to a proxy that is not in the configuration, at level high' do
          dns = instance_double(Resolv::DNS)
          allow(dns).to(receive(:each_address).and_yield(Resolv::IPv4.create('192.0.2.1')))
          allow(Resolv::DNS).to(receive(:open).and_yield(dns))
          argv = ['--http.proxy.url=http://proxy.example.com:3128', '--http.proxy.username=user1', "--http.proxy.password=#{password}"]
          by_url = build_http(argv)
          by_pac = build_http(argv.drop(1).push('--http.proxy.pac=function FindProxyForURL(url, host){return "PROXY pac.example.com:3128"}'))
          Security.instance.add_configured(password, key: 'password')
          Security.instance.options = {'level' => 'high'}
          [by_url, by_pac].each { |http| expect { session_of(http) }.to(raise_error(BadArgument, /auth.password: a secret of the configuration cannot be sent/)) }
          Security.instance.add_configured({'url' => 'http://proxy.example.com:3128', 'pac' => by_pac.proxy['pac']})
          [by_url, by_pac].each { |http| expect(session_of(http).proxy_pass).to(eq(password)) }
        end

        it 'hides the password in logs' do
          build_http(['--http.proxy.url=http://proxy.example.com:3128', "--http.proxy.password=#{password}"])
          expect(Secret::Hider.instance.hide_secrets_in_string("x #{password} x")).not_to(include(password))
        end

        it 'leaves the proxy of the environment when not configured' do
          session = session_of(build_http([]))
          expect(session.proxy_from_env?).to(be(true))
          expect(described_class.new.proxies('https://server.example.com')).to(be_nil)
        end

        it 'connects directly to a host of no_proxy' do
          ENV['no_proxy'] = 'server.example.com'
          http = build_http(['--http.proxy.url=http://proxy.example.com:3128'])
          expect(http.proxies('https://server.example.com')).to(eq([]))
          session = session_of(http)
          expect(session.proxy?).to(be(false))
          expect(session_of(http, host: 'other.example.com').proxy_address).to(eq('proxy.example.com'))
        end

        proxy_options = ['--http.proxy.url=http://proxy.example.com:3128', '--http-proxy=http://proxy.example.com:3128']

        # As `URI::Generic#find_proxy`, for environment variable `http_proxy`
        {
          'http://localhost:9091'              => '127.0.0.1',
          'http://127.0.0.1:33024'             => '127.0.0.1',
          'https://[::1]:9092'                 => '::1',
          'https://name-of-this-host.test:443' => '127.0.1.1'
        }.each do |url, address|
          it "connects directly to the local host: #{url}" do
            allow(IPSocket).to(receive(:getaddress).with(URI.parse(url).hostname).and_return(address))
            proxy_options.each do |option|
              http = build_http([option])
              expect(http.proxies(url)).to(eq([]))
              session = session_of(http, host: URI.parse(url).hostname)
              expect([session.proxy_from_env?, session.proxy?]).to(eq([false, false]))
            end
          end
        end

        it 'compares the address of the host with the networks of no_proxy' do
          ENV['no_proxy'] = '192.0.2.0/24'
          http = build_http(['--http.proxy.url=http://proxy.example.com:3128'])
          allow(IPSocket).to(receive(:getaddress).and_return('192.0.2.7'))
          expect(http.proxies('https://server.example.com')).to(eq([]))
          allow(IPSocket).to(receive(:getaddress).and_return('198.51.100.7'))
          expect(http.proxies('https://server.example.com').map(&:to_s)).to(eq(['http://proxy.example.com:3128']))
        end

        it 'uses the proxy for a host that only the proxy can resolve' do
          allow(IPSocket).to(receive(:getaddress).and_raise(SocketError))
          ENV['no_proxy'] = '192.0.2.0/24,other.example.com'
          http = build_http(['--http.proxy.url=http://proxy.example.com:3128'])
          expect(http.proxies('https://server.example.com').map(&:to_s)).to(eq(['http://proxy.example.com:3128']))
          expect(http.proxies('https://other.example.com')).to(eq([]))
        end

        it 'refuses credentials in the URL' do
          expect { build_http(["--http.proxy.url=http://user1:#{URI.encode_www_form_component(password)}@proxy.example.com:3128"]) }
            .to(raise_error(BadArgument, /credentials in http.proxy.username and http.proxy.password/))
        end

        it 'refuses a URL without scheme' do
          expect { build_http(['--http.proxy.url=proxy.example.com:3128']) }.to(raise_error(BadArgument, /Proxy URL: scheme/))
        end

        it 'refuses both url and pac' do
          expect { build_http(['--http.proxy.url=http://proxy.example.com:3128', '--http.proxy.pac=function FindProxyForURL(url, host){return "DIRECT"}']) }
            .to(raise_error(BadArgument, /url and pac are exclusive/))
        end

        it 'refuses an unknown key' do
          expect { build_http(['--http.proxy.port=3128']) }.to(raise_error(BadArgument, /proxy/))
        end

        it 'converts deprecated option http_proxy, with credentials' do
          http = build_http(["--http-proxy=http://user%401:#{URI.encode_www_form_component(password)}@proxy.example.com:3128"])
          expect(http.proxy).to(eq('url' => 'http://proxy.example.com:3128', 'username' => 'user@1', 'password' => password))
        end

        it 'converts deprecated options fpac and proxy_credentials' do
          pac = 'function FindProxyForURL(url, host){return "DIRECT"}'
          http = build_http(["--fpac=#{pac}", "--proxy-credentials=@json:[\"user1\",\"#{password}\"]"])
          expect(http.proxy).to(eq('pac' => pac, 'username' => 'user1', 'password' => password))
        end

        it 'refuses deprecated option proxy_credentials without two elements' do
          expect { build_http(['--proxy-credentials=@json:["user1"]']) }.to(raise_error(BadArgument, /two elements/))
        end
      end

      describe 'option tls.insecure' do
        it 'ignores certificate for any URL' do
          http = build_http(['--tls.insecure=yes', '--tls.warn=no'])
          expect(http.ignore_cert?('any.example.com', 443)).to(be(true))
        end

        it 'is also set by deprecated option insecure, with a warning' do
          allow(Log.log).to(receive(:warn))
          http = build_http(['--insecure=yes', '--warn-insecure=no'])
          expect(http.ignore_cert?('any.example.com', 443)).to(be(true))
          expect(Log.log).to(have_received(:warn).with('Option insecure is deprecated after 4.30.0: use --tls.insecure'))
        end

        it 'sets the default of a key given as null' do
          http = build_http(['--tls=@json:{"insecure":true,"warn":false}'])
          expect([http.insecure, http.warn_insecure]).to(eq([true, false]))
          http.tls = {'insecure' => nil, 'warn' => nil}
          expect([http.insecure, http.warn_insecure]).to(eq([false, true]))
        end

        it 'refuses an unknown key' do
          expect { build_http(['--tls=@json:{"other":true}']) }.to(raise_error(BadArgument))
        end
      end

      # Disabling or redirecting the validation of a server certificate lets a client intercept the server's connections (man-in-the-middle):
      # these options are available at security level `low` only.
      describe 'security level high' do
        before { Security.instance.options = {'level' => 'high'} }
        after  { Security.instance.reset }

        [
          '--tls.insecure=yes',
          '--tls.ignore=https://x',
          '--tls.trusted_certs=/tmp',
          '--tls=@json:{"ignore":["https://x"]}',
          '--http.proxy.url=http://proxy:8080',
          '--http.proxy.pac=function FindProxyForURL(url, host){return "PROXY proxy:8080"}',
          '--http=@json:{"ca_file":"/x"}',
          '--http=@json:{"verify_mode":"none"}',
          '--http=@json:{"ssl_options":["IGNORE_UNEXPECTED_EOF"]}',
          # Setters of Net::HTTP not in the schema: redirect the connection, or weaken TLS
          '--http=@json:{"verify_hostname":false}',
          '--http=@json:{"proxy_address":"proxy","proxy_port":8080}',
          '--http=@json:{"proxy_from_env":false}',
          '--http.ipaddr=192.0.2.1',
          '--http=@json:{"session_cb":"x"}',
          # Deprecated options
          '--insecure=yes',
          '--ignore-certificate=@json:["https://x"]',
          '--cert-stores=@json:["/tmp"]',
          '--http-proxy=http://proxy:8080',
          '--fpac=function FindProxyForURL(url, host){return "PROXY proxy:8080"}',
          '--http-options=@json:{"ca_file":"/x"}'
        ].each do |option|
          it "refuses #{option}" do
            expect { build_http([option]) }.to(raise_error(BadArgument, /disabled by security level high/))
          end
        end

        it 'accepts tls.warn, without x-security' do
          expect { build_http(['--tls.warn=no']) }.not_to(raise_error)
        end

        it 'accepts the keys of the schema without x-security' do
          expect { build_http(['--http=@json:{"read_timeout":10,"retry_max":2,"user_agent":"x","token_refresh_max_age":"12h"}']) }.not_to(raise_error)
        end

        it 'accepts a key not in the schema at level low' do
          Security.instance.reset
          expect(build_http(['--http=@json:{"verify_hostname":false}']).session_options).to(eq('verify_hostname' => false))
        end
      end
    end
  end
end
