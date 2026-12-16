# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../environment'

module Aspera
  module Plugins
    module Preview
      # Random reads of a video in a local folder, e.g. the storage of the server mounted read-only (see `StreamEngine`)
      class FileSource
        # @return [Integer] Size of the file in bytes
        attr_reader :size

        # @param docroot [String] Folder of the files
        # @param path    [String] Path of the file in `docroot`
        # @raise [Errno::ENOENT] if there is no such file
        # @raise [ParameterError] if the path is not a file, or leads outside of `docroot`
        def initialize(docroot:, path:)
          Aspera.assert(path.is_a?(String) && !path.include?("\0"), type: ParameterError) { 'path' }
          docroot = File.realpath(docroot)
          full_path = File.join(docroot, path)
          # `NONBLOCK`: the opening of a named pipe would wait.
          # Not on Windows: no named pipe in a folder, and the value of the constant is the one of `WRONLY` (`IOError: not opened for reading`)
          flags = File::RDONLY | File::BINARY
          flags |= File::NONBLOCK unless Environment.instance.os.eql?(Environment::OS_WINDOWS)
          @file = File.open(full_path, flags)
          # Checked on the opened file: a folder replaced by a link between a check and the opening would lead outside
          real_path = File.realpath(full_path)
          stat = @file.stat
          Aspera.assert(stat.file? && Environment.inside_folder?(real_path, docroot) && File.identical?(@file, real_path), type: ParameterError) { 'not a file of the docroot' }
          @size = stat.size
        rescue StandardError
          close
          raise
        end

        # @param offset [Integer] Position in the file
        # @param length [Integer] Maximum number of bytes
        # @return [String] Bytes read: at least one
        def read(offset, length) = @file.pread(length, offset)

        # @return [nil]
        def close = @file&.close
      end
    end
  end
end
