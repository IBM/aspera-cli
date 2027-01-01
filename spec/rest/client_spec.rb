# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/rest'
require_relative '../../lib/aspera/oauth/client/generic'
require 'bundler/setup'
require 'webrick'
require 'tmpdir'
require 'pathname'
require 'stringio'
require 'securerandom'
require 'digest'

RSpec.describe(Aspera::Rest) do
  it 'build URI' do
    expect(Aspera::Rest.build_uri('https://locahost', 'q=e&p=1').to_s).to(eq('https://locahost?q=e&p=1'))
  end

  it 'builds php style query without modifying caller query' do
    query = Aspera::Rest.php_style({'a' => %w[1 2]})
    2.times { expect(Aspera::Rest.build_uri('https://localhost', query).query).to(eq('a[]=1&a[]=2')) }
    expect(query).to(eq({'a' => %w[1 2], x_array_php_style: true}))
  end

  it 'returns a copy of creation parameters' do
    api = Aspera::Rest::Client.new(base_url: 'https://localhost', headers: {'X-A' => 'a'})
    api.params[:headers]['X-B'] = 'b'
    expect(api.headers).to(eq({'X-A' => 'a', 'User-Agent' => Aspera::Rest::Parameters.instance.user_agent}))
  end

  it 'parses php query' do
    expect(Aspera::Rest.query_to_h('q[]=1&q[]=2')).to(eq({'q' => %w[1 2]}))
    expect(Aspera::Rest.query_to_h('q=1&q=2')).to(eq({'q' => %w[1 2]}))
  end

  it 'parses header' do
    expect(Aspera::Rest.parse_header('application/json; charset=utf-8; version="1.0"')).to(eq({type: 'application/json', parameters: {charset: 'utf-8', version: '1.0'}}))
  end

  it 'parses header with ; and escaped quotes inside a quoted value' do
    expect(Aspera::Rest.parse_header('attachment; filename="a;b \"c\".txt"; size=3')).to(eq({type: 'attachment', parameters: {filename: 'a;b "c".txt', size: '3'}}))
  end

  describe 'file name of Content-Disposition' do
    it 'takes filename* (RFC 8187) before filename' do
      expect(Aspera::Rest.disposition_filename("attachment; filename=\"sign\xE9.pdf\"; filename*=UTF-8''sign%C3%A9%20v1.pdf".b)).to(eq("sign\u00E9 v1.pdf"))
      expect(Aspera::Rest.disposition_filename("attachment; filename*=iso-8859-1'fr'sign%E9.pdf")).to(eq("sign\u00E9.pdf"))
    end

    it 'takes a filename that is not valid UTF-8 as ISO-8859-1' do
      name = Aspera::Rest.disposition_filename("attachment;filename=\"Accord sign\xE9.pdf\"".b)
      expect(name).to(eq("Accord sign\u00E9.pdf"))
      expect(name.encoding).to(eq(Encoding::UTF_8))
    end

    it 'keeps a filename in UTF-8' do
      expect(Aspera::Rest.disposition_filename("attachment; filename=\"sign\u00E9.pdf\"")).to(eq("sign\u00E9.pdf"))
    end

    it 'gives no folder, and nothing for an absent or unusable name' do
      expect(Aspera::Rest.disposition_filename('attachment; filename="../../evil.txt"')).to(eq('evil.txt'))
      expect(Aspera::Rest.disposition_filename('attachment; filename=..\\..\\evil.txt')).to(eq('evil.txt'))
      expect(Aspera::Rest.disposition_filename("attachment; filename*=UTF-8''..%2F..%2Fx.txt")).to(eq('x.txt'))
      [nil, 'attachment', 'attachment; filename=""', 'attachment; filename="."', 'attachment; filename=".."'].each do |header|
        expect(Aspera::Rest.disposition_filename(header)).to(be_nil, header.inspect)
      end
    end

    it 'falls back to filename when filename* cannot be decoded' do
      expect(Aspera::Rest.disposition_filename("attachment; filename=\"plain.txt\"; filename*=bogus-charset''x%E9.txt")).to(eq('plain.txt'))
    end
  end

  it 'detects JSON media types' do
    %w[application/json application/vnd.api+json application/problem+json application/x-javascript].each do |mime|
      expect(Aspera::Mime.json?(mime)).to(be(true), mime)
    end
    %w[text/plain application/octet-stream application/jsonx text/html].each do |mime|
      expect(Aspera::Mime.json?(mime)).to(be(false), mime)
    end
  end

  describe 'save_to' do
    # Large enough to be received in several fragments
    content = Random.new(42).bytes(1024 * 1024)
    header_filename = 'from_header.bin'

    before(:all) do
      @server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
      @server.mount_proc('/data') do |_req, res|
        res['Content-Type'] = 'application/octet-stream'
        res.body = content
      end
      @server.mount_proc('/disposition') do |_req, res|
        res['Content-Type'] = 'application/octet-stream'
        res['Content-Disposition'] = %Q(attachment; filename="#{header_filename}")
        res.body = content
      end
      @thread = Thread.new { @server.start }
      @api = Aspera::Rest::Client.new(base_url: "http://127.0.0.1:#{@server.config[:Port]}")
    end

    after(:all) do
      @server.shutdown
      @thread.join
    end

    around(:each) do |example|
      Dir.mktmpdir do |dir|
        @dir = dir
        example.run
      end
    end

    it 'saves to file path as String' do
      target = File.join(@dir, 'file.bin')
      @api.read('data', save_to: target)
      expect(File.binread(target)).to(eq(content))
    end

    it 'saves to file path as Pathname' do
      target = Pathname.new(@dir) / 'file.bin'
      @api.read('data', save_to: target)
      expect(target.binread).to(eq(content))
    end

    it 'saves to stream' do
      io = StringIO.new(String.new(encoding: Encoding::BINARY))
      @api.read('data', save_to: io)
      expect(io.string).to(eq(content))
    end

    it 'uses file name from Content-Disposition for file path' do
      @api.read('disposition', save_to: File.join(@dir, 'file.bin'))
      expect(File.exist?(File.join(@dir, 'file.bin'))).to(be(false))
      expect(File.binread(File.join(@dir, header_filename))).to(eq(content))
    end

    it 'ignores Content-Disposition for stream' do
      io = StringIO.new(String.new(encoding: Encoding::BINARY))
      @api.read('disposition', save_to: io)
      expect(io.string).to(eq(content))
      expect(Dir.children(@dir)).to(be_empty)
    end

    it 'rejects unsupported type' do
      expect { @api.read('data', save_to: 42) }.to(raise_error(Aspera::AssertError, /save_to: unsupported type Integer/))
    end
  end
  describe 'call' do
    # Start a local HTTP server with the given handlers: path => proc(req, res)
    def start_server(handlers)
      server = WEBrick::HTTPServer.new(Port: 0, BindAddress: '127.0.0.1', Logger: WEBrick::Log.new(File::NULL), AccessLog: [])
      handlers.each { |path, handler| server.mount_proc(path, &handler) }
      @servers.push(server)
      @threads.push(Thread.new { server.start })
      # Wait for the server to run: if shutdown occurs before start (no request sent), start would never end
      sleep(0.01) until server.status.eql?(:Running)
      "http://127.0.0.1:#{server.config[:Port]}"
    end

    # Handler: return JSON of request auth header and query
    echo = lambda do |req, res|
      res['Content-Type'] = 'application/json'
      res.body = JSON.generate({'authorization' => req['Authorization'], 'base' => req['X-Base'], 'query' => req.query_string})
    end

    # Handler: redirect to given location
    def redirect_to(location)
      lambda do |_req, res|
        res.status = 302
        res['Location'] = location
        # prevent WEBrick from making Location absolute
        res.instance_variable_set(:@request_uri, nil)
      end
    end

    before do
      @servers = []
      @threads = []
      @params = Aspera::Rest::Parameters.instance
      @saved = %i[retry_max retry_sleep retry_on_error retry_on_timeout retry_on_rate_limit retry_delay_cb session_cb].to_h { |k| [k, @params.send(k)] }
      @params.retry_sleep = 0
      # Fail fast instead of hanging on default 60s timeouts
      @params.session_cb = ->(http) { http.open_timeout = http.read_timeout = http.write_timeout = 5 }
    end

    after do
      @saved.each { |k, v| @params.send(:"#{k}=", v) }
      @servers.each do |server|
        server.shutdown
      rescue Errno::EPIPE
        # JRuby: writing to the shutdown pipe of WEBrick can fail with EPIPE (WEBrick rescues only IOError).
        # The status of the server is already Shutdown: closing the pipe wakes its thread, which ends.
        server.instance_variable_get(:@shutdown_pipe)&.each(&:close)
      end
      @threads.each(&:join)
    end

    describe 'OAuth' do
      let(:oauth) { double('oauth') }
      # Values of tokens are generated, none in source
      let(:old_token) { "Bearer #{SecureRandom.hex(16)}" }
      let(:new_token) { "Bearer #{SecureRandom.hex(16)}" }

      before do
        valid = new_token
        # Authorization header of each request received by the server
        @received = []
        received = @received
        @url = start_server('/api' => lambda do |req, res|
          received.push(req['Authorization'])
          res['Content-Type'] = 'application/json'
          res.status = req['Authorization'].eql?(valid) ? 200 : 401
          res.body = '{}'
        end)
      end

      def api
        rest = Aspera::Rest::Client.new(base_url: @url, auth: {type: :oauth2})
        rest.instance_variable_set(:@oauth, oauth)
        rest
      end

      # Issue #275: in 4.27.2, the renewed token was not used by the retried request, which was sent again with the expired token
      it 'sends the renewed token (not the expired one) in the retried request' do
        allow(oauth).to(receive_messages(authorization: old_token, renewed_authorization: new_token))
        expect(api.read('api')).to(eq({}))
        expect(@received).to(eq([old_token, new_token]))
        expect(oauth).to(have_received(:renewed_authorization).once)
      end

      it 'retries with renewed token, even with retry_max=0' do
        @params.retry_max = 0
        allow(oauth).to(receive_messages(authorization: old_token, renewed_authorization: new_token))
        expect(api.read('api')).to(eq({}))
      end

      it 'raises the error of token renewal, without trying again, if no new token can be obtained' do
        allow(oauth).to(receive(:authorization).and_return(old_token))
        allow(oauth).to(receive(:renewed_authorization).and_raise(Aspera::Rest::CallError, 'generate'))
        expect { api.read('api') }.to(raise_error(Aspera::Rest::CallError, 'generate'))
        expect(@received).to(eq([old_token]))
        expect(oauth).to(have_received(:renewed_authorization).once)
      end

      it 'returns the original response if no new token can be obtained and exceptions are disabled' do
        allow(oauth).to(receive(:authorization).and_return(old_token))
        allow(oauth).to(receive(:renewed_authorization).and_raise(Aspera::Rest::CallError, 'generate'))
        expect(api.call(operation: 'GET', subpath: 'api', exception: false, ret: :resp).code).to(eq('401'))
      end

      it 'renews token only once' do
        allow(oauth).to(receive_messages(authorization: old_token, renewed_authorization: old_token))
        expect { api.read('api') }.to(raise_error(Aspera::Rest::CallError))
        expect(oauth).to(have_received(:renewed_authorization).once)
      end
    end

    describe 'redirect' do
      before do
        @other = start_server('/echo' => echo)
        @url = start_server(
          '/echo'     => echo,
          '/relative' => redirect_to('/echo?r=1'),
          '/sub/dir'  => redirect_to('../echo'),
          '/same'     => redirect_to('/echo?r=2'),
          '/other'    => redirect_to("#{@other}/echo?r=3")
        )
      end

      def api(**kwargs)
        Aspera::Rest::Client.new(base_url: @url, redirect_max: 1, headers: {'X-Base' => 'base'}, **kwargs)
      end

      it 'follows relative redirect on same port' do
        expect(api.read('relative')['query']).to(eq('r=1'))
      end

      it 'follows relative redirect without leading slash' do
        expect(api.read('sub/dir')['query']).to(be_nil)
      end

      it 'keeps credentials and base headers on same server' do
        password = SecureRandom.alphanumeric(12)
        result = api(auth: {type: :basic, username: 'u', password: password}).read('same')
        expect(result).to(eq({'authorization' => Aspera::Rest.basic_authorization('u', password), 'base' => 'base', 'query' => 'r=2'}))
      end

      it 'adds URL auth query to Location query on same server' do
        expect(api(auth: {type: :url, url_query: {'k' => 'v'}}).read('same', {'q' => '1'})['query']).to(eq('r=2&k=v'))
      end

      it 'does not forward credentials to another server' do
        result = api(auth: {type: :basic, username: 'u', password: SecureRandom.alphanumeric(12)}).read('other', nil, headers: {'Authorization' => "Bearer #{SecureRandom.hex(16)}"})
        expect(result).to(eq({'authorization' => nil, 'base' => nil, 'query' => 'r=3'}))
      end

      it 'forwards to another server only the headers that describe the request, not the others: they can be credentials' do
        sent = nil
        other = start_server('/file' => lambda do |req, res|
          sent = req.header.keys
          res.body = ''
        end)
        url = start_server('/file' => redirect_to("#{other}/file"))
        headers = %w[X-Api-Key Apikey X-Vault-Token Cookie Private-Token].to_h { |name| [name, SecureRandom.hex(8)] }
        rest = Aspera::Rest::Client.new(base_url: url, redirect_max: 1, headers: headers.merge('User-Agent' => 'test'))
        rest.call(operation: 'GET', subpath: 'file', headers: {'Accept' => 'text/plain', 'Range' => 'bytes=0-', 'If-None-Match' => '"a"', 'X-Custom' => 'c'})
        expect(sent).to(include('accept', 'range', 'if-none-match', 'user-agent'))
        expect(sent & ['x-custom', *headers.keys.map(&:downcase)]).to(be_empty)
      end

      it 'sends a body given as a stream again from the same position to the new location' do
        received = nil
        url = start_server('/new' => ->(req, _res) { received = req.body }, '/old' => redirect_to('/new'))
        Aspera::Rest::Client.new(base_url: url, redirect_max: 1).call(operation: 'PUT', subpath: 'old', body: StringIO.new('content').tap { |io| io.seek(3) })
        expect(received).to(eq('tent'))
      end

      it 'does not forward URL auth query to another server' do
        expect(api(auth: {type: :url, url_query: {'k' => 'v'}}).read('other')['query']).to(eq('r=3'))
      end

      it 'follows redirect without retry, even if retry_on_error' do
        @params.retry_on_error = true
        @params.retry_max = 2
        rest = api
        allow(rest).to(receive(:retry_sleep).and_call_original)
        expect(rest.read('relative')['query']).to(eq('r=1'))
        expect(rest).not_to(have_received(:retry_sleep))
      end

      it 'does not modify headers of caller' do
        headers = {'X-Call' => 'c'}
        api.read('echo', nil, headers: headers)
        expect(headers).to(eq({'X-Call' => 'c'}))
      end

      it 'adds URL auth query to a query given as a list, not modified' do
        query = [%w[q 1], %w[q 2]]
        expect(api(auth: {type: :url, url_query: {'k' => %w[v w]}}).read('echo', query)['query']).to(eq('q=1&q=2&k=v&k=w'))
        expect(query).to(eq([%w[q 1], %w[q 2]]))
      end

      it 'does not modify query of caller' do
        query = {'q' => '1'}
        api(auth: {type: :url, url_query: {'k' => 'v'}}).read('echo', query)
        expect(query).to(eq({'q' => '1'}))
      end
    end

    describe 'network error' do
      before do
        @url = start_server('/echo' => echo)
      end

      # First request fails with the given error, next ones are sent
      def fail_once(error) = fail_times(1, error)

      # A connection lost before the answer: the request is sent again once, whatever the retry settings
      def fail_times(count, error)
        allow_any_instance_of(Net::HTTP).to(receive(:request).and_wrap_original do |original, *args, &block|
          raise error if (count -= 1) >= 0
          original.call(*args, &block)
        end)
      end

      it 'writes a stream given as save_to again from its position when the request is retried, not after the bytes of the failed attempt' do
        url = start_server('/bin' => lambda do |_req, res|
          res['Content-Type'] = 'application/octet-stream'
          res.body = 'content'
        end)
        @params.retry_on_timeout = true
        @params.retry_on_error = false
        failed = false
        # The first request fails after its body is written (e.g. timeout at the end of the body)
        allow_any_instance_of(Net::HTTP).to(receive(:request).and_wrap_original do |original, *args, &block|
          result = original.call(*args, &block)
          unless failed
            failed = true
            raise Net::ReadTimeout
          end
          result
        end)
        io = StringIO.new(+'prefix-')
        io.seek(0, IO::SEEK_END)
        Aspera::Rest::Client.new(base_url: url).read('bin', save_to: io)
        expect(io.string).to(eq('prefix-content'))
      end

      it 'retries connection timeout if retry_on_timeout' do
        @params.retry_on_timeout = true
        fail_once(Net::OpenTimeout)
        expect(Aspera::Rest::Client.new(base_url: @url).read('echo')['query']).to(be_nil)
      end

      it 'does not retry connection timeout if not retry_on_timeout' do
        @params.retry_on_timeout = false
        fail_once(Net::OpenTimeout)
        expect { Aspera::Rest::Client.new(base_url: @url).read('echo') }.to(raise_error(Net::OpenTimeout))
      end

      it 'retries read timeout of GET if retry_on_timeout' do
        @params.retry_on_timeout = true
        @params.retry_on_error = false
        fail_once(Net::ReadTimeout)
        expect(Aspera::Rest::Client.new(base_url: @url).read('echo')['query']).to(be_nil)
      end

      it 'does not retry read timeout of GET if not retry_on_timeout' do
        @params.retry_on_timeout = false
        @params.retry_on_error = false
        fail_once(Net::ReadTimeout)
        expect { Aspera::Rest::Client.new(base_url: @url).read('echo') }.to(raise_error(Net::ReadTimeout))
      end

      it 'does not retry read timeout of POST if retry_on_timeout' do
        @params.retry_on_timeout = true
        @params.retry_on_error = false
        fail_once(Net::ReadTimeout)
        expect { Aspera::Rest::Client.new(base_url: @url).create('echo', {}) }.to(raise_error(Net::ReadTimeout))
      end

      it 'retries read timeout of POST if in retry_on_timeout' do
        @params.retry_on_timeout = %w[GET POST]
        @params.retry_on_error = false
        fail_once(Net::ReadTimeout)
        expect(Aspera::Rest::Client.new(base_url: @url).create('echo', {})['query']).to(be_nil)
      end

      it 'does not retry read timeout of GET if not in retry_on_timeout' do
        @params.retry_on_timeout = %w[POST]
        @params.retry_on_error = false
        fail_once(Net::ReadTimeout)
        expect { Aspera::Rest::Client.new(base_url: @url).read('echo') }.to(raise_error(Net::ReadTimeout))
      end

      it 'retries connection timeout if retry_on_timeout is an empty list' do
        @params.retry_on_timeout = []
        fail_once(Net::OpenTimeout)
        expect(Aspera::Rest::Client.new(base_url: @url).read('echo')['query']).to(be_nil)
      end

      it 'retries read timeout of POST if retry_on_error' do
        @params.retry_on_timeout = false
        @params.retry_on_error = true
        fail_once(Net::ReadTimeout)
        expect(Aspera::Rest::Client.new(base_url: @url).create('echo', {})['query']).to(be_nil)
      end

      it 'retries connection reset if retry_on_error' do
        @params.retry_on_error = true
        fail_times(2, Errno::ECONNRESET)
        expect(Aspera::Rest::Client.new(base_url: @url).read('echo')['query']).to(be_nil)
      end

      it 'does not retry connection reset if not retry_on_error' do
        @params.retry_on_error = false
        fail_times(2, Errno::ECONNRESET)
        expect { Aspera::Rest::Client.new(base_url: @url).read('echo') }.to(raise_error(Errno::ECONNRESET))
      end

      it 'keeps php style query on retry' do
        @params.retry_on_error = true
        fail_once(Errno::ECONNRESET)
        query = Aspera::Rest.php_style({'a' => %w[1 2]})
        expect(Aspera::Rest::Client.new(base_url: @url).read('echo', query)['query']).to(eq('a[]=1&a[]=2'))
      end

      it 'does not retry more than retry_max' do
        @params.retry_on_error = true
        @params.retry_max = 0
        fail_times(2, Errno::ECONNRESET)
        expect { Aspera::Rest::Client.new(base_url: @url).read('echo') }.to(raise_error(Errno::ECONNRESET))
      end
    end

    describe 'rate limit' do
      # Server answers 429 with the given `Retry-After` to the first request, then the query
      def limited_once(retry_after)
        @requests = 0
        start_server('/echo' => lambda do |req, res|
          @requests += 1
          if @requests.eql?(1)
            res.status = 429
            res['Retry-After'] = retry_after unless retry_after.nil?
          else
            res['Content-Type'] = 'application/json'
            res.body = JSON.generate({'query' => req.query_string})
          end
        end)
      end

      # Client whose waits are recorded, not done
      def api(url)
        Aspera::Rest::Client.new(base_url: url).tap do |rest|
          allow(rest).to(receive(:sleep))
        end
      end

      it 'retries after the delay of Retry-After' do
        rest = api(limited_once('7'))
        expect(rest.read('echo', {'a' => '1'})['query']).to(eq('a=1'))
        expect(@requests).to(eq(2))
        expect(rest).to(have_received(:sleep).with(7))
      end

      it 'retries after the date of Retry-After' do
        rest = api(limited_once((Time.now + 30).httpdate))
        rest.read('echo')
        expect(rest).to(have_received(:sleep).with(be_within(2).of(30)))
      end

      it 'retries after retry_sleep without Retry-After or with an invalid one' do
        @params.retry_sleep = 3
        [nil, 'soon'].each do |retry_after|
          rest = api(limited_once(retry_after))
          rest.read('echo')
          expect(rest).to(have_received(:sleep).with(3))
        end
      end

      it 'does not retry if not retry_on_rate_limit' do
        @params.retry_on_rate_limit = false
        rest = api(limited_once('7'))
        expect { rest.read('echo') }.to(raise_error(Aspera::Rest::CallError) { |e| expect(e.response.code).to(eq('429')) })
        expect(@requests).to(eq(1))
        expect(rest).not_to(have_received(:sleep))
      end

      it 'does not retry if the application refuses the delay of Retry-After' do
        delays = []
        @params.retry_delay_cb = ->(delay) { delays.push(delay) && delay < 10 }
        rest = api(limited_once('7'))
        rest.read('echo')
        expect(rest).to(have_received(:sleep).with(7))
        rest = api(limited_once('1000000'))
        expect { rest.read('echo') }.to(raise_error(Aspera::Rest::CallError, /429/))
        expect(rest).not_to(have_received(:sleep))
        expect(delays).to(eq([7, 1_000_000]))
      end

      it 'does not retry more than retry_max' do
        @params.retry_max = 0
        expect { api(limited_once('7')).read('echo') }.to(raise_error(Aspera::Rest::CallError))
        expect(@requests).to(eq(1))
      end
    end

    describe 'max_retry_delay' do
      # @param delay [Integer] `Retry-After` of the first answer
      # @return [Proc] Handler
      def limited(delay, requests)
        lambda do |_req, res|
          requests.push(delay)
          next unless requests.size.eql?(1)
          res.status = 429
          res['Retry-After'] = delay.to_s
        end
      end

      it 'waits the delay asked by the server up to the limit of the client only' do
        {2 => 2, 30 => 1}.each do |delay, expected|
          requests = []
          rest = Aspera::Rest::Client.new(base_url: start_server('/x' => limited(delay, requests)), max_retry_delay: 10)
          allow(rest).to(receive(:sleep))
          code = rest.call(operation: 'GET', subpath: 'x', exception: false, ret: :resp).code
          expect([requests.size, code]).to(eq([expected, expected.eql?(2) ? '200' : '429']))
        end
      end

      it 'is kept in a copy, and used for the login' do
        rest = Aspera::Rest::Client.new(base_url: 'https://localhost', auth: {type: :oauth2, grant_method: :generic, grant_type: 'x', base_url: 'https://localhost/auth'}, max_retry_delay: 5)
        expect(Aspera::Rest::Client.new(**rest.params).params[:max_retry_delay]).to(eq(5))
        expect(rest.oauth.api.params[:max_retry_delay]).to(eq(5))
      end

      it 'refuses a delay that is not a number of seconds' do
        ['5', -1].each { |delay| expect { Aspera::Rest::Client.new(base_url: 'https://localhost', max_retry_delay: delay) }.to(raise_error(Aspera::AssertError, /max_retry_delay/)) }
      end
    end

    describe 'pace' do
      it 'spaces the requests to a host, also of other clients' do
        now = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }
        received = []
        url = start_server('/echo' => lambda do |req, res|
          received.push(now.call)
          echo.call(req, res)
        end)
        # Not the time when the server gets the first request: a slow connection would shorten the interval
        before = now.call
        2.times { Aspera::Rest::Client.new(base_url: url, pace: 0.3).read('echo') }
        expect(received.length).to(eq(2))
        expect(received.last - before).to(be >= 0.3)
      end

      it 'keeps the pace in a copy' do
        expect(Aspera::Rest::Client.new(base_url: 'https://localhost', pace: 2).params[:pace]).to(eq(2))
      end

      it 'refuses a pace that is not a number of seconds' do
        ['1', -1].each do |pace|
          expect { Aspera::Rest::Client.new(base_url: 'https://localhost', pace: pace) }.to(raise_error(Aspera::AssertError, /pace: expecting seconds >= 0/))
        end
      end
    end

    describe 'multipart' do
      it 'sends fields and file parts' do
        url = start_server('/upload' => lambda do |req, res|
          res['Content-Type'] = 'application/json'
          res.body = JSON.generate({
            'type'     => req.content_type.split(';').first,
            'file'     => req.query['file'].to_s,
            'filename' => req.query['file'].filename,
            'name'     => req.query['name'].to_s
          })
        end)
        form = [['file', "a: 1\n", {filename: 'a.yml'}], ['name', 'a.yml']]
        expect(Aspera::Rest::Client.new(base_url: url).create('upload', form, content_type: Aspera::Mime::MULTIPART))
          .to(eq({'type' => 'multipart/form-data', 'file' => "a: 1\n", 'filename' => 'a.yml', 'name' => 'a.yml'}))
      end
    end

    describe 'multipart with a stream' do
      # Parts received for each request
      let(:received) { [] }
      let(:url) do
        parts = received
        start_server('/upload' => lambda do |req, res|
          parts.push(req.query.transform_values(&:to_s))
          res.status = parts.size.eql?(1) ? 503 : 200
        end)
      end
      let(:form) { [['name', "\u00E9".b], ['file', StringIO.new("0123\xFF".b).tap { |io| io.seek(1) }, {filename: 'a.bin'}]] }

      it 'sends the stream again from the same position on retry' do
        Aspera::Rest::Client.new(base_url: url).call(operation: 'POST', subpath: 'upload', body: form, content_type: Aspera::Mime::MULTIPART)
        expect(received.map { |parts| parts.transform_values(&:b) }).to(eq([{'name' => "\u00E9".b, 'file' => "123\xFF".b}] * 2))
      end

      it 'does not send again a stream already read when the connection is lost' do
        rest = Aspera::Rest::Client.new(base_url: url)
        calls = 0
        allow_any_instance_of(Net::HTTP).to(receive(:request)) { (calls += 1) && raise(EOFError) }
        @params.retry_max = 0
        expect { rest.call(operation: 'PUT', subpath: 'upload', body: form, content_type: Aspera::Mime::MULTIPART) }.to(raise_error(EOFError))
        expect(calls).to(eq(1))
      end
    end

    describe 'raw body' do
      # Binary content, not valid UTF-8
      content = Random.new(7).bytes(300_000)

      before do
        # Handler: return JSON of type, length and SHA-256 of received body
        @url = start_server('/raw' => lambda do |req, res|
          res['Content-Type'] = 'application/json'
          res.body = JSON.generate({'type' => req.content_type, 'length' => req.body.to_s.bytesize, 'sha' => Digest::SHA256.hexdigest(req.body.to_s)})
        end)
        @api = Aspera::Rest::Client.new(base_url: @url)
      end

      def sent(data) = {'type' => 'video/mp4', 'length' => data.bytesize, 'sha' => Digest::SHA256.hexdigest(data)}

      it 'sends a String as is, with the Content-Type of headers' do
        expect(@api.call(operation: 'PUT', subpath: 'raw', body: content, headers: {'Content-Type' => 'video/mp4'})).to(eq(sent(content)))
      end

      it 'streams an IO from its current position' do
        io = StringIO.new(content)
        io.seek(1000)
        expect(@api.call(operation: 'PUT', subpath: 'raw', body: io, headers: {'Content-Type' => 'video/mp4'})).to(eq(sent(content.byteslice(1000..))))
      end

      it 'streams a file' do
        Dir.mktmpdir do |dir|
          path = File.join(dir, 'video.mp4')
          File.binwrite(path, content)
          File.open(path, 'rb') do |file|
            expect(@api.call(operation: 'PUT', subpath: 'raw', body: file, headers: {'Content-Type' => 'video/mp4'})).to(eq(sent(content)))
          end
        end
      end

      it 'streams again from the same position on retry' do
        @params.retry_on_error = true
        failed = false
        allow_any_instance_of(Net::HTTP).to(receive(:request).and_wrap_original do |original, req, *args, &block|
          unless failed
            failed = true
            # stream read before the connection fails
            req.body_stream.read
            raise Errno::ECONNRESET
          end
          original.call(req, *args, &block)
        end)
        io = StringIO.new(content)
        io.seek(10)
        expect(@api.call(operation: 'PUT', subpath: 'raw', body: io, headers: {'Content-Type' => 'video/mp4'})).to(eq(sent(content.byteslice(10..))))
      end

      it 'refuses a structured body without content type' do
        expect { @api.call(operation: 'PUT', subpath: 'raw', body: {'a' => 1}) }.to(raise_error(Aspera::AssertError, /raw body: String or IO expected, not Hash/))
      end
    end

    # Server that answers with the given text, or not at all, one answer for each connection
    describe 'connection with a server that does not answer, or not completely' do
      # @param answers [Array<String, Symbol>] For each connection: text sent before closing it, or `:wait`: nothing is sent. The last one is for all the next ones.
      # @param params  [Hash] Other parameters of the client
      # @return [Aspera::Rest::Client] Client of this server, `@requests` has the first line of each request received
      def client_of(*answers, **params)
        server = TCPServer.new('127.0.0.1', 0)
        @requests = []
        @sockets.push(server)
        @threads.push(Thread.new do
          loop do
            socket = server.accept
            @sockets.push(socket)
            header = +''
            header << socket.gets.to_s until header.end_with?("\r\n\r\n") || socket.eof?
            # Else the system resets the connection when it is closed, if the body has arrived: another error than the end of the connection
            socket.read(header[/^content-length: *(\d+)/i, 1].to_i)
            @requests.push(header.lines.first.split.first)
            answer = answers.length > 1 ? answers.shift : answers.first
            next if answer.eql?(:wait)
            socket.write(answer)
            socket.close
          end
        rescue IOError, SystemCallError
          # Server closed at the end of the example
        end)
        Aspera::Rest::Client.new(base_url: "http://127.0.0.1:#{server.local_address.ip_port}", **params)
      end

      before { @sockets = [] }

      after { @sockets.each { |socket| socket.close unless socket.closed? } }

      let(:complete) { "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}" }

      context 'when there is no answer in read_timeout' do
        before { @params.session_cb = ->(http) { http.read_timeout = 0.2 } }

        it 'sends a GET again retry_max times, not more' do
          [0, 1, 2].each do |max|
            @params.retry_max = max
            expect { client_of(:wait).read('x') }.to(raise_error(Net::ReadTimeout))
            expect(@requests.tally).to(eq('GET' => max + 1))
          end
        end

        it 'sends a GET again as many times as the settings of this client say, else the common ones' do
          @params.retry_max = 2
          {0 => 1, 1 => 2, nil => 3}.each do |max, sent|
            expect { client_of(:wait, session: {retry_max: max}).read('x') }.to(raise_error(Net::ReadTimeout))
            expect(@requests.size).to(eq(sent), "retry_max: #{max.inspect}")
          end
        end

        it 'asks for a token as many times as the settings of this client say' do
          @params.retry_max = 2
          @params.retry_on_timeout = %w[GET POST]
          login = client_of(:wait).base_url
          auth = {type: :oauth2, grant_method: :generic, grant_type: 'client_credentials', base_url: login}
          expect { Aspera::Rest::Client.new(base_url: login, auth: auth, session: {retry_max: 0}).read('x') }.to(raise_error(Net::ReadTimeout))
          expect(@requests).to(eq(%w[POST]))
        end

        it 'does not send again a request that retry_on_timeout does not have' do
          @params.retry_on_timeout = false
          expect { client_of(:wait).read('x') }.to(raise_error(Net::ReadTimeout))
          expect(@requests).to(eq(%w[GET]))
          @params.retry_on_timeout = true
          expect { client_of(:wait).delete('x') }.to(raise_error(Net::ReadTimeout))
          expect(@requests).to(eq(%w[DELETE]))
        end
      end

      it 'sends again, once, a request without other effect when the connection is closed before the answer' do
        @params.retry_max = 0
        expect(client_of('', complete).read('x')).to(eq({}))
        expect(@requests).to(eq(%w[GET GET]))
        expect { client_of('').read('x') }.to(raise_error(EOFError))
        expect(@requests).to(eq(%w[GET GET]))
        expect { client_of('', complete).create('x', {}) }.to(raise_error(EOFError))
        expect(@requests).to(eq(%w[POST]))
      end

      it 'fails when the body is shorter than Content-Length, and does not give the file its name' do
        cut = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: 100\r\n\r\n#{'x' * 40}"
        Dir.mktmpdir do |folder|
          expect { client_of(cut).read('x', save_to: File.join(folder, 'data.bin')) }.to(raise_error(EOFError))
          expect(@requests).to(eq(%w[GET]))
          expect(Dir.children(folder)).to(eq(['data.bin.http_partial']))
        end
      end
    end

    describe 'content announced as JSON that is not JSON' do
      # Answers in order: code, body; the last one is repeated
      def answers(*list)
        start_server('/x' => lambda do |_req, res|
          res['Content-Type'] = 'application/json'
          res.status, res.body = list.size > 1 ? list.shift : list.first
        end)
      end

      def get(url, **) = Aspera::Rest::Client.new(base_url: url).call(operation: 'GET', subpath: 'x', **)

      page = '<html><head><title>Proxy error</title></head></html>'

      it 'reports the HTTP error, with the body' do
        url = answers([502, page])
        expect { get(url) }.to(raise_error(Aspera::Rest::CallError) do |error|
          expect(error.message).to(eq("body: Proxy error\nGET #{url}/x: 502 Bad Gateway"))
          expect(error.data).to(eq(page))
        end)
        data, http = get(url, exception: false, ret: :both)
        expect([data, http.code]).to(eq([page, '502']))
      end

      it 'retries when the server is not available' do
        expect(get(answers([503, page], [200, '{"a":1}']))).to(eq({'a' => 1}))
      end

      it 'tells it when the call succeeds, with the response and the body' do
        url = answers([200, 'OK then'])
        expect { get(url) }.to(raise_error(Aspera::Rest::CallError) do |error|
          expect(error.message).to(eq("invalid JSON in the response\nbody: OK then\nGET #{url}/x: 200 OK"))
          expect([error.response.code, error.data]).to(eq(['200', 'OK then']))
        end)
        expect(get(url, ret: :resp).body).to(eq('OK then'))
        expect(get(url, exception: false, ret: :both).first).to(eq('OK then'))
      end
    end

    describe 'json_opts' do
      it 'passes options to JSON.parse' do
        url = start_server('/duplicate' => lambda do |_req, res|
          res['Content-Type'] = 'application/json'
          res.body = '{"id":"a","id":2}'
        end)
        expect(Aspera::Rest::Client.new(base_url: url).call(operation: 'GET', subpath: 'duplicate', json_opts: {allow_duplicate_key: true}))
          .to(eq({'id' => 2}))
      end
    end
  end
end
