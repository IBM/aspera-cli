# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'extended_value'
require_relative '../assert'
require_relative '../environment'
require_relative '../log'
require_relative '../rainbow'
require_relative '../rest/parameters'
require_relative '../oauth/client/factory'
require_relative '../secret/hider'
require_relative '../ssl'
require_relative '../temp_file_manager'

module Aspera
  module Cli
    # Settings of the process that the options of a command change: singletons, and global variable `$stdout`.
    # Where the commands of several clients run in one process (the MCP server), the options of a command apply to this command only:
    # `preserve` leaves these settings as they were.
    #
    # Not restored, on purpose:
    # - values that each `Runner` sets again: `Log` `status_line`, `Rest::Parameters` `progress_bar`, `session_cb`, `egress_cb`, `retry_delay_cb` and `spinner_cb`, extended values `@preset:` and `@vault:`
    # - what must stay: secret values hidden in logs (`Secret::Hider`), extended values disabled by the server, security level (locked), temporary files created (`TempFileManager`)
    # - what only level `low` sets (`sdk.folder`, `sdk.locations`, `plugin.folder`, `pid_file`...): a client can already run any code at this level
    #
    # The settings of a bundle are added by its code when it is loaded (`add`).
    # `spec/process_settings_spec.rb` fails for an option with an `on_set` callback that is not classified there: add the setting that it writes here.
    class ProcessSettings
      # @!attribute name  [String] Where the setting is, e.g. `Log.level`
      # @!attribute read  [#call]  Returns the value
      # @!attribute write [#call]  Sets a value returned by `read`
      Setting = Struct.new(:name, :read, :write)
      # Setting of a bundle, with its value when it was added
      Added = Struct.new(:setting, :initial)

      class << self
        # Settings of a singleton or a module, with accessors `<name>` and `<name>=`
        # @param holder [Object] Singleton instance, or module
        # @param names  [Array<Symbol>] Names of the accessors
        # @return [Array<Setting>]
        def accessors(holder, *names)
          label = (holder.is_a?(Module) ? holder : holder.class).name.delete_prefix("#{Aspera.name}::")
          names.map { |name| Setting.new("#{label}.#{name}", -> { holder.public_send(name) }, ->(value) { holder.public_send(:"#{name}=", value) }) }
        end

        # @return [Array<Setting>] Settings of the framework, in the order they are restored
        def framework_settings
          @framework_settings ||= [
            # A new logger (option `logger`) has the level of the current one and the default formatter: first
            Setting.new('Log.logger_type', -> { Log.instance.logger_type }, ->(value) { Log.instance.logger_type = value }),
            Setting.new('Log.level', -> { Log.instance.level }, ->(value) { Log.instance.level = value }),
            # The formatter of the logger already hides secrets: `Log#formatter=` would wrap it again
            Setting.new('Log.formatter', -> { Log.log.formatter }, ->(value) { Log.log.formatter = value }),
            # The secret values declared by the command are hidden in its result, those of the server in all results. In logs, they stay hidden
            *accessors(Secret::Hider.instance, :log_secrets, :declared_values),
            *accessors(
              Rest::Parameters.instance,
              :user_agent, :download_partial_suffix, :retry_on_error, :retry_on_timeout, :retry_on_unavailable, :retry_on_rate_limit, :retry_max, :retry_sleep
            ),
            # Keys set by option `http`: a key added since the capture is kept (e.g. a default set when a file is loaded)
            Setting.new('OAuth::Factory.parameters', -> { OAuth::Factory.instance.parameters.dup }, ->(value) { OAuth::Factory.instance.parameters.merge!(value) }),
            *accessors(SSL, :extra_options),
            *accessors(Environment.instance, :url_method, :browser_command, :web_auth, :hidden_silent, :file_illegal_characters),
            *accessors(Environment, :unicode),
            *accessors(TempFileManager.instance, :cleanup_on_exit, :expiry_sec, :global_temp),
            # The reader returns `nil` for `none`
            Setting.new('ExtendedValue.default_decoder', -> { ExtendedValue.instance.default_decoder }, ->(value) { ExtendedValue.instance.default_decoder = value || :none }),
            *accessors(Rainbow, :enabled),
            # Destination of the results (`out.file`), also the one of the responses of the MCP server with transport `stdio`
            Setting.new('$stdout', -> { $stdout }, ->(value) { $stdout = value })
          ].freeze
        end

        # Add the settings of a bundle: state of its classes that its options write.
        # Called when the code of the bundle is loaded: before its options are set, also by the command that loads it.
        # So that `restore` also sets it back when the bundle was loaded after `capture`, the value when it is added is kept.
        # A name already added is ignored (code loaded twice).
        # @param name  [String] Where the setting is, e.g. `Node::Api.api_options`
        # @param read  [#call]  Returns the value (a copy of a mutable value)
        # @param write [#call]  Sets a value returned by `read`
        # @return [nil]
        def add(name, read:, write:)
          return if added.key?(name)
          @added = added.merge(name => Added.new(Setting.new(name, read, write), read.call)).freeze
          nil
        end

        # @return [Array<Setting>] Settings of the framework and of the bundles loaded
        def settings = framework_settings + added.values.map(&:setting)

        # @return [Hash{String => Object}] Values of the settings, by name
        def capture = settings.to_h { |setting| [setting.name, setting.read.call] }

        # Set back the settings that changed
        # @param saved [Hash{String => Object}] Values returned by `capture`; a setting added since has the value it had when it was added
        # @return [nil]
        def restore(saved)
          settings.each do |setting|
            value = saved.fetch(setting.name) { added.fetch(setting.name).initial }
            setting.write.call(value) unless setting.read.call == value
          end
          nil
        end

        # Execute the block, then leave the settings as they were, also if it fails
        # @return [Object] Value of the block
        def preserve
          saved = capture
          begin
            yield
          ensure
            restore(saved)
          end
        end

        private

        # @return [Hash{String => Added}] Settings added by bundles, by name; replaced as a whole (a new Hash), not changed: read by calls that run at the same time
        def added = @added ||= {}.freeze
      end
    end
  end
end
