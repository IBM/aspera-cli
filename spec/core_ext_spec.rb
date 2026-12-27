# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../lib/aspera/hash_ext'
require_relative '../lib/aspera/string_ext'
using Aspera::HashExt

# Methods added to core classes are refinements: a file that calls them without `using` fails only when the line is executed
RSpec.describe('Extensions of core classes') do
  root = File.expand_path('..', __dir__)
  extensions = {
    'Aspera::HashExt'   => /(?:\.|&:)(?:symbolize_keys|stringify_keys|deep_do|deep_merge)\b/,
    'Aspera::StringExt' => /(?:\.|&:)(?:capital_to_snake|snake_to_capital)\b/
  }

  # Files that define them, and an application with those of Rails
  excluded = [__FILE__, *%w[lib/aspera/hash_ext.rb lib/aspera/string_ext.rb spec/fixtures/embedding/host.rb].map { |path| File.join(root, path) }]

  # @return [String] Code of a file, without its lines of comment, nor the class method of the same name (`PresetManager.deep_merge!`)
  def code_of(file) = File.foreach(file, encoding: Encoding::UTF_8).grep_v(/^\s*#/).join.gsub(/\b(?:self\.class|described_class|describe ')\.deep_merge!/, '')

  extensions.each do |name, calls|
    it "#{name} is activated in the files that call its methods, and only there" do
      files = Dir[File.join(root, '{lib,build,rakelib,spec}/**/*.{rb,rake}'), File.join(root, 'bin/*')] - excluded
      callers = files.select { |file| code_of(file).match?(calls) }
      users = files.select { |file| code_of(file).match?(/^using #{name}$/) }
      expect(callers).not_to(be_empty)
      expect(users - callers).to(eq([]), "unused: #{users - callers}")
      expect(callers - users).to(eq([]), "`using #{name}` is missing in #{callers - users}")
    end
  end

  it 'do not change the classes' do
    expect(Hash.method_defined?(:deep_do)).to(be(false))
    expect(String.method_defined?(:capital_to_snake)).to(be(false))
  end

  describe Aspera::HashExt do
    let(:hash) { {'a' => {'b' => 1, 'c' => 2}, 'd' => 3} }

    it 'merges nested hashes, in a copy or in place' do
      expect(hash.deep_merge({'a' => {'c' => 4}, 'd' => {'e' => 5}})).to(eq({'a' => {'b' => 1, 'c' => 4}, 'd' => {'e' => 5}}))
      expect(hash).to(eq({'a' => {'b' => 1, 'c' => 2}, 'd' => 3}))
      expect(hash.deep_merge!({'a' => {'c' => 4}})).to(be(hash))
      expect(hash).to(eq({'a' => {'b' => 1, 'c' => 4}, 'd' => 3}))
    end

    it 'gives the leaf values with their container' do
      found = []
      hash.deep_do(:memory) { |container, key, value, memory| found.push([container[key], key, value, memory]) }
      expect(found).to(eq([[1, 'b', 1, :memory], [2, 'c', 2, :memory], [3, 'd', 3, :memory]]))
    end

    it 'converts keys, also with a method reference' do
      expect(hash.symbolize_keys.keys).to(eq(%i[a d]))
      expect([{a: 1}].map(&:stringify_keys)).to(eq([{'a' => 1}]))
    end
  end
end
