# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../environment'
require_relative '../log'
require_relative '../yaml'
require 'pathname'

module Aspera
  module Market
    # Market in a local folder: a clone of the repository of a market, a copy, an extracted pack.
    # For the maintainers of a market: generation of `plugins` of the index from the bundles (`generate`), validation before publication (`errors`).
    class Folder
      # Git attributes that make a GitHub archive differ from the files: `filter` (Git LFS: the archive has the pointer), `export-ignore` (missing)
      GIT_ATTRIBUTES = %w[filter export-ignore].freeze
      # Line before the generated part of the index file (see `write_index`)
      GENERATED_COMMENT = '# Generated from the manifests of the bundles (command: config plugins market index): do not edit below'
      # Key of the generated part of the index
      PLUGINS = 'plugins'

      # @return [String] Absolute path of the folder of the market
      attr_reader :folder

      # @param folder [String] Folder of the index and of the bundles
      def initialize(folder)
        @folder = File.expand_path(folder)
      end

      # @return [String] Path of the index file
      def index_file = File.join(@folder, INDEX)

      # @param name [String] File relative to the folder, e.g. `<NAME>/SKILL.md`
      # @return [String, nil] Content of the file, `nil` if not found
      def file(name)
        path = File.join(@folder, name)
        File.file?(path) ? File.read(path) : nil
      end

      # @return [Folder] Itself: the files are local (same interface as the other sources)
      def extracted = self

      # @return [nil] Nothing to delete (same interface as the other sources)
      def cleanup = nil

      # Index of the market as written in the folder: its plugins are not generated again from the bundles, as for a market on GitHub.
      # @return [Hash] The index, valid
      # @raise [Error] If the folder has no index, or if it is invalid
      def index
        index = read_index
        errors = Market.index_errors(index)
        raise Error, "invalid index #{index_file}: #{errors.join('; ')}" unless errors.empty?
        index
      end

      # @return [Hash] Index generated from the bundles of the folder: hand-written part of the index file, and `plugins` from the valid manifests (see `errors`)
      # @raise [Error] If the folder has no index, or if it is not a mapping
      def generate = generated(read_index, manifests)

      # Validation of the folder before publication: every bundle (folder with a manifest) has a valid manifest with `version` and `engine`,
      # no file of a bundle is tracked by Git LFS nor marked `export-ignore` (see `attribute_errors`), no symbolic link in a bundle (refused at installation),
      # and the generated index is valid (see `Market.index_errors`). Folders without manifest are ignored (e.g. a skill). Hidden files of a bundle are not installed.
      # @return [Array<String>] Errors, empty if valid
      def errors
        begin
          index = read_index
        rescue Error => e
          return [e.message]
        end
        manifests = self.manifests
        errors = manifests.flat_map do |name, (manifest, error)|
          next [error] unless error.nil?
          missing = REQUIRED_FIELDS.reject { |field| manifest.key?(field) }
          missing.empty? ? [] : ["bundle #{name}: no #{missing.join(' nor ')} in the manifest"]
        end
        errors.concat(link_errors(manifests.keys))
        errors.concat(attribute_errors(manifests.keys))
        return errors unless errors.empty?
        Market.index_errors(generated(index, manifests))
      end

      # Write the generated part of the index file (`plugins`), at its end. The text of the hand-written part is kept (comments, order of the keys).
      # The folder is valid (see `errors`).
      # @return [Array<Hash>] Plugins written
      # @raise [Error] If the folder has no index, or if it is not a mapping
      def write_index
        plugins = generate[PLUGINS]
        lines = File.read(index_file).lines
        start = lines.index { |line| line.match?(/\A#{PLUGINS}:/o) }
        unless start.nil?
          # The generated part ends at the next key of the top level, without the comments and blank lines just before it
          stop = (start + 1...lines.length).find { |line| lines[line].match?(/\A[^\s#-]/) } || lines.length
          stop -= 1 while stop > start + 1 && lines[stop - 1].match?(/\A(#.*)?\s*\z/)
          start -= 1 if start.positive? && lines[start - 1].chomp.eql?(GENERATED_COMMENT)
          lines.slice!(start...stop)
        end
        generated = YAML.dump({PLUGINS => plugins}, line_width: -1).delete_prefix("---\n")
        File.write(index_file, "#{lines.join.rstrip}\n\n#{GENERATED_COMMENT}\n#{generated}")
        plugins
      end

      # @return [Array<String>] Differences between the plugins of the index file and those generated from the bundles: plugin not listed, listed without bundle,
      #   fields that differ, order; empty if the index is up to date
      # @raise [Error] If the folder has no index, or if it is not a mapping
      def outdated
        written = read_index.fetch(PLUGINS, nil)
        written = [] unless written.is_a?(Array)
        generated = generate[PLUGINS]
        return [] if written.eql?(generated)
        written_by_name = written.grep(Hash).to_h { |entry| [entry['name'], entry] }
        differences = generated.filter_map do |entry|
          old = written_by_name.delete(entry['name'])
          next "plugin #{entry['name']} is not listed" if old.nil?
          fields = (entry.keys | old.keys).reject { |field| entry[field].eql?(old[field]) }
          "plugin #{entry['name']}: #{fields.join(', ')} changed" unless fields.empty?
        end
        differences.concat(written_by_name.keys.map { |name| "plugin #{name} is listed without bundle" })
        differences.empty? ? ['plugins are not in the generated order'] : differences
      end

      private

      # @return [Hash] Content of the index file
      # @raise [Error] If the file is missing, or is not a mapping
      def read_index
        raise Error, "#{@folder} is not a market: no index #{INDEX}" unless File.file?(index_file)
        index = Yaml.safe_load(File.read(index_file))
        raise Error, "invalid index #{index_file}: not a mapping" unless index.is_a?(Hash)
        index
      rescue Psych::Exception, AssertError, SystemCallError => e
        raise Error, "invalid index #{index_file}: #{e.message}"
      end

      # @return [Hash{String => Array(Hash, String)}] Manifest of each bundle of the folder and why it is invalid (`nil` if valid), by name, sorted
      def manifests
        Dir.children(@folder).sort.select { |child| File.file?(File.join(@folder, child, BundleRegistry::MANIFEST)) }.to_h do |name|
          [name, BundleRegistry.read_manifest(File.join(@folder, name, BundleRegistry::MANIFEST), name.to_sym)]
        end
      end

      # @param index     [Hash] Content of the index file
      # @param manifests [Hash] Manifests of the bundles, see `manifests`
      # @return [Hash] The index with `plugins` from the valid manifests
      def generated(index, manifests)
        index.merge(PLUGINS => manifests.values.filter_map { |manifest, error| Market.plugin_entry(manifest) if error.nil? })
      end

      # @param names [Array<String>] Names of the bundles
      # @return [Array<String>] Symbolic links of the bundles (hidden files are not installed: not checked), by path relative to the folder
      def link_errors(names)
        names.flat_map do |name|
          ['', *Dir.glob('**/*', base: File.join(@folder, name))].filter_map do |child|
            path = child.empty? ? name : "#{name}/#{child}"
            "#{path}: symbolic link, refused at installation" if File.symlink?(File.join(@folder, path))
          end
        end
      end

      # Files and folders of the bundles that a GitHub archive does not give as they are: tracked by Git LFS (the archive has the pointer), or marked `export-ignore` (missing).
      # Read with `git check-attr` (the rules of `.gitattributes` files): not checked if the folder is not in a Git work tree.
      # @param names [Array<String>] Names of the bundles
      # @return [Array<String>] Errors, by path relative to the folder
      def attribute_errors(names)
        return [] if names.empty?
        unless Pathname.new(@folder).ascend.any? { |folder| File.exist?(folder.join('.git')) }
          Log.log.debug { "Git attributes not checked: #{@folder} is not in a Git work tree" }
          return []
        end
        # A folder with a trailing slash: `export-ignore` of a folder removes its content from the archive
        paths = names.flat_map do |name|
          ['', *Dir.glob('**/*', File::FNM_DOTMATCH, base: File.join(@folder, name)).reject { |child| child.eql?('.') }].map do |child|
            path = child.empty? ? name : "#{name}/#{child}"
            File.directory?(File.join(@folder, path)) ? "#{path}/" : path
          end
        end
        out, err, status = Environment.secure_execute('git', 'check-attr', '-z', '--stdin', *GIT_ATTRIBUTES,
          mode: :capture, exception: false, chdir: @folder, stdin_data: paths.join("\0"))
        return ["git check-attr failed in #{@folder}: #{err.strip}"] unless status.success?
        # Output: path, attribute and value of each, separated by NUL; value `unspecified`, `set`, `unset` or the value
        out.split("\0").each_slice(3).filter_map do |path, attribute, value|
          case attribute
          when 'filter' then "#{path}: tracked by Git LFS: a GitHub archive has the pointer, not the file" if value.eql?('lfs')
          when 'export-ignore' then "#{path}: marked export-ignore: missing from a GitHub archive" if value.eql?('set')
          else Aspera.error_unexpected_value(attribute)
          end
        end
      rescue SystemCallError => e
        ["git is required to check the attributes of the files of #{@folder}: #{e.message}"]
      end
    end
  end
end
