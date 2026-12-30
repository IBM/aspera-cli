# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'log'
require_relative 'assert'
require_relative 'environment'
require 'fileutils'

# search: persistency_folder PersistencyFolder

module Aspera
  # Persist data on file system
  class PersistencyFolder
    FILE_SUFFIX = '.txt'
    # Suffix of the lock files, see {#synchronize}
    LOCK_SUFFIX = '.lock'
    private_constant :FILE_SUFFIX, :LOCK_SUFFIX

    def initialize(folder)
      @cache = {}
      @folder = folder
      Log.log.debug { "persistency folder: #{@folder}" }
    end

    # Get value of persisted item
    # @param object_id [String] Identifier of persisted item
    # @return [String, nil] Persisted value, or nil if not found
    # @api public
    def get(object_id)
      Log.log.debug { "persistency get: #{object_id}" }
      if @cache.key?(object_id)
        Log.log.debug('got from memory cache')
      else
        persist_filepath = id_to_filepath(object_id)
        Log.log.debug { "persistency = #{persist_filepath}" }
        if File.exist?(persist_filepath)
          Log.log.debug('got from file cache')
          @cache[object_id] = File.read(persist_filepath)
        end
      end
      return @cache[object_id]
    end

    # Set value of persisted item
    # @param object_id [String] Identifier of persisted item
    # @param value [String] Value of persisted item
    # @return [nil]
    # @api public
    def put(object_id, value)
      Aspera.assert_type(value, String)
      persist_filepath = id_to_filepath(object_id)
      Log.log.debug { "persistency saving: #{persist_filepath}" }
      Environment.write_file_restricted(persist_filepath, force: true) { value }
      @cache[object_id] = value
      nil
    end

    # Delete persisted item
    # @param object_id [String] Identifier of persisted item
    # @api public
    def delete(object_id)
      persist_filepath = id_to_filepath(object_id)
      Log.log.debug { "persistency deleting: #{persist_filepath}" }
      FileUtils.rm_f(persist_filepath)
      @cache.delete(object_id)
    end

    # Execute the block while no other process, nor thread, does it for the same item.
    # In the block, {#get} gives the value as last saved, also by another process.
    # The lock file is not deleted: another process may have it open, and would lock a file no longer visible to others.
    # @param object_id [String] Identifier of persisted item
    # @return [Object] Result of the block
    def synchronize(object_id)
      lock_file = lock(id_to_filepath(object_id).delete_suffix(FILE_SUFFIX) + LOCK_SUFFIX)
      @cache.delete(object_id)
      yield
    ensure
      # Closing releases the lock
      lock_file&.close
    end

    # Delete persisted items matching the given category, optionally older than a given age, or selected by a block
    # @param persist_category [String]       Prefix used to identify files belonging to the category
    # @param max_age_seconds  [Integer, nil] If set, only delete files older than this many seconds
    # @yieldparam value    [String] Persisted value
    # @yieldparam saved_at [Time]   Time of the last save
    # @yieldreturn [Boolean] `true` to delete the item
    # @return [Array<String>] List of deleted file paths
    def garbage_collect(persist_category, max_age_seconds = nil)
      garbage_files = current_files(persist_category)
      if !max_age_seconds.nil?
        current_time = Time.now
        garbage_files.select! { |filepath| (current_time - File.stat(filepath).mtime).to_i > max_age_seconds }
      end
      if block_given?
        garbage_files.select! do |filepath|
          yield(File.read(filepath), File.stat(filepath).mtime)
        rescue Errno::ENOENT
          # Deleted by another process
          false
        end
      end
      garbage_files.each do |filepath|
        # Another process may delete it at the same time
        FileUtils.rm_f(filepath)
        Log.log.debug { "persistency deleted expired: #{filepath}" }
      end
      @cache.clear
      return garbage_files
    end

    # List all persisted files matching the given category prefix
    # @param persist_category [String] Prefix identifying the category
    # @return [Array<String>] List of matching file paths
    def current_files(persist_category)
      Dir[File.join(@folder, "#{persist_category}*#{FILE_SUFFIX}")]
    end

    def current_items(persist_category)
      current_files(persist_category).to_h { |i| [File.basename(i, FILE_SUFFIX), File.read(i)] }
    end

    private

    # Wait for the lock of a file
    # @param path [String] Path of the lock file, created if needed
    # @return [File, nil] Locked file, or `nil` if the file system does not support locks: the work is done without lock
    def lock(path)
      file = File.open(path, File::RDWR | File::CREAT, 0o600)
      unless file.flock(File::LOCK_EX | File::LOCK_NB)
        Log.log.info { "Waiting for another process: #{path}" }
        file.flock(File::LOCK_EX)
      end
      file
    rescue SystemCallError, NotImplementedError => e
      Log.log.warn { "Cannot lock #{path}: #{e.message}" }
      file&.close
      nil
    end

    # An identifier is a file name in the folder (see `IdGenerator`): it may come from the user (e.g. `config tokens show <ID>`), so it is checked,
    # a path (e.g. `../file`) would designate a file outside the folder.
    # @param object_id [String] Identifier
    # @return [String] Path of the file of the item
    # @raise [ParameterError] If the identifier is not a plain file name
    def id_to_filepath(object_id)
      Aspera.assert_type(object_id, String)
      Environment.plain_filename(object_id, type: ParameterError)
      FileUtils.mkdir_p(@folder)
      Environment.restrict_file_access(@folder)
      return File.join(@folder, "#{object_id}#{FILE_SUFFIX}")
    end
  end
end
