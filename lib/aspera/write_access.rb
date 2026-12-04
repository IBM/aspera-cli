# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'environment'
require 'etc'

module Aspera
  # Write access of other users to files of code (plugins, gems), as `ssh` checks the files of keys: another user who can write them would make the current user run code.
  # Not checked on Windows (no POSIX modes).
  module WriteAccess
    class << self
      # @param path      [String]  File or folder
      # @param recursive [Boolean] `true`: also the content of the folder
      # @return [String, nil] Why another user can write it (writable by the group or others, or owned by another user than the current one or `root`), with the command to fix it;
      #   `nil` if only the current user (or `root`) can, or on Windows
      def reason(path, recursive:)
        return if Environment.instance.os.eql?(Environment::OS_WINDOWS)
        paths = [path]
        paths.concat(Dir.glob('**/*', File::FNM_DOTMATCH, base: path).reject { |child| child.eql?('.') }.map { |child| File.join(path, child) }) if recursive
        paths.each do |item|
          stat = File.stat(item)
          unless [::Process.uid, 0].include?(stat.uid)
            return "#{item} is owned by #{user_name(stat.uid)}, not by #{user_name(::Process.uid)} or root: execute: sudo chown #{'-R ' if recursive}#{user_name(::Process.uid)} #{path}"
          end
          return "#{item} is writable by group or others: execute: chmod #{'-R ' if recursive}go-w #{path}" unless (stat.mode & 0o022).zero?
        rescue SystemCallError
          # e.g. broken link: not loaded
          next
        end
        nil
      end

      private

      # @param uid [Integer] User identifier
      # @return [String] Name of the user, else the identifier
      def user_name(uid)
        Etc.getpwuid(uid)&.name || uid.to_s
      rescue ArgumentError
        uid.to_s
      end
    end
  end
end
