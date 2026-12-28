# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../assert'
require_relative '../log'
require_relative '../dot_container'
require_relative '../secret/hider'
require_relative 'security'
require_relative 'preset_manager'
require_relative 'extended_value'
require_relative 'deprecation'
require_relative 'info'
require 'json'

module Aspera
  module Cli
    # Mixin for Config plugin: preset CRUD actions
    module PresetActions
      class << self
        def included(base) = base.extend(ClassMethods)
      end

      # Class-level DSL methods added to the plugin class that includes this module.
      module ClassMethods
        # Descriptions of the arguments of preset commands
        PRESET_NAME_DESCRIPTION = 'Preset name, or GLOBAL for the global default preset'
        PARAM_NAME_DESCRIPTION = 'Option name, or dot-path in an option'
        private_constant :PRESET_NAME_DESCRIPTION, :PARAM_NAME_DESCRIPTION

        # Declare `config preset` and its sub-commands
        def preset_commands
          command :preset, description: 'Manage configuration presets'
          commands_under :preset do
            command :list,     description: 'List all presets', action: ->(**) { Result::ValueList.new(presets.config_presets.keys, name: 'name') }
            command :overview, description: 'Show all options from all presets'
            command :lookup,   description: 'Find preset matching URL and username',
              arguments: [{name: :criteria, description: 'URL and username of the preset to find', type: Hash, schema: Schema::Registry::PRESET_LOOKUP_CRITERIA}]
            command :secure,   description: 'Move secrets to vault', security: :low,
              arguments: [{name: :config_name, description: 'Preset to secure (default: all presets)', mandatory: false, complete: :preset}]
            command :show,       description: 'Show a preset',
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset}]
            command :delete,     description: 'Delete a preset', security: :low,
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset}]
            command :get,        description: 'Show a single parameter of a preset',
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset}, {name: :param_name, description: PARAM_NAME_DESCRIPTION, complete: :preset_parameter}]
            command :unset,      description: "Remove a parameter from a preset (#{Deprecation.new(last: Deprecation::CONFIG_COMMANDS_LAST, message: 'use set <name> <param> @none:')})", security: :low,
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset}, {name: :param_name, description: PARAM_NAME_DESCRIPTION, complete: :preset_parameter}]
            command :set, description: 'Merge into presets: <Hash> of presets, <name> <Hash>, or <name> <param> <value> (@none: removes)', security: :low,
              arguments: [{name: :name, description: 'Preset name, or Hash of presets to merge', type: [String, Hash], complete: :preset},
                          {name: :param_name, description: 'Option name (dot-path), or Hash of options', type: [String, Hash], mandatory: false, omit_absent: true, complete: :preset_parameter},
                          {name: :param_value, description: 'Value of the option, `@none:` removes it', type: nil, mandatory: false, omit_absent: true, evaluate: :smart, value_of: :param_name}]
            command :initialize, description: "Initialize a preset with a value (#{Deprecation.new(last: Deprecation::CONFIG_COMMANDS_LAST, message: 'use delete, then set <name> <Hash>')})", security: :low,
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset}, {name: :preset, description: 'Options and values of the preset', type: Hash}]
            command :update,     description: "Update a preset with option values (#{Deprecation.new(last: Deprecation::CONFIG_COMMANDS_LAST, message: 'use set <name> <Hash>')})", security: :low,
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset}]
            command :ask,        description: 'Ask for option values interactively', security: :low,
              arguments: [{name: :name, description: PRESET_NAME_DESCRIPTION, type: :identifier, complete: :preset},
                          {name: :option_names, description: 'Names of the options whose value is asked', multiple: true, interactive: true}]
          end
        end
      end

      # Used to identify the global default preset keyword
      GLOBAL_DEFAULT_KEYWORD = 'GLOBAL'
      # Display columns for preset overview
      CONF_OVERVIEW_KEYS = %w[preset parameter value].freeze
      # Keys of the criteria for preset lookup
      LOOKUP_KEYS = %w[url username].freeze
      # Parameters of a preset whose value is shown to a client at security levels `medium` and `high`: they tell which service and account the preset is for.
      # Comments (`_comment`) are shown too, and sections `default` and `config`, which hold no value of a service.
      SHOWN_KEYS = %w[url username].freeze
      # Last released version without deprecation of preset commands `update`, `initialize` and `unset`
      # Default of an argument not given (`omit_absent`), different from `nil` (`@none:`)
      NOT_GIVEN = Object.new.freeze

      def action_preset_overview(**)
        # Secrets hidden by key name here: the key becomes the value of column `parameter`
        data = formatter.hide_secrets(presets.config_presets)
        result = []
        data.each do |config, preset|
          shown_preset(config, preset).each do |parameter, value|
            result.push(CONF_OVERVIEW_KEYS.zip([config, parameter, value]).to_h)
          end
        end
        Result::ObjectList.new(result, fields: CONF_OVERVIEW_KEYS)
      end

      # @param criteria [Hash] `url` and `username` of the preset to find
      def action_preset_lookup(criteria:, **)
        Aspera.assert((criteria.keys - LOOKUP_KEYS).empty? && (LOOKUP_KEYS - criteria.keys).empty?, type: BadArgument) { "Expected keys: #{LOOKUP_KEYS.join(', ')}" }
        result = presets.lookup_preset(url: criteria['url'], username: criteria['username'])
        Aspera.assert(!result.nil?, type: EntityNotFound) { 'no such config found' }
        Result::SingleObject.new(shown_preset(nil, result))
      end

      # @raise [BadArgument] A secret is to be moved, but option `vault` has no default store, or a read only one
      def action_preset_secure(config_name: nil, **)
        cp = presets.config_presets
        preset_names =
          if config_name.nil?
            cp.keys
          else
            config_name = preset_name(config_name)
            raise Cli::BadArgument, "no such preset: #{config_name}" unless cp.key?(config_name)
            [config_name]
          end
        moved = 0
        preset_names.each do |preset_name|
          preset = cp[preset_name]
          next unless preset.is_a?(Hash)
          moved += preset.keys.count { |option_name| secure_preset_option(preset, preset_name, option_name, required: true) }
          remaining = clear_secrets(preset)
          Log.log.warn { "#{preset_name}: not moved to the vault, still in the preset: #{remaining.join(', ')}" } unless remaining.empty?
        end
        return Result::Status.new('No secret to move to the vault.') if moved.zero?
        Result::Status.new('Secrets secured in vault: Make sure to save the vault password securely.')
      end

      private

      # Extended value: the rest is the value as is
      VALUE_AS_IS = '@val:'
      private_constant :VALUE_AS_IS

      # @param name   [String]  preset name, or `GLOBAL` for the global default preset
      # @param create [Boolean] `true` for an action writing in the preset: the global default preset is declared and created if needed
      # @return [String] preset name
      def preset_name(name, create: false)
        return name unless name.eql?(GLOBAL_DEFAULT_KEYWORD)
        presets.global_default_preset(create: create)
      end

      # What a command shows of a preset: all of it at security level `low`, else the names of its parameters, with the values of `SHOWN_KEYS` and of comments only
      # (see `Security#shown_configuration`).
      # @param name [String, nil]         Name of the preset, or of a section of the configuration file
      # @param data [Object]              Preset, or a part of it
      # @param key  [String, Symbol, nil] Name of `data` in the preset
      # @return [Object] `data`, or a copy with values hidden
      def shown_preset(name, data, key = nil)
        return data if [PresetManager::Key::DEFAULTS, PresetManager::Key::CONFIG].include?(name)
        Security.instance.shown_configuration(data, key) { |parameter| SHOWN_KEYS.include?(parameter.to_s) || parameter.to_s.start_with?(PresetManager::Key::META_PREFIX) }
      end

      # A preset is evaluated when used, maybe at a lower security level (e.g. on the command line): it cannot hold what the current level refuses.
      # @param param_name  [String, Symbol] Option name, or dot-path in an option (e.g. `ui.command`)
      # @param param_value [Object] Value to store
      # @raise [BadArgument] If the option, a sub-option (`x-security` in schema), or the value, is refused at current security level
      def check_preset_entry(param_name, param_value)
        path = param_name.to_s.tr('-', '_').split(DotContainer::SEPARATOR)
        option_name = path.first.to_sym
        # Value of the option, from the sub-option given by dot-path
        option_value = path.drop(1).reverse.inject(param_value) { |value, key| {key => value} }
        VaultManager.declare_secrets(option_value) if option_name.eql?(:vault)
        options.option_def(option_name).check_security(option_value) if options.option_declared?(option_name)
        Security.instance.check_stored_value(param_value, "preset option #{option_name}")
      end

      # If `option_name` denotes a secret (e.g. `password`, `token`, `private_key`) and the vault is configured,
      # move the clear-text value into the vault and replace it with a @vault: reference.
      # @param preset      [Hash]   the preset hash (modified in place)
      # @param preset_name [String] name used as base for the vault label
      # @param option_name [String] option key to inspect
      # @param required    [Boolean] `true`: raise if there is no vault, or a read only one, else the value is kept
      # @return [Boolean] `true` if the secret was moved
      def secure_preset_option(preset, preset_name, option_name, required: false)
        return false unless Secret::Hider.instance.secret_name?(option_name)
        # Vault password is not saved in vault
        return false if option_name.eql?('vault_password')
        # Never auto-secure the global preset: it holds vault credentials themselves
        # Checked before opening the vault, which may not be usable yet (e.g. vault_password not set)
        return false if presets.global_preset?(preset_name)
        value = preset[option_name]
        # Not a secret, e.g. a boolean, or no value
        return false unless value.is_a?(String) || value.is_a?(Numeric)
        # Evaluated in the preset, but not in the vault: not moved
        return false if value_reference?(value.to_s)
        value = value.to_s.delete_prefix(VALUE_AS_IS)
        if vault.nil?
          raise Cli::BadArgument, "#{preset_name}.#{option_name}: option vault: a default store is required" if required
          return false
        end
        if vault.read_only?
          raise Cli::BadArgument, "#{preset_name}.#{option_name}: the default store of option vault is read only" if required
          Log.log.warn { "#{preset_name}.#{option_name}: secret kept in the preset, as the default store of option vault is read only" }
          return false
        end
        vault_label = preset_name
        incr = 0
        until vault.get(label: vault_label, exception: false).nil?
          vault_label = "#{preset_name}#{incr}"
          incr += 1
        end
        Log.log.info { "Securing #{preset_name}.#{option_name} -> vault label: #{vault_label}" }
        vault.set({label: vault_label, password: value}) # HashiCorpIgnore
        preset[option_name] = "@vault:#{vault_label}.password"
        true
      end

      # Secrets that are still in clear in a preset: nested (e.g. `transfer.password`), or in the global preset, which are not moved to the vault
      # @param values [Object] Preset, or a part of it
      # @param path   [Array<String>] Names of the keys of this part
      # @return [Array<String>] Dot-paths
      def clear_secrets(values, path = [])
        return values.flat_map { |key, value| clear_secrets(value, path + [key.to_s]) } if values.is_a?(Hash)
        return [] unless values.is_a?(String) && Secret::Hider.instance.secret_name?(path.last)
        value_reference?(values) ? [] : [path.join(DotContainer::SEPARATOR)]
      end

      # @param value [String] Value in a preset
      # @return [Boolean] `true` if the preset does not have the value itself, but where to find it (e.g. `@vault:`, `@file:`, `@env:`)
      def value_reference?(value)
        value.delete_prefix(VALUE_AS_IS).start_with?('@vault:') || (ExtendedValue.instance.extended?(value) && !value.start_with?(VALUE_AS_IS))
      end

      # Presets are changed by the block completely, or not at all if it fails (e.g. the vault cannot be opened):
      # the configuration file is saved also after an error, a secret would stay there in clear.
      def all_or_nothing
        cp = presets.config_presets
        before = Marshal.load(Marshal.dump(cp))
        done = false
        result = yield
        done = true
        result
      ensure
        cp.replace(before) unless done
      end

      public

      def action_preset_show(name:, **)
        name = preset_name(name)
        cp = presets.config_presets
        raise Cli::BadArgument, "no such preset: #{name}" unless cp.key?(name)
        Result::SingleObject.new(shown_preset(name, cp[name]))
      end

      def action_preset_delete(name:, **)
        name = preset_name(name)
        raise Cli::BadArgument, "no such preset: #{name}" unless presets.config_presets.key?(name)
        delete_preset(name)
        Result::Status.new("Deleted: #{name}")
      end

      def action_preset_get(name:, param_name:, **)
        name = preset_name(name)
        cp = presets.config_presets
        raise Cli::BadArgument, "no such preset: #{name}" unless cp.key?(name)
        value = cp[name][param_name]
        # A key given with a dot path (e.g. `sdk.folder`) is stored in a sub-hash
        if value.nil? && param_name.to_s.include?(DotContainer::SEPARATOR)
          value = param_name.to_s.split(DotContainer::SEPARATOR).inject(cp[name]) do |current, key|
            current.is_a?(Hash) ? current[key] : nil
          end
        end
        raise Cli::BadArgument, "no such option in preset #{name}: #{param_name}" if value.nil?
        # Hidden from a client: not evaluated either (e.g. a reference to the vault)
        shown = shown_preset(name, value, param_name.to_s.split(DotContainer::SEPARATOR).last)
        return Result.auto(shown) unless shown.eql?(value)
        case value
        when Numeric, String
          value = ExtendedValue.instance.evaluate(value.to_s, context: 'preset')
          # A secret has no key name in a text result: declared, so that it is hidden
          Secret::Hider.instance.add_secret_values(value) if Secret::Hider.instance.secret?(param_name, value)
          # The value of an extended value can be of another type, e.g. `null` for `@none:`, a list for `@json:`
          return Result.auto(value)
        end
        # e.g. a list (`ssh_keys`), a Boolean
        Result.auto(value)
      end

      def action_preset_unset(name:, param_name:, **)
        Log.log.warn { "Command preset unset is #{Deprecation.new(last: Deprecation::CONFIG_COMMANDS_LAST, message: "use: #{Info::CMD_NAME} config preset set #{shell_word(name)} #{shell_word(param_name)} @none:")}" }
        name = preset_name(name)
        cp = presets.config_presets
        raise Cli::BadArgument, "no such preset: #{name}" unless cp.key?(name)
        cp[name].delete(param_name)
        Result::Status.new("Removed: #{name}: #{param_name}")
      end

      # Merge into presets (JSON Merge Patch: a value `nil` removes the key), with one of:
      # - `name` is a Hash: presets by name (a preset `nil` is deleted)
      # - `name` and `param_name` is a Hash: parameters of the preset
      # - `name`, `param_name` and `param_value`: one parameter (dot-path), asked if not given
      # @param name        [String, Hash] Preset name, or presets
      # @param param_name  [String, Hash] Parameter name (dot-path), or parameters, not given for presets
      # @param param_value [Object]       Value of the parameter, `nil` removes it
      def action_preset_set(name:, param_name: NOT_GIVEN, param_value: NOT_GIVEN, **)
        if name.is_a?(Hash)
          raise Cli::BadArgument, 'set <presets>: no other argument expected' unless param_name.equal?(NOT_GIVEN)
          all_or_nothing { name.each { |preset, values| merge_preset(preset, values) } }
          return Result::Status.new("Updated: #{name.keys.join(', ')}")
        end
        raise Cli::BadArgument, 'set <name>: expecting <Hash> of parameters, or <param> <value>' if param_name.equal?(NOT_GIVEN)
        if param_name.is_a?(Hash)
          raise Cli::BadArgument, 'set <name> <Hash>: no other argument expected' unless param_value.equal?(NOT_GIVEN)
          all_or_nothing { merge_preset(name, param_name) }
          return Result::Status.new("Updated: #{preset_name(name)}")
        end
        param_value = options.get_next_argument('param_value', validation: nil, evaluate: :smart, types: Parser.types_by_name(param_name.split(DotContainer::SEPARATOR).last.to_s)) if param_value.equal?(NOT_GIVEN)
        name = preset_name(name, create: true)
        # Key names are not secrets: converted, or split with dot-notation, a secret would not be hidden in results
        Security.instance.check_secret_processing('preset parameter name', hint: 'give a name that is not a secret') do
          Secret::Hider.instance.contains_secret?(param_name)
        end
        param_name = Parser.option_line_to_name(param_name)
        check_preset_entry(param_name, param_value) unless param_value.nil?
        all_or_nothing do
          presets.set_key(name, param_name, param_value)
          secure_preset_option(presets.config_presets[name], name, param_name)
        end
        Result::Nothing.new
      end

      def action_preset_initialize(name:, preset:, **)
        Log.log.warn { "Command preset initialize is #{Deprecation.new(last: Deprecation::CONFIG_COMMANDS_LAST, message: "use: #{Info::CMD_NAME} config preset delete #{shell_word(name)}, then: #{Info::CMD_NAME} config preset set #{shell_word(name)} <Hash>")}" }
        name = preset_name(name, create: true)
        cp = presets.config_presets
        Log.log.warn { "configuration already exists: #{name}, overwriting" } if cp.key?(name)
        Aspera.assert_type(preset, Hash, type: Cli::BadArgument) { 'preset' }
        preset.each { |k, v| check_preset_entry(k, v) }
        cp[name] = preset
        Result::Status.new("Initialized: #{name}")
      end

      # Deprecated: options placed after `update` are merged into the preset.
      def action_preset_update(name:, **)
        values = options.unprocessed_options_with_value(after_command: true)
        Log.log.warn { "Command preset update is #{Deprecation.new(last: Deprecation::CONFIG_COMMANDS_LAST, message: "use: #{set_command_hint(name, values)}")}" }
        all_or_nothing { merge_preset(name, values) }
        Result::Status.new("Updated: #{preset_name(name)}")
      end

      def action_preset_ask(name:, option_names:, **)
        name = preset_name(name, create: true)
        cp = presets.config_presets
        cp[name] ||= {}
        # Option names are only known at runtime: cannot be declared as interactive arguments
        options.with_interactive do
          option_names.each do |option_name|
            option_value = options.get_interactive(option_name)
            # Answers already given are kept
            all_or_nothing do
              cp[name][option_name] = option_value
              secure_preset_option(cp[name], name, option_name)
            end
          end
        end
        Result::Status.new("Updated: #{name}")
      end

      private

      # Merge parameters into a preset (JSON Merge Patch), or delete it.
      # @param name   [String]    Preset name
      # @param values [Hash, nil] Parameters: option names, a value `nil` removes the parameter. `nil`: delete the preset.
      def merge_preset(name, values)
        raise Cli::BadArgument, "section #{PresetManager::Key::CONFIG} is managed by #{Info::CMD_NAME}" if name.to_s.eql?(PresetManager::Key::CONFIG)
        name = preset_name(name.to_s, create: !values.nil?)
        return delete_preset(name) if values.nil?
        Aspera.assert_type(values, Hash, type: Cli::BadArgument) { "parameters of preset #{name}" }
        values = values.transform_keys { |k| Parser.option_line_to_name(k.to_s) }
        Log.dump(:values, values)
        values.each { |k, v| check_preset_entry(k, v) unless v.nil? }
        cp = presets.config_presets
        cp[name] ||= {}
        Aspera.assert_type(cp[name], Hash, type: Cli::BadArgument) { "preset #{name}" }
        merge_patch!(cp[name], PresetManager.stringify_secrets(nil, values))
        values.each { |k, v| secure_preset_option(cp[name], name, k) unless v.nil? }
        nil
      end

      # Merge `patch` into `target` (RFC 7396 JSON Merge Patch): a value `nil` removes the key, a `Hash` is merged.
      # @param target [Hash] Modified in place
      # @param patch  [Hash]
      # @return [Hash] target
      def merge_patch!(target, patch)
        patch.each do |key, value|
          if value.nil? then target.delete(key)
          elsif value.is_a?(Hash) then target[key] = merge_patch!(target[key].is_a?(Hash) ? target[key] : {}, value)
          else target[key] = value
          end
        end
        target
      end

      # Delete a preset, and default declarations referring to it.
      # @param name [String] Preset name
      def delete_preset(name)
        cp = presets.config_presets
        cp.delete(name)
        defaults = cp[PresetManager::Key::DEFAULTS]
        defaults&.select { |_, preset_name| preset_name.eql?(name) }&.each_key do |plugin|
          defaults.delete(plugin)
          Log.log.info { "Removed: #{PresetManager::Key::DEFAULTS}: #{plugin}" }
        end
        nil
      end

      # Command to use instead of the deprecated `preset update`, without secret values.
      # Secret parameters are named after the command: in logs, the value of a secret parameter is hidden.
      # @param name   [String] Preset name
      # @param values [Hash]   Values taken from options
      # @return [String] e.g. `ascli config preset set p1 @: url=https://example.com username=bob, and secret parameters: password`
      def set_command_hint(name, values)
        secrets, others = DotContainer.new(values).to_dotted.partition do |path, value|
          Secret::Hider.instance.secret?(path.to_s.split(DotContainer::SEPARATOR).last, value)
        end
        assignments = others.map do |path, value|
          value = "@json:#{JSON.generate(value)}" if value.is_a?(Array) || value.is_a?(Hash)
          value = '@none:' if value.nil?
          shell_word("#{path}=#{value}")
        end
        hint = [Info::CMD_NAME, 'config', 'preset', 'set', shell_word(name), '@:', *assignments].join(' ')
        hint = "#{hint}, and secret parameters (e.g. with @secret: or @val:@vault:): #{secrets.map(&:first).join(', ')}" unless secrets.empty?
        hint
      end

      # @param word [String] Word of a command line
      # @return [String] Word, quoted for a shell only if needed
      def shell_word(word)
        word.match?(%r{\A[\w@:/.,=+%-]+\z}) ? word : "'#{word.gsub("'") { %q('\\'') }}'"
      end
    end
  end
end
