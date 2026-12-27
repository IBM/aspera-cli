# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Bundle outside the gem that uses the public plugin API (`lib/aspera/plugin_api.yaml`) as an external plugin does:
# files required by name, from the load path of the gem. Run with `ascli` by `spec/plugin_api_contract_spec.rb`.

require 'aspera/bundle_registry'
require 'aspera/cli/info'
require 'aspera/cli/plugins/base'
require 'aspera/cli/plugins/basic_auth'
require 'aspera/cli/security'
require 'aspera/log'
require 'aspera/rest'
require 'aspera/secret/hider'
# Code of the dependency, in another plugin folder
Aspera::BundleRegistry.require_bundle(:api_contract_lib, 'shared.rb')

module Aspera
  module Plugins
    module ApiContract
      # Options of a module included in plugins, as the bundle `browser_login` does
      module Mixin
        extend Cli::Option::Declarator

        class << self
          # @param base [Class] Plugin class that includes the module
          def included(base)
            super
            base.use_options(self) if base.is_a?(Class)
          end
        end

        option :contract_mixin, description: 'Option of a module', default: 'mixed'
      end

      # Commands of the bundle
      class Commands < Cli::Plugins::Base
        include Cli::Plugins::BasicAuth
        include Mixin

        # Identifier of the value of `kept save`
        KEPT_ID = 'api_contract_kept'

        describe_option :url, 'URL of the server of the contract'
        option :contract_flag, description: 'A boolean', allowed: Cli::Option::Type::BOOLEAN, default: false
        option :contract_list, description: 'A list', allowed: Cli::Option::Type::STRING_ARRAY
        option :contract_count, description: 'An integer', allowed: Integer, default: 1
        option :contract_old, description: 'A deprecated option', deprecation: {last: '0.9.0', message: 'use --contract-count'}

        command :values, description: 'Values of the options'
        command :result, description: 'A result of each type', arguments: [{name: :type}]
        command :fail, description: 'An error of each type', arguments: [{name: :kind}]
        commands_under :kept, description: 'A value kept between runs' do
          command :save, description: 'Save the value', arguments: [{name: :value}]
          command :load, description: 'Load the value'
          command :delete, description: 'Delete the value'
        end
        command :copy, description: 'Copy a file, as allowed by the security level', arguments: [{name: :source}, {name: :destination}]
        command :login, description: 'Save a session with a token', arguments: [{name: :token}]
        command :info, description: 'The saved session, its token logged'
        command :logout, description: 'Delete the saved session'
        command :api, description: 'GET on the API of option url (development)', arguments: [{name: :path, description: 'Path with its query'}]
        command :rest, description: 'Calls of the REST API of option url, with basic authentication'
        command :secret, description: 'A secret hidden in the logs and the results', arguments: [{name: :value}]
        command :service, description: 'GET with the password of option password on a service: URL fixed in the code (here, given by the spec)', arguments: [{name: :service}]
        command :engine, description: 'Version of the plugin API, configuration folder, messages of the formatter, code of the dependency'

        def action_values(**)
          Cli::Result::SingleObject.new({
            'flag'  => options.get_option(:contract_flag),
            'list'  => options.get_option(:contract_list),
            'count' => options.get_option(:contract_count),
            'mixin' => options.get_option(:contract_mixin)
          })
        end

        def action_result(type:, **)
          case type
          when 'object'  then Cli::Result::SingleObject.new({'name' => 'one'})
          when 'list'    then Cli::Result::ObjectList.new([{'name' => 'one'}, {'name' => 'two'}])
          when 'values'  then Cli::Result::ValueList.new(%w[one two], name: 'name')
          when 'status'  then Cli::Result::Status.new('modified')
          when 'success' then Cli::Result::Success.new
          when 'text'    then Cli::Result::Text.new('some text')
          when 'empty'   then Cli::Result::Empty.new
          when 'auto'    then Cli::Result.auto([{'name' => 'one'}])
          else raise Cli::BadArgument, "unknown type: #{type}"
          end
        end

        def action_fail(kind:, **)
          case kind
          when 'error'      then raise Cli::Error, 'contract error'
          when 'argument'   then raise Cli::BadArgument, 'contract argument'
          when 'identifier' then raise Cli::BadIdentifier.new('item', 'contract')
          else raise Cli::BadArgument, "unknown kind: #{kind}"
          end
        end

        def action_kept_save(value:, **)
          persistency.put(KEPT_ID, value)
          Cli::Result::Status.new('saved')
        end

        def action_kept_load(**)
          value = persistency.get(KEPT_ID)
          value.nil? ? Cli::Result::Empty.new : Cli::Result::Text.new(value)
        end

        def action_kept_delete(**)
          persistency.delete(KEPT_ID)
          Cli::Result::Status.new('deleted')
        end

        def action_copy(source:, destination:, **)
          content = File.binread(Cli::Security.instance.readable_path(source))
          File.binwrite(Cli::Security.instance.writable_path(destination), content)
          Cli::Result::Status.new('copied')
        end

        def action_login(token:, **)
          saved = session_store.save({'token' => token, 'user' => 'contract'})
          Cli::Result::Status.new("logged in at #{saved['saved']}")
        end

        def action_info(**)
          session = session_store.load
          Log.log.warn { "contract token: #{session['token']}" }
          Cli::Result::SingleObject.new(session)
        end

        def action_logout(**)
          session_store.delete
          Cli::Result::Status.new('logged out')
        end

        def action_api(path:, **)
          api_result(path) { |subpath, query| Rest::Client.new(base_url: options.get_option(:url, mandatory: true)).read(subpath, query) }
        end

        def action_rest(**)
          api = basic_auth_api
          created = api.create('items', {'name' => 'three'})
          listed = api.read('items', {'name' => 'one'})
          echo, http = Rest::Client.new(base_url: options.get_option(:url, mandatory: true), headers: {'X-Contract' => 'yes'}, pace: 0.01)
            .call(operation: 'GET', subpath: 'echo', ret: :both)
          Cli::Result::SingleObject.new({'created' => created['created'], 'listed' => listed.first['name'], 'header' => echo['header'], 'code' => http.code})
        end

        def action_service(service:, **)
          secret = options.get_option(:password, mandatory: true)
          api = Rest::Client.new(base_url: Cli::Security.instance.service_url(service), headers: {'X-Contract' => secret})
          Cli::Result::SingleObject.new({'received' => api.read('echo')['header'].eql?(secret)})
        end

        def action_secret(value:, **)
          Secret::Hider.instance.add_secret_values(value)
          Log.log.warn { "contract secret: #{value}" }
          Cli::Result::Text.new(Secret::Hider.instance.hide_secrets_in_string("contract value: #{value}"))
        end

        def action_engine(**)
          formatter.display_status('contract status')
          formatter.long_operation('contract operation')
          formatter.long_operation(action: :success)
          Cli::Result::SingleObject.new({
            'plugin_api'  => Cli::Info::PLUGIN_API_VERSION,
            'main_folder' => File.directory?(context.main_folder),
            'dependency'  => ApiContractLib::Shared.value
          })
        end
      end
    end
  end
end
