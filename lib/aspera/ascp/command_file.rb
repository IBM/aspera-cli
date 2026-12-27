# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../environment'
require_relative '../log'
require 'json'
require 'English'

module Aspera
  module Ascp
    # File `send_<PID>` where the user writes a command for the management port, read once then deleted.
    class CommandFile
      # @param folder [String] Folder given by the application, not the current folder: another user may be able to create the file there
      def initialize(folder)
        @path = File.join(folder, "send_#{$PROCESS_ID}")
        # The file is read by the thread of one session only
        @mutex = Mutex.new
      end

      # Give the command of the file, if it exists, then delete it.
      # The file is ignored, until the end of this object, if another user may have written it.
      # An error is logged: it does not stop the transfer.
      # @yieldparam command [Hash] Command (snake case)
      # @return [nil]
      def process
        @mutex.synchronize do
          return if @path.nil? || !File.exist?(@path)
          reason, content = File.open(@path) { |file| [refusal(file.stat), file.read] }
          if reason
            Log.log.warn { "Management commands ignored: #{@path} is #{reason}" }
            @path = nil
            return
          end
          File.delete(@path)
          yield(JSON.parse(content))
        end
        nil
      rescue StandardError => e
        Log.log.error { "Management commands: #{e.message}" }
        nil
      end

      private

      # The group may write the file: default permissions on systems where each user has its own group
      # @param stat [File::Stat] Information on the opened file
      # @return [String, nil] Why another user may have written the file, `nil` if not, or on Windows (no POSIX modes)
      def refusal(stat)
        return if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        return 'owned by another user' unless [::Process.uid, 0].include?(stat.uid)
        'writable by any user' unless (stat.mode & 0o002).zero?
      end
    end
  end
end
