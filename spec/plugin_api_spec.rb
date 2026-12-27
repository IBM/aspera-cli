# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Public API of the engine for plugins outside the gem: `lib/aspera/plugin_api.yaml` (rules in `CONTRIBUTING.md`).
# Each element exists with the parameters of the file, its documentation has the tag `@api public` (no other documentation has it),
# each public method of a public class or module is an element, and the file has the version `Cli::Info::PLUGIN_API_VERSION`.
# To write the parameters and the version of the code in the file: `PLUGIN_API_UPDATE=1 bundle exec rspec spec/plugin_api_spec.rb`

require_relative '../lib/aspera/bundle_registry'
require_relative '../lib/aspera/cli/info'
require_relative '../lib/aspera/cli/context'
require_relative '../lib/aspera/cli/error'
require_relative '../lib/aspera/cli/formatter'
require_relative '../lib/aspera/cli/option/declarator'
require_relative '../lib/aspera/cli/option/type'
require_relative '../lib/aspera/cli/parser'
require_relative '../lib/aspera/cli/plugins/base'
require_relative '../lib/aspera/cli/plugins/basic_auth'
require_relative '../lib/aspera/cli/result'
require_relative '../lib/aspera/cli/security'
require_relative '../lib/aspera/cli/test_kit'
require_relative '../lib/aspera/environment'
require_relative '../lib/aspera/log'
require_relative '../lib/aspera/markdown'
require_relative '../lib/aspera/mime'
require_relative '../lib/aspera/nagios'
require_relative '../lib/aspera/oauth/client/base'
require_relative '../lib/aspera/oauth/client/factory'
require_relative '../lib/aspera/oauth/client/web'
require_relative '../lib/aspera/persistency_folder'
require_relative '../lib/aspera/rest'
require_relative '../lib/aspera/secret/hider'
require_relative '../lib/aspera/ssh'
require_relative '../lib/aspera/units/timestamp'
require 'yaml'

