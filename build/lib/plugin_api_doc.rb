# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Developer documentation of the plugin API (`docs/PLUGIN_API.md`): the template, with the reference of the public elements of
# `lib/aspera/plugin_api.yaml` and the first text of their documentation in the code (YARD comment above the definition, or directive `@!method`).

require 'erb'
require 'yaml'
%w[
  bundle_registry cli/info cli/context cli/error cli/formatter cli/option/declarator cli/option/type cli/parser cli/plugins/base cli/plugins/basic_auth
  cli/result cli/security cli/test_kit environment log markdown mime nagios oauth/client/base oauth/client/factory oauth/client/web persistency_folder rest
  secret/hider ssh units/timestamp
].each { |file| require_relative "../../lib/aspera/#{file}" }

module PluginApiDoc
  # Name of a method element: owner, separator, method
  METHOD = /\A(?<owner>[A-Z][\w:]*)(?<separator>[.#])(?<name>[a-z_]\w*[?!]?)\z/
  # Folder of the code of the gem
  LIB = File.expand_path('../../lib', __dir__)

  module_function

  # @param template [Pathname] Template (ERB): `api` (content of `plugin_api.yaml`) and `reference` (Markdown of the elements) are given to it
  # @param api      [Pathname] `plugin_api.yaml`
  # @param output   [Pathname] Page written
  # @return [nil]
  def generate(template:, api:, output:)
    api = YAML.safe_load_file(api)
    reference = reference(api['elements'])
    output.write(ERB.new(template.read, trim_mode: '-').result(binding))
    nil
  end

  # @param elements [Hash] Elements of `plugin_api.yaml`
  # @return [String] Markdown: one table per class or module (elements grouped by owner), with the parameters and the description of each element
  def reference(elements)
    # Owner: class or module of a method or of a value, else the class or module itself
    groups = elements.group_by { |name, element| name[METHOD, :owner] || (element['kind'].eql?('constant') ? name.rpartition('::').first : name) }
    groups.sort.map do |owner, items|
      rows = items.map do |name, element|
        label = name.eql?(owner) ? "`#{name.split('::').last}`" : "`#{name.delete_prefix(owner)}`"
        parameters = element.fetch('parameters', []).map { |parameter| parameter.split.last }.join(', ')
        "| #{label} | #{element['kind']} | #{parameters.empty? ? '' : "`#{parameters}`"} | #{cell(description(name, element))} |"
      end
      "### `#{owner}`\n\n| Element | Kind | Parameters | Description |\n| --- | --- | --- | --- |\n#{rows.join("\n")}\n"
    end.join("\n")
  end

  # @param text [String] Text
  # @return [String] Text for a cell of a Markdown table: backslash and `|` escaped
  def cell(text) = text.gsub(/[\\|]/) { |char| "\\#{char}" }

  # @param name    [String] Name of an element
  # @param element [Hash]   Element of `plugin_api.yaml`
  # @return [String] First text of its documentation in the code (before the YARD tags), empty if none
  def description(name, element)
    file, line = location(name, element)
    return '' if file.nil? || !file.start_with?(LIB)
    lines = File.readlines(file, chomp: true)
    defined_by_code = element['kind'].eql?('method') && !lines[line - 1].match?(/\bdef\s|\battr_(reader|accessor|writer)[\s(]+:/)
    comment = defined_by_code ? directive(lines, name[METHOD, :name]) : comment_above(lines, line)
    texts = comment.map { |text| text.sub(/\A\s*#\s?/, '') }.reject { |text| text.start_with?('@!') }
    result = texts.take_while { |text| !text.start_with?('@') }.join(' ').squeeze(' ').strip
    return result unless result.empty?
    # Only tags: the type returned, or a constructor
    returned = texts.find { |text| text.start_with?('@return') }
    return "Returns #{returned.sub(/\A@return\s*/, '').sub(/\A\[([^\]]+)\]/) { "`#{Regexp.last_match(1)}`" }}".strip unless returned.nil?
    name.end_with?('.new') ? 'Constructor' : ''
  end

  # @return [Array(String, Integer), nil] File and line of the definition of the element
  def location(name, element)
    match = METHOD.match(name)
    return Object.const_source_location(name) if match.nil?
    owner = Object.const_get(match[:owner])
    method =
      if match[:separator].eql?('#') then owner.instance_method(match[:name])
      elsif match[:name].eql?('new') then owner.instance_method(:initialize)
      else owner.method(match[:name])
      end
    element['kind'].eql?('method') ? method.source_location : nil
  end

  # @return [Array<String>] Lines of the comment just above the line (from 1)
  def comment_above(lines, line)
    result = []
    index = line - 2
    while index >= 0 && lines[index].match?(/\A\s*#/)
      result.unshift(lines[index])
      index -= 1
    end
    result
  end

  # @return [Array<String>] Lines of the YARD directive of a method defined by code (`@!method <NAME>`, `@!attribute [...] <NAME>`) and its indented text
  def directive(lines, name)
    first = lines.index { |line| line.match?(/\A\s*#\s*@!(method #{Regexp.escape(name)}\b|attribute \[\w+\] #{Regexp.escape(name)}\z)/) }
    return [] if first.nil?
    indent = lines[first][/\A\s*#\s*/].length
    last = first
    last += 1 while last + 1 < lines.length && lines[last + 1].match?(/\A\s*#/) && lines[last + 1][/\A\s*#\s*/].length > indent
    lines[(first + 1)..last]
  end
end
