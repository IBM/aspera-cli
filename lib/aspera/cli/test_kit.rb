# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'bootstrapper'
require_relative 'info'
require_relative 'runner'
require_relative 'session_store'
require_relative '../bundle_registry'
require_relative '../mime'
require_relative '../rest'
require 'fileutils'
require 'json'
require 'net/http'
require 'rspec/expectations'
require 'stringio'
require 'tmpdir'

module Aspera
  module Cli
    # Helpers for the specs of a plugin bundle, with RSpec: `require 'aspera/cli/test_kit'`, then `include Aspera::Cli::TestKit` in an example group.
    # The specs of a bundle are in its folder `spec/`, files `*_spec.rb` (e.g. `<FOLDER>/<NAME>/spec/<NAME>_spec.rb`).
    # In the repository of the gem, `rake test:plugins[<FOLDER>]` runs the specs of the bundles of a plugin folder.
    # A command runs in the process of the spec (`ascli`), with a main folder of its own for each example (option `home`, temporary),
    # without configuration file (presets: option `preset` with a Hash), without check of a new version.
    # No request of `Rest::Client` reaches the network: the block of `http_answers` answers them, a request without answer fails the example.
    # @api public
    module TestKit
      # A HTTP request of the plugin, given to the block of `http_answers` and listed by `http_requests`
      # @api public
      class Request
        # @return [String] HTTP method, e.g. `GET`
        attr_reader :operation
        # @return [String] URL, with the query
        attr_reader :url
        # @return [String] Path of the URL
        attr_reader :path
        # @return [Hash, nil] Query decoded (a parameter given several times: Array of its values), `nil` if it is not a form
        attr_reader :query
        # @return [Hash{String => String}] Headers, names in lower case
        attr_reader :headers
        # @return [String, nil] Body
        attr_reader :body

        def initialize(operation:, url:, path:, query:, headers:, body:)
          @operation = operation
          @url = url
          @path = path
          @query = query
          @headers = headers
          @body = body
        end

        # @return [Object] Body parsed as JSON
        def json = JSON.parse(body)

        def to_s = "#{operation} #{url}"
      end

      # A request of the plugin without answer of `http_answers`: fails the example, also if the plugin rescues `StandardError`
      # @api public
      class UnexpectedRequest < RSpec::Expectations::ExpectationNotMetError; end

      # Answer to a request, built by `http_response`
      Response = Data.define(:status, :body, :headers)

      # HTTP session of `Rest` whose requests are answered by the example, not by a server
      class FakeSession
        # Protocol of the status line of the answers
        PROTOCOL = 'HTTP/1.1'

        # @param answer [#call] `(Request)`: `Response`
        def initialize(answer)
          @answer = answer
        end

        # Same interface as `Net::HTTP#request`: the block reads the body of the answer
        # @param req [Net::HTTPGenericRequest] Request
        # @return [Net::HTTPResponse] Answer
        def request(req, _body = nil)
          answer = @answer.call(Request.new(
            operation: req.method,
            url:       req.uri.to_s,
            path:      req.uri.path,
            query:     query_of(req.uri.query),
            headers:   req.each_header.to_h,
            body:      req.body || req.body_stream&.read
          ))
          socket = Net::BufferedIO.new(StringIO.new(raw(answer)))
          response = Net::HTTPResponse.read_new(socket)
          response.uri = req.uri
          response.reading_body(socket, req.response_body_permitted?) { yield(response) if block_given? }
          response
        end

        def started? = true

        def finish = nil

        private

        # @return [Hash, nil] Query decoded, `nil` if it is not a form
        def query_of(query)
          Rest.query_to_h(query.to_s)
        rescue ArgumentError
          nil
        end

        # @param answer [Response] Answer
        # @return [String] Answer as sent by a server: a structure in JSON, a String as is
        def raw(answer)
          headers = answer.headers.to_h { |name, value| [name.to_s.downcase, value.to_s] }
          body =
            case answer.body
            when nil then ''
            when String then answer.body.tap { headers['content-type'] ||= Mime::TEXT }
            else JSON.generate(answer.body).tap { headers['content-type'] ||= Mime::JSON }
            end
          headers['content-length'] = body.bytesize.to_s
          "#{PROTOCOL} #{answer.status} #{reason(answer.status)}\r\n#{headers.map { |name, value| "#{name}: #{value}\r\n" }.join}\r\n".b + body.b
        end

        # @return [String] Reason phrase of a status, from the class of `Net::HTTP`, e.g. `Not Found`
        def reason(status)
          Net::HTTPResponse::CODE_TO_OBJ[status.to_s]&.name.to_s.delete_prefix('Net::HTTP').gsub(/(?<=[a-z])(?=[A-Z])/, ' ')
        end
      end

      private_constant :Response, :FakeSession

      class << self
        # Hooks of the example group: requests answered by the example, main folder deleted after the example
        def included(base)
          super
          return unless base.respond_to?(:before)
          base.before { test_kit_fake_http }
          base.after { test_kit_cleanup }
        end
      end

      # Run a command of `ascli` in the process of the spec, as on the command line, with the plugin folders `plugin_folders`
      # @param args [Array<String>] Arguments and options of the command, e.g. `'people', 'person', 'show', '<UID>'`
      # @return [Result, nil] Result of the command
      # @raise [Cli::Error] Error of the command, e.g. `Cli::BadArgument`
      def ascli(*args)
        argv = args.map(&:to_s) + ["--plugin.folder=@json:#{JSON.generate(plugin_folders)}", '--version-check-days=0', '--progress-bar=no']
        # Options in environment variables are not those of the spec
        env_prefix = "#{Info::CMD_NAME.upcase}_"
        environment = ENV.to_h.select { |name, _| name.start_with?(env_prefix) }
        program_name = $PROGRAM_NAME
        begin
          environment.each_key { |name| ENV.delete(name) }
          $PROGRAM_NAME = Info::CMD_NAME
          Runner.new(argv, main_folder: home, config_file: nil).run_with_result
        ensure
          $PROGRAM_NAME = program_name
          ENV.update(environment)
        end
      end

      # @return [String] Main folder of the commands of the example (option `home`): temporary, deleted after the example
      def home = @test_kit_home ||= Dir.mktmpdir("#{Info::CMD_NAME}_test_kit")

      # @return [String] Folder of the bundle of the spec: the first folder with a manifest above the file of the example group
      def bundle_folder
        folder = File.dirname(self.class.metadata[:absolute_file_path])
        until File.exist?(File.join(folder, BundleRegistry::MANIFEST))
          parent = File.dirname(folder)
          raise Cli::Error, "No #{BundleRegistry::MANIFEST} above #{self.class.metadata[:absolute_file_path]}: define method bundle_folder" if parent.eql?(folder)
          folder = parent
        end
        folder
      end

      # @return [Array<String>] Plugin folders of the commands: the one of the bundle (define the method to add other folders, e.g. of a dependency)
      def plugin_folders = [File.dirname(bundle_folder)]

      # @return [String] Name of the plugin of the bundle
      def plugin_name = File.basename(bundle_folder)

      # @return [PersistencyFolder] Values kept by the plugins in the main folder of the example (`persistency` in a plugin): to keep one before a command, or to check the one a command kept
      def persistency = Bootstrapper.persistency(home)

      # @param plugin [String] Name of the plugin
      # @return [SessionStore] Session of the plugin in the main folder of the example: to save one before a command, or to check the one a command saved
      def session_store(plugin = plugin_name) = SessionStore.new(persistency: persistency, plugin: plugin)

      # Answer the HTTP requests of the next commands
      # @yieldparam request [Request] Request of the plugin
      # @yieldreturn [Object] Answer: `http_response`, or its body (structure sent as JSON, String as text), `nil`: no answer (the example fails)
      # @return [nil]
      def http_answers(&block)
        raise ArgumentError, 'http_answers: block expected' if block.nil?
        @test_kit_answer = block
        nil
      end

      # @param body    [Object, nil]         Body: structure sent as JSON, String as text (`Content-Type` of `headers` if given)
      # @param status  [Integer]             HTTP status
      # @param headers [Hash{String=>String}] Headers
      # @return [Object] Answer for the block of `http_answers`
      def http_response(body = nil, status: 200, headers: {}) = Response.new(status: status, body: body, headers: headers)

      # @return [Array<Request>] Requests of the commands of the example, in order
      def http_requests = @test_kit_requests ||= []

      private

      # Requests of `Rest` answered by `test_kit_answer`
      def test_kit_fake_http
        allow(Rest).to(receive(:start_http_session)) { |_base_url| FakeSession.new(method(:test_kit_answer)) }
      end

      # @param request [Request] Request of the plugin
      # @return [Response] Answer of the block of `http_answers`
      # @raise [UnexpectedRequest] No answer
      def test_kit_answer(request)
        http_requests.push(request)
        answer = @test_kit_answer&.call(request)
        raise UnexpectedRequest, "No answer of http_answers to: #{request}" if answer.nil?
        answer.is_a?(Response) ? answer : http_response(answer)
      end

      # Delete the main folder of the example
      def test_kit_cleanup
        FileUtils.rm_rf(@test_kit_home) unless @test_kit_home.nil?
      end
    end
  end
end
