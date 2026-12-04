# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../market'
require_relative '../assert'
require_relative '../bundle_registry'
require_relative '../environment'
require_relative '../log'
require_relative '../yaml'
require_relative '../archive'
require 'fileutils'
require 'tmpdir'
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
      # Key of the other versions of a plugin, in its entry of the index
      VERSIONS = 'versions'

      # @return [String] Absolute path of the folder of the market
      attr_reader :folder

      # @param folder [String] Folder of the index and of the bundles
      def initialize(folder)
        @folder = File.expand_path(folder)
        # Temporary folders of bundles at a commit (see `bundle_at`)
        @temp = []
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

      # @param name   [String] Name of a bundle
      # @param commit [String] Commit of a version (see `versions` of the index): the folder is a Git work tree
      # @return [String] Folder of the bundle at this commit, extracted with `git archive` in a temporary folder (deleted by `cleanup`)
      # @raise [Error] If Git fails
      def bundle_at(name, commit)
        temp = Dir.mktmpdir('market_bundle')
        @temp.push(temp)
        archive = File.join(temp, 'bundle.tgz')
        git('archive', '--format=tar.gz', "--output=#{archive}", commit, '--', name)
        File.open(archive, 'rb') { |io| Aspera::Archive.extract(io, folder: temp, format: :tgz, hidden: false, select: ->(entry) { entry.split('/').any? { |segment| segment.start_with?('.') } ? nil : entry }) }
        File.join(temp, name)
      end

      # Delete the folders of `bundle_at`
      # @return [nil]
      def cleanup
        @temp.each { |temp| FileUtils.rm_rf(temp) }
        @temp.clear
        nil
      end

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
      def generate
        manifests = self.manifests
        generated(read_index, manifests, tagged_versions(manifests).first)
      end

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
        versions, version_errors = tagged_versions(manifests)
        errors.concat(version_errors)
        return errors unless errors.empty?
        Market.index_errors(generated(index, manifests, versions))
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
      # @param versions  [Hash{String => Array<Hash>}] Other versions of the bundles, by name, see `tagged_versions`
      # @return [Hash] The index with `plugins` from the valid manifests
      def generated(index, manifests, versions = {})
        index.merge(PLUGINS => manifests.filter_map do |name, (manifest, error)|
          next unless error.nil?
          entry = Market.plugin_entry(manifest)
          versions.fetch(name, []).empty? ? entry : entry.merge(VERSIONS => versions[name])
        end)
      end

      # @return [Boolean] `true` if the folder is in a Git work tree
      def git_work_tree? = Pathname.new(@folder).ascend.any? { |folder| File.exist?(folder.join('.git')) }

      # @param args  [Array<String>] Arguments of `git`, run in the folder
      # @param input [String, nil]   Standard input
      # @return [String] Standard output
      # @raise [Error] If `git` fails, or is not found
      def git(*args, input: nil)
        out, err, status = Environment.secure_execute('git', *args, mode: :capture, exception: false, chdir: @folder, stdin_data: input.to_s, binmode: true)
        raise Error, "git #{args.first} failed in #{@folder}: #{err.strip}" unless status.success?
        out
      rescue SystemCallError => e
        raise Error, "git is required for the versions of the market #{@folder}: #{e.message}"
      end

      # Other versions of the bundles: the tags `<NAME>-v<VERSION>` of the Git repository (not the version of the manifest of the folder), with the fields of the manifest at the commit of the tag
      # @param manifests [Hash] Manifests of the bundles, see `manifests`
      # @return [Array(Hash{String => Array<Hash>}, Array<String>)] Versions of each bundle (newest first: `version`, `engine`, `commit`, `depends` and `gems` if present), and errors (tag without valid manifest, other version in the manifest)
      def tagged_versions(manifests)
        names = manifests.select { |_, (_, error)| error.nil? }.keys
        return [{}, []] if names.empty? || !git_work_tree?
        tags = git('for-each-ref', '--format=%(refname:short)%09%(objectname)%09%(*objectname)', 'refs/tags').lines.filter_map do |line|
          tag, object, peeled = line.chomp.split("\t")
          name, version = tag.match(/\A(.+)-v([0-9][^\s]*)\z/)&.captures
          next unless names.include?(name) && !version.eql?(manifests[name].first['version'])
          {name: name, version: version, commit: peeled.to_s.empty? ? object : peeled, tag: tag}
        end
        return [{}, []] if tags.empty?
        prefix = git('rev-parse', '--show-prefix').strip
        contents = cat_files(tags.map { |tag| "#{tag[:commit]}:#{prefix}#{tag[:name]}/#{BundleRegistry::MANIFEST}" })
        errors = []
        versions = tags.zip(contents).filter_map do |tag, content|
          manifest, error = content.nil? ? [{}, "tag #{tag[:tag]}: no #{BundleRegistry::MANIFEST}"] : BundleRegistry.parse_manifest(content, tag[:name].to_sym, origin: "tag #{tag[:tag]}")
          error ||= "tag #{tag[:tag]}: version #{manifest['version']} in the manifest" unless manifest['version'].eql?(tag[:version])
          error ||= "tag #{tag[:tag]}: no engine in the manifest" unless manifest.key?('engine')
          next errors.push(error) && nil unless error.nil?
          [tag[:name], {'version' => tag[:version], 'engine' => manifest['engine'], 'commit' => tag[:commit]}.merge(manifest.slice('depends', 'gems'))]
        end
        [versions.group_by(&:first).transform_values { |items| items.map(&:last).sort_by { |item| Gem::Version.new(item['version']) }.reverse }, errors]
      end

      # @param objects [Array<String>] Objects of Git, `<COMMIT>:<PATH>`
      # @return [Array<String, nil>] Content of each, `nil` if missing
      def cat_files(objects)
        out = git('cat-file', '--batch', input: objects.map { |object| "#{object}\n" }.join)
        position = 0
        objects.map do |_|
          header_end = out.index("\n", position)
          header = out[position...header_end]
          position = header_end + 1
          next if header.end_with?(' missing')
          size = header.split.last.to_i
          content = out.byteslice(position, size).force_encoding(Encoding::UTF_8)
          position += size + 1
          content
        end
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
        unless git_work_tree?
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