# Elements of the public API, as in the code
module PluginApiSpec
  # File of the public API
  FILE = File.expand_path('../lib/aspera/plugin_api.yaml', __dir__)
  # Folder of the code of the gem
  LIB = File.expand_path('../lib', __dir__)
  # Header of the file, written by the update
  HEADER = <<~YAML
    # Public API of the engine for plugins outside the gem (bundles of a plugin folder or of a market), version `Cli::Info::PLUGIN_API_VERSION`.
    # Elements: `<CONSTANT>` (class, module or value), `<CONSTANT>.<METHOD>` (method of the class or module, `new`: constructor), `<CONSTANT>#<METHOD>` (instance method).
    # Their documentation has the tag `@api public`; a public class or module: all its public methods.
    # Checked by `spec/plugin_api_spec.rb`; rules of change in `CONTRIBUTING.md`.
  YAML
  # Name of a method element: owner, separator, method
  METHOD = /\A(?<owner>[A-Z][\w:]*)(?<separator>[.#])(?<name>[a-z_]\w*[?!]?)\z/
  # Methods that Ruby calls on a class or module (e.g. `include`), not plugins
  HOOKS = %i[included extended inherited prepended].freeze
  # Tag of a public element
  TAG = /#\s*@api public\s*\z/
  # Kinds of parameter that a caller can omit
  OPTIONAL = %w[opt key rest keyrest block].freeze
  # Kinds of a public class or module: all its public methods are elements
  MODULES = %w[class module].freeze

  module_function

  # @return [Hash] Content of the file: `version`, `elements`
  def file = YAML.safe_load_file(FILE)

  # @param elements [Hash] Elements of the file
  # @return [Array<String>] Names of the public classes and modules
  def public_modules(elements) = elements.select { |_name, element| MODULES.include?(element['kind']) }.keys

  # @param name [String] Name of an element
  # @return [Hash] `kind` (`method`, `class`, `module`, `constant`), `parameters` (`<KIND> <NAME>`), `location` ([file, line], or `nil` outside Ruby code),
  #   `owner` (name of the class or module of a method)
  # @raise [NameError] If the element does not exist
  def resolve(name)
    match = METHOD.match(name)
    unless match.nil?
      owner = Object.const_get(match[:owner])
      method =
        if match[:separator].eql?('#') then owner.instance_method(match[:name])
        elsif match[:name].eql?('new') then owner.instance_method(:initialize)
        else owner.method(match[:name])
        end
      return {kind: 'method', parameters: method.parameters.map { |kind, param| [kind, param].compact.join(' ') }, location: method.source_location, owner: match[:owner]}
    end
    value = Object.const_get(name)
    kind = if value.is_a?(Class) then 'class' elsif value.is_a?(Module) then 'module' else 'constant' end
    {kind: kind, parameters: [], location: constant_location(name), owner: nil}
  end

  # @param name [String] Name of a constant
  # @return [Array(String, Integer), nil] File and line of its definition: as given by Ruby, else (e.g. a constant stubbed by a spec, then restored:
  #   Ruby gives the code of the stub) its assignment in the file of its namespace
  def constant_location(name)
    location = Object.const_source_location(name)
    return location if location&.first&.start_with?(LIB)
    namespace, _, constant = name.rpartition('::')
    file, = Object.const_source_location(namespace)
    line = File.readlines(file, chomp: true, encoding: 'UTF-8').index { |text| text.match?(/\A\s*#{constant}\s*=/) }
    line && [file, line + 1]
  end

  # @param name [String] Name of an element
  # @return [Hash] Element as written in the file: `kind`, and `parameters` if any
  def entry(name)
    element = resolve(name)
    result = {'kind' => element[:kind]}
    result['parameters'] = element[:parameters] unless element[:parameters].empty?
    result
  end

  # @param before [Array<String>] Parameters in the file
  # @param after  [Array<String>] Parameters in the code
  # @return [Boolean] `true` if a call valid with the parameters of the file is valid with those of the code: same parameters, and new ones optional
  def compatible?(before, after)
    before.all? { |param| after.include?(param) } && (after - before).all? { |param| OPTIONAL.include?(param.split.first) }
  end

  # @param line [String] Line of code
  # @return [Boolean] `true` if a comment
  def comment?(line) = line.match?(/\A\s*#/)

  # @param lines [Array<String>] Lines of a file
  # @param line  [Integer]       Line number (from 1)
  # @return [Array(Integer, Integer), nil] First and last line of the comment just above the line, `nil` if none
  def comment_above(lines, line)
    last = line - 1
    return if last < 1 || !comment?(lines[last - 1])
    first = last
    first -= 1 while first > 1 && comment?(lines[first - 2])
    [first, last]
  end

  # Documentation of a method defined by code (`define_method`, `attr_accessor` of a list): YARD directive `@!method <NAME>` or `@!attribute [...] <NAME>`
  # @param lines [Array<String>] Lines of a file
  # @param name  [String]        Name of the method
  # @return [Array(Integer, Integer), nil] First and last line of the directive and its indented text, `nil` if none
  def directive(lines, name)
    first = lines.index { |line| line.match?(/\A\s*#\s*@!(method #{Regexp.escape(name)}\b|attribute \[\w+\] #{Regexp.escape(name)}\z)/) }
    return if first.nil?
    indent = lines[first][/\A\s*#\s*/].length
    last = first
    last += 1 while last + 1 < lines.length && comment?(lines[last + 1]) && lines[last + 1][/\A\s*#\s*/].length > indent
    [first + 1, last + 1]
  end

  # @param name    [String] Name of an element
  # @param element [Hash]   Element, see {resolve}
  # @return [Array(String, Integer, Integer), nil] File, first and last line of the documentation of the element, `nil` if not in the code of the gem
  def documentation(name, element)
    file, line = element[:location]
    return if file.nil? || !file.start_with?(LIB)
    lines = File.readlines(file, chomp: true, encoding: 'UTF-8')
    defined_by_code = element[:kind].eql?('method') && !lines[line - 1].match?(/\bdef\s|\battr_(reader|accessor|writer)[\s(]+:/)
    range = defined_by_code ? directive(lines, name[METHOD, :name]) : comment_above(lines, line)
    range.nil? ? [file, line, line - 1] : [file, *range]
  end

  # @return [Array<Array(String, Integer)>] File and line of each tag `@api public` in the code of the gem
  def tags
    Dir.glob(File.join(LIB, '**', '*.rb')).sort.flat_map do |file|
      File.readlines(file, chomp: true, encoding: 'UTF-8').each_with_index.filter_map { |line, index| [file, index + 1] if line.match?(TAG) }
    end
  end
end

module Aspera
  RSpec.describe('Public plugin API') do
    elements = PluginApiSpec.file['elements']

    if ENV.key?('PLUGIN_API_UPDATE')
      it 'writes the parameters and the version of the code in the file' do
        content = {'version' => Cli::Info::PLUGIN_API_VERSION, 'elements' => elements.keys.sort.to_h { |name| [name, PluginApiSpec.entry(name)] }}
        File.write(PluginApiSpec::FILE, PluginApiSpec::HEADER + content.to_yaml.delete_prefix("---\n"))
        expect(PluginApiSpec.file['elements'].keys).to(eq(elements.keys.sort))
      end
    end

    it 'has the version of the plugin API of the engine' do
      expect(PluginApiSpec.file['version']).to(eq(Cli::Info::PLUGIN_API_VERSION))
    end

    it 'lists the elements in order' do
      expect(elements.keys).to(eq(elements.keys.sort))
    end

    it 'has each element in the code, with the parameters of the file' do
      changes = elements.filter_map do |name, before|
        after = PluginApiSpec.entry(name)
        next if after.eql?(before)
        old_parameters = before.fetch('parameters', [])
        new_parameters = after.fetch('parameters', [])
        compatible = before['kind'].eql?(after['kind']) && PluginApiSpec.compatible?(old_parameters, new_parameters)
        "#{name}: #{compatible ? 'compatible change (MINOR)' : 'incompatible change (MAJOR)'}: #{before} -> #{after}"
      rescue NameError
        "#{name}: removed (MAJOR)"
      end
      expect(changes).to(be_empty, <<~MESSAGE)
        The public plugin API changed (rules in CONTRIBUTING.md):
          #{changes.join("\n  ")}
        Keep the old form, or change Cli::Info::PLUGIN_API_VERSION (MAJOR + 1 for a removal or an incompatible change, MINOR + 1 else),
        then: PLUGIN_API_UPDATE=1 bundle exec rspec spec/plugin_api_spec.rb
      MESSAGE
    end

    it 'lists each public method of a public class or module' do
      missing = PluginApiSpec.public_modules(elements).flat_map do |name|
        owner = Object.const_get(name)
        methods = owner.public_instance_methods(false).map { |method| "#{name}##{method}" } +
          (owner.singleton_class.public_instance_methods(false) - PluginApiSpec::HOOKS).map { |method| "#{name}.#{method}" }
        methods.push("#{name}.new") if owner.is_a?(Class) && owner.private_method_defined?(:initialize, false)
        methods - elements.keys
      end
      expect(missing).to(be_empty, "Methods of a public class or module, not in #{PluginApiSpec::FILE} (MINOR + 1): #{missing.join(', ')}")
    end

    it 'has the tag @api public in the documentation of each element, and in no other' do
      public_modules = PluginApiSpec.public_modules(elements)
      documentations = elements.keys.filter_map do |name|
        element = PluginApiSpec.resolve(name)
        # A method of a public class or module: documented by the tag of its class or module
        next if public_modules.include?(element[:owner])
        [name, PluginApiSpec.documentation(name, element)]
      end
      untagged = documentations.filter_map do |name, (file, first, last)|
        next if file.nil?
        name unless File.readlines(file, chomp: true, encoding: 'UTF-8')[(first - 1)..(last - 1)].to_a.any? { |line| line.match?(PluginApiSpec::TAG) }
      end
      expect(untagged).to(be_empty, "Elements without the tag @api public in their documentation: #{untagged.join(', ')}")
      ranges = documentations.filter_map { |_name, documentation| documentation }
      stray = PluginApiSpec.tags.reject { |file, line| ranges.any? { |range_file, first, last| range_file.eql?(file) && line.between?(first, last) } }
      expect(stray).to(be_empty, "Tags @api public of elements not in #{PluginApiSpec::FILE}: #{stray.map { |file, line| "#{file}:#{line}" }.join(', ')}")
    end
  end
end
