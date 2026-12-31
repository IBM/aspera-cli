# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'error'
require_relative 'info'
require_relative 'parser'
require_relative 'plugins/base'
require_relative '../markdown'

module Aspera
  module Cli
    # Reference of a plugin bundle in its `README.md`: version, commands and options, between two markers (HTML comments).
    # The rest of the file is written by hand. A bundle whose `README.md` has no marker has no generated part.
    class PluginReference
      # File of the bundle with the generated part
      FILE = 'README.md'
      # Line before the generated part: text after `BEGIN GENERATED` is free
      BEGIN_MARKER = /^<!-- BEGIN GENERATED\b[^\n]*-->$/
      # Line after the generated part
      END_MARKER = /^<!-- END GENERATED -->$/
      # Characters of a description with a meaning in Markdown
      SPECIAL_CHARACTERS = /`[^`]*`|[<*]/
      # Level of the headings of the generated part: it is in a section of level 2
      HEADING_LEVEL = 3
      private_constant :BEGIN_MARKER, :END_MARKER, :SPECIAL_CHARACTERS, :HEADING_LEVEL

      # @return [String] Path of the file
      attr_reader :path

      # @param plugin [BundleRegistry::Plugin] Bundle
      # @param loader [Proc] Loads the code of the bundle, called only for a file with a generated part. Returns the class of its commands,
      #   and its commands: `syntax` (with the name of the plugin) and `description`
      def initialize(plugin, &loader)
        @plugin = plugin
        @loader = loader
        @path = File.join(plugin.path, FILE)
      end

      # @return [Boolean] `true` if the bundle has the file, with the markers
      # @raise [Cli::Error] If a marker is missing, repeated, or if they are not in order
      def generated?
        return false if content.nil?
        first = content.enum_for(:scan, BEGIN_MARKER).map { Regexp.last_match.end(0) }
        last = content.enum_for(:scan, END_MARKER).map { Regexp.last_match.begin(0) }
        return false if first.empty? && last.empty?
        raise Cli::Error, "#{@path}: one line <!-- BEGIN GENERATED --> then one line <!-- END GENERATED --> expected" unless first.one? && last.one? && first.first < last.first
        @range = first.first...last.first
        true
      end

      # @return [Boolean] `true` if the generated part of the file is the one of the plugin
      def up_to_date? = expected.eql?(content)

      # Write the generated part of the file: the rest is kept
      # @return [nil]
      def write
        File.write(@path, expected)
        @content = nil
      end

      # @return [String] Markdown of the generated part
      def markdown
        klass, commands = @loader.call
        requires = @plugin.depends.empty? ? '' : ", requires #{@plugin.depends.map { |name| Markdown.icode(name) }.join(', ')}"
        engine = @plugin.engine.nil? ? '' : ", plugin API #{Markdown.icode(@plugin.engine)}"
        parts = [
          Markdown.paragraph("Version #{@plugin.version || 'not defined'}#{engine}#{requires}."),
          Markdown.heading('Commands', level: HEADING_LEVEL),
          Markdown.paragraph("After #{Markdown.icode("#{Info::CMD_NAME} #{@plugin.name}")}:"),
          Markdown.paragraph(Markdown.table([%w[Command Description], *command_rows(commands)]))
        ]
        rows = option_rows(klass)
        unless rows.empty?
          parts.push(
            Markdown.heading('Options', level: HEADING_LEVEL),
            Markdown.paragraph("Besides the options common to all plugins (#{Markdown.icode("#{Info::CMD_NAME} --help")}):"),
            Markdown.paragraph(Markdown.table([%w[Option Type Description], *rows]))
          )
        end
        parts.join
      end

      private

      # @return [String, nil] Content of the file, `nil` if missing
      def content = @content ||= File.file?(@path) ? File.read(@path, encoding: Encoding::UTF_8) : nil

      # @return [String] Content of the file with the generated part of the plugin
      def expected
        raise Cli::Error, "#{@path}: no generated part" unless generated?
        content.dup.tap { |text| text[@range] = "\n\n#{markdown}" }
      end

      # @param commands [Array<Hash>] Commands, see `initialize`
      # @return [Array<Array<String>>] Syntax (without the name of the plugin) and description
      def command_rows(commands)
        commands.map { |command| [Markdown.icode(command[:syntax].delete_prefix("#{@plugin.name} ")), text(command[:description])] }
      end

      # Options declared by the plugin, also those of the modules that it includes (e.g. `BasicAuth`), without the deprecated ones.
      # On a parser of its own: no value of the current command, nor option of another plugin.
      # @param klass [Class] Class of the commands
      # @return [Array<Array<String>>] Option, type or allowed values, description: also the keys of a `Hash` option
      def option_rows(klass)
        parser = Parser.new('')
        common = parser.declared_options.keys | Plugins::Base.declarable_option_names.to_a
        klass.declare_options(parser)
        parser.declared_options.except(*common).reject { |_, option| option.deprecation }.flat_map do |name, option|
          [
            row(Parser.option_name_to_line(name), option.allowed_info, "#{option.description}#{default_text(option)}"),
            *parser.help_keys(name).map { |key| row(key[:name], key[:allowed], key[:description]) }
          ]
        end
      end

      # @return [Array<String>] Row of an option
      def row(name, allowed, description) = [Markdown.icode(name), text(allowed || 'String'), text(description)]

      # @param option [Option::Value] Option
      # @return [String] Default value, empty if there is none, if the description gives it, or if it depends on the computer
      def default_text(option)
        default = option.default
        return '' unless [String, Symbol, Numeric, true, false].any? { |type| type === default } && !default.to_s.empty?
        return '' if option.description.match?(/\bdefault\b/i) || default.to_s.include?(Dir.home)
        default = {true => 'yes', false => 'no'}.fetch(default, default)
        " (default: `#{default}`)"
      end

      # @param value [String] Text of a description, on one line
      # @return [String] Markdown that displays it: a code span is kept
      def text(value) = value.to_s.gsub(/\s+/, ' ').gsub(SPECIAL_CHARACTERS) { |match| match.length.eql?(1) ? "\\#{match}" : match }
    end
  end
end
