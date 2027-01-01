# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'document'
require_relative '../call_error'
require_relative '../client'
require_relative '../expect_continue'
require_relative '../network_error'
require_relative '../../mime'
require_relative '../../oauth/client/token_error'
require 'erb'
require 'fileutils'
require 'json'
require 'net/http'
require 'pathname'
require 'tmpdir'
require 'uri'

module Aspera
  module Rest
    module OpenApi
      # Request of an operation of an API, made from its description (`Document#operation`) and from the values of its parameters.
      class Request
        # Default header `Accept`
        ACCEPT = 'application/json, */*;q=0.8'
        # Values that give another path
        PATH_CHANGES = ['', '.', '..'].freeze
        # Size in bytes of a file from which the server can refuse the request before the file is sent: for a smaller one, this takes more time than the file
        LARGE_FILE_BYTES = 1_000_000
        private_constant :ACCEPT, :PATH_CHANGES, :LARGE_FILE_BYTES

        # @return [Hash{Symbol => Object}] Arguments of `Rest::Client#call`. In `body`, a file to send is a `Pathname`: opened when the request is sent.
        attr_reader :arguments

        # @param operation [Hash{String => Object}] Operation, see `Document#operation`. The types of its parameters are not used.
        # @param values    [Array<Array(Hash, Object)>] Parameters of the operation that have a value, with it: already of the type that the API expects.
        #   For a file (`file`): its path, or a list of paths
        # @param label     [Proc, nil] Gives the name of a parameter in messages, from the parameter. Default: its name in the API
        # @raise [Error] Value not valid: the message does not repeat it, it may be a secret
        def initialize(operation, values, label: nil)
          @label = label || ->(parameter) { "parameter #{parameter['name'].empty? ? parameter['in'] : parameter['name']}" }
          located = values.group_by { |parameter, _| parameter['in'] }
          @arguments = {
            operation: operation['method'],
            subpath:   path_of(operation['path'], located.fetch('path', [])),
            query:     query_of(located.fetch('query', [])),
            headers:   {'Accept' => ACCEPT}
          }.merge(body_of(operation, located.fetch('body', [])))
          set_headers(located.fetch('header', []))
        end

        # Sends the request
        # @param client  [Rest::Client]  API
        # @param save_to [String, nil]   Path of a file for the content of the answer, e.g. if it is binary: written only if the API accepts the request, and replaced
        # @return [Array(Object, Net::HTTPResponse)] Data of the answer (`nil` if it is only in the file), and answer, also for an error of the API
        # @raise [Error] File that cannot be read, or written. Only the message tells if the API has accepted the request.
        # @raise [Rest::CallError] Error of the token server
        def call(client, save_to: nil)
          with_files(@arguments[:body]) do |body|
            arguments = {**@arguments, body: body, ret: :both}
            arguments[:headers] = {**arguments[:headers], ExpectContinue::HEADER => ExpectContinue::VALUE} if body.is_a?(File) && body.size > LARGE_FILE_BYTES
            save_to.nil? ? client.call(**arguments) : saved_call(client, arguments, save_to)
          end
        rescue OAuth::TokenError
          raise
        rescue CallError => e
          # Also a content announced as JSON that is not JSON
          raise if e.response.nil?
          [e.data, e.response]
        end

        private

        # @param parameter [Hash]   Parameter
        # @param message   [String] What is wrong with its value
        # @raise [Error] Always
        def invalid(parameter, message) = raise(Error, "#{@label.call(parameter)}: #{message}")

        # ── Path, query and headers ──────────────────────────────────────────

        # @param path   [String]                     Path of the operation, for example `/items/{id}`
        # @param values [Array<Array(Hash, Object)>] Parameters of the path
        # @return [String] Path, from the URL of the API
        # @raise [Error] Value that would give another path
        def path_of(path, values)
          result = path
          values.each do |parameter, value|
            text = simple_text(parameter, value)
            invalid(parameter, 'value not valid in a path') if PATH_CHANGES.include?(text)
            result = result.gsub("{#{parameter['name']}}") { ERB::Util.url_encode(text) }
          end
          # A value has no brace: encoded
          raise Error, "parameter of the path not described by the document, or without value: #{path}" if result.match?(/\{[^{}]*\}/)
          result.delete_prefix('/')
        end

        # @param values [Array<Array(Hash, Object)>] Parameters of the query
        # @return [String, nil] Query of the URL, a text: a space is `%20`, as `+` is for forms. `nil` if none
        def query_of(values)
          pairs = values.flat_map { |parameter, value| query_pairs(parameter, value) }
          URI.encode_www_form(pairs).gsub('+', '%20') unless pairs.empty?
        end

        # @param parameter [Hash]   Parameter of the query
        # @param value     [Object] Its value
        # @return [Array<Array(String, Object)>] Names and values in the URL, according to `style` and `explode` of the document
        def query_pairs(parameter, value)
          name = parameter['name']
          style = parameter['style'] || 'form'
          explode = parameter.fetch('explode', style.eql?('form'))
          separator = {'spaceDelimited' => ' ', 'pipeDelimited' => '|'}.fetch(style, ',')
          return [[name, JSON.generate(value)]] if style.eql?('json')
          case value
          when Array
            return value.map { |item| [name, text_value(item)] } if explode
            [[name, value.map { |item| text_value(item) }.join(separator)]]
          when Hash
            return value.map { |key, item| ["#{name}[#{key}]", text_value(item)] } if style.eql?('deepObject')
            return value.map { |key, item| [key, text_value(item)] } if explode
            [[name, value.to_a.flatten(1).map { |item| text_value(item) }.join(separator)]]
          else [[name, value]]
          end
        end

        # Adds the parameters that are headers: they replace the headers with the same name
        # @param values [Array<Array(Hash, Object)>] Headers
        # @return [void]
        # @raise [Error] Several lines
        def set_headers(values)
          values.each do |parameter, value|
            text = simple_text(parameter, value)
            invalid(parameter, 'a header has only one line') if text.match?(/[\r\n]/)
            @arguments[:headers].delete_if { |name, _| name.casecmp?(parameter['name']) }
            @arguments[:headers][parameter['name']] = text
          end
        end

        # @param parameter [Hash]   Parameter of the path, or header
        # @param value     [Object] Its value
        # @return [String] Text, with the style `simple`, the only one there, or in JSON if the document says it
        def simple_text(parameter, value)
          return JSON.generate(value) if parameter['style'].eql?('json')
          case value
          when Array then value.map { |item| text_value(item) }.join(',')
          when Hash then value.map { |key, item| [key, text_value(item)].join(parameter['explode'] ? '=' : ',') }.join(',')
          else value.to_s
          end
        end

        # @param value [Object] Element of a list or of an object
        # @return [Object] Same, in JSON if it is itself a list or an object
        def text_value(value) = value.is_a?(Hash) || value.is_a?(Array) ? JSON.generate(value) : value

        # ── Body ─────────────────────────────────────────────────────────────

        # @param operation [Hash]                       Operation
        # @param values    [Array<Array(Hash, Object)>] Parameters of the body
        # @return [Hash{Symbol => Object}] Arguments of `Rest::Client#call`, empty without body
        # @raise [Error] File not found
        def body_of(operation, values)
          return {} if operation['body'].nil? || (values.empty? && !operation['body_required'])
          check_files(values)
          whole = values.find { |parameter, _| parameter['name'].empty? }
          media = {headers: {'Accept' => ACCEPT, 'Content-Type' => operation['media_type']}}
          case operation['body']
          when 'json' then {body: whole ? whole.last : fields_of(values), content_type: Mime::JSON, **media}
          when 'form' then {body: fields_of(values).transform_values { |value| value.is_a?(Array) ? value.map { |item| text_value(item) } : text_value(value) }, content_type: Mime::WWW}
          when 'multipart' then {body: values.flat_map { |parameter, value| (value.is_a?(Array) ? value : [value]).map { |item| part_of(parameter, item) } }, content_type: Mime::MULTIPART}
          when 'raw' then {body: whole&.first&.key?('file') ? Pathname.new(whole.last) : whole&.last.to_s, content_type: nil, **media}
          else raise ArgumentError, "body: #{operation['body']}"
          end
        end

        # @param values [Array<Array(Hash, Object)>] Parameters of the body
        # @return [void]
        # @raise [Error] File not found
        def check_files(values)
          values.select { |parameter, _| parameter['file'] }.each do |parameter, value|
            missing = Array(value).find { |path| !File.file?(path.to_s) }
            invalid(parameter, "no file #{missing}") if missing
          end
        end

        # @param parameter [Hash]   Parameter of a multipart body
        # @param value     [Object] Its value (an element, for a list), or the path of a file
        # @return [Array] Part, in bytes: Ruby does not mix a text and a binary file. The value of a file is its path, see `with_files`.
        def part_of(parameter, value)
          name = parameter['name'].b
          return [name, Pathname.new(value), {filename: File.basename(value).b, content_type: Document::BINARY_MEDIA}] if parameter['file']
          [name, text_value(value).to_s.b]
        end

        # @param values [Array<Array(Hash, Object)>] Parameters of the body
        # @return [Hash{String => Object}] Name in the API → value
        def fields_of(values) = values.to_h { |parameter, value| [parameter['name'], value] }

        # ── Files ────────────────────────────────────────────────────────────

        # Opens the files to send, not loaded in memory
        # @param body [Object] Body of the request: `Pathname` for a file, also as the value of a part
        # @yieldparam body [Object] Same, with open files
        # @return [Object] Result of the block
        def with_files(body)
          files = []
          open_file = ->(value) { value.is_a?(Pathname) ? open_file(value).tap { |file| files << file } : value }
          body = body.map { |part| part.is_a?(Array) ? part.map(&open_file) : part } if body.is_a?(Array)
          yield(open_file.call(body))
        ensure
          files&.each(&:close)
        end

        # @param path [Pathname] File to send
        # @return [File] Same, open
        # @raise [Error] Not readable: the request is not sent, unlike with an error of the network
        def open_file(path)
          path.open('rb')
        rescue SystemCallError => e
          raise Error, "file #{path}: not read: #{e.message}"
        end

        # Sends the request, and writes the content of the answer in a file.
        # `Client#call` gives to a file the name that the server wants: it is written in a new folder, then moved, so that it is complete as soon as it exists.
        # @param client    [Rest::Client] API
        # @param arguments [Hash]         Arguments of `Client#call`
        # @param path      [String]       Path of the file
        # @return [Array(Object, Net::HTTPResponse)] See `call`
        # @raise [Error] The file cannot be written: the message tells if the request is sent
        def saved_call(client, arguments, path)
          parent = File.dirname(path)
          raise Error, "file #{path}: no such folder, or it cannot be written" unless File.directory?(parent) && File.writable?(parent)
          raise Error, "file #{path}: it is a folder" if File.directory?(path)
          dir =
            begin
              Dir.mktmpdir('.answer', parent)
            rescue SystemCallError => e
              raise Error, "file #{path}: #{e.message}"
            end
          data, response = client.call(**arguments, save_to: File.join(dir, 'content'))
          written = Dir.children(dir).first
          File.rename(File.join(dir, written), path) if written && !response.is_a?(Net::HTTPNoContent)
          [data.is_a?(Net::ReadAdapter) ? nil : data, response]
        rescue SystemCallError => e
          raise if network_error?(e)
          raise Error, "accepted by the API, but file #{path} is not written: #{e.message}"
        ensure
          FileUtils.rm_rf(dir) if dir
        end

        # @param error [SystemCallError] Error of a call whose answer is written in a file
        # @return [Boolean] `false`: error of the file
        def network_error?(error)
          [*NetworkError::CONNECTION, Errno::EPIPE].any? { |type| error.is_a?(type) } || !NetworkError.maybe_sent?(error)
        end
      end
    end
  end
end
