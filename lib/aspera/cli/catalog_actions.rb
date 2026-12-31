# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'parser'
require_relative 'plugins/factory'
require_relative 'result'
require_relative 'security'
require_relative '../assert'
require_relative '../log'

module Aspera
  module Cli
    # Mixin for Config plugin: commands `config commands` and `config options`, the catalog of what `ascli` accepts
    module CatalogActions
      def action_commands(plugin_name: nil, command_path: nil, **)
        plugin_names = Plugins::Factory.instance.plugin_list
        unless plugin_name.nil?
          Aspera.assert_values(plugin_name.to_sym, plugin_names, type: Cli::BadArgument)
          plugin_names = [plugin_name.to_sym]
        end
        words = Array(command_path).map(&:to_sym)
        Aspera.assert(words.empty? || plugin_names.length.eql?(1), type: Cli::BadArgument) { 'command path requires a plugin name' }
        expand_mounts = options.get_option(:expand_mounts)
        commands = plugin_names.flat_map do |name|
          begin
            reg = Plugins::Factory.instance.plugin_class(name).command_registry
          rescue Cli::Error => e
            # Named plugin: the error; else the plugin is left out
            raise if plugin_name
            Log.log.warn(e.message)
            next []
          end
          plugin_command_rows(name, reg, prefix: listed_command_path(name, reg, words), expand_mounts: expand_mounts)
        end
        Result::ObjectList.new(commands, fields: %w[syntax description])
      end

      # @param name          [Symbol]            Plugin name
      # @param reg           [Command::Registry] Registry of the plugin
      # @param prefix        [Array<Symbol>]     Command path to list, empty for all commands
      # @param expand_mounts [Boolean]           `true`: the commands of mounts are listed, else one line for each mount
      # @return [Array<Hash{Symbol => String}>] `syntax` and `description` of each command
      def plugin_command_rows(name, reg, prefix: [], expand_mounts: false)
        paths = prefix.empty? || reg.children_of(prefix).any? ? reg.leaf_paths(prefix, expand_mounts: expand_mounts) : [prefix]
        # Commands refused by security level are not proposed
        paths = paths.select { |path| path.each_index.all? { |i| Security.instance.allowed?(reg[path[0, i + 1]]&.security) } }
        paths.map do |path|
          mount = expand_mounts ? nil : reg.mount_at(path)
          description = reg[path]&.description.to_s
          if mount
            target = mount.plugin.plugin_name
            description = "#{description} (see: #{command_syntax(target, mount.registry, mount.at)})"
          end
          {
            syntax:      command_syntax(name, reg, path) + (mount ? ' <command...>' : ''),
            description: description
          }
        end
      end

      # Command path to list, from words that may include positional arguments, as on a command line.
      # e.g. `faspex5 packages receive ALL` lists `faspex5 packages receive`.
      # @param name  [Symbol]          plugin name
      # @param reg   [Command::Registry] registry of plugin
      # @param words [Array<Symbol>]   sub-commands (or aliases), possibly mixed with their arguments
      # @return [Array<Symbol>] command path
      # @raise [Cli::BadArgument] if a word is neither a sub-command nor an expected argument
      def listed_command_path(name, reg, words)
        path, unknown = reg.command_path(words)
        unless unknown.nil?
          allowed = reg.children_of(path).keys
          raise Cli::BadArgument, Parser.multi_choice_assert_msg("no such command: #{[name, *path, unknown].join(' ')}#{Parser.did_you_mean(unknown.to_s, allowed)}", allowed)
        end
        path
      end

      # Build syntax by interleaving each path segment with the arguments declared on that node
      # @param name [String, Symbol]       plugin name
      # @param reg  [Command::Registry]      registry of plugin
      # @param path [Array<Symbol>]        command path
      # @return [String] e.g. `node access_keys do <access_key_id> ls <path>`
      def command_syntax(name, reg, path)
        tokens = [name.to_s]
        path.each_index do |i|
          tokens << path[i].to_s
          reg.arguments_at(path[0, i + 1]).each { |a| tokens << a.syntax }
        end
        tokens.join(' ')
      end

      def action_options(plugin_name:, **)
        # Instantiate the plugin so that it registers all its options in context.options
        Plugins::Factory.instance.create(plugin_name.to_sym, context: context)
        rows = context.options.declared_options.flat_map do |sym, opt|
          row = {
            'option'      => "--#{sym.to_s.tr('_', '-')}",
            'description' => opt.description.to_s
          }
          row['allowed']     = opt.allowed_info unless opt.allowed_info.nil?
          row['deprecated']  = opt.deprecation.after if opt.deprecation
          row['replacement'] = opt.deprecation.message if opt.deprecation
          # Keys of a `Hash` option, as in help, not for a deprecated option
          keys = opt.deprecation ? [] : context.options.help_keys(sym).map { |key| {'option' => key[:name], 'description' => key[:description], 'allowed' => key[:allowed]}.compact }
          [row, *keys]
        end
        Result::ObjectList.new(rows, fields: %w[option description allowed deprecated replacement])
      end
    end
  end
end
