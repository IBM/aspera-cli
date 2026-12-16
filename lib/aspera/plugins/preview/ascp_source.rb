# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../log'
require_relative '../../transfer/error'
require_relative '../../transfer/spec'
require_relative '../direct/agent'
require_relative 'index_ranges'
require 'fileutils'

module Aspera
  module Plugins
    module Preview
      # Random reads of a video with `ascp`, for a server on the same host or network (see `StreamEngine`).
      #
      # A persistent session of `ascp` receives blocks of the file, asked on its management port (`START` with a range of bytes).
      # `ascp` handles these messages about once per second, whatever their number and size:
      # - blocks are large, and the next ones are asked in advance when the file is read in sequence
      # - small parts spread along the file, that `ffmpeg` reads when it opens it, are asked all at once (see `IndexRanges`)
      class AscpSource
        # Parameters of a transfer spec accepted from the client, with their type
        SPEC_TYPES = {
          'remote_host' => String,
          'remote_user' => String,
          'ssh_port'    => Integer,
          'fasp_port'   => Integer,
          'token'       => String
        }.freeze
        BLOCK_SIZE = 8 * 1024 * 1024
        # Number of blocks asked after the one that is read: in sequence, and after a jump
        READ_AHEAD = 4
        JUMP_AHEAD = 1
        # Maximum number of blocks on disk
        MAX_BLOCKS = 48
        # The end of the file, asked with its beginning, is at least that size
        END_SIZE = 1024 * 1024
        # Maximum time to start `ascp` and to read the index of the file
        OPEN_TIMEOUT_SEC = 15
        TIMEOUT_SEC = 20
        CLOSE_TIMEOUT_SEC = 4
        # Period of the check that `ascp` still runs
        CHECK_SEC = 0.5
        TARGET_RATE_KBPS = 10_000_000
        private_constant :SPEC_TYPES, :BLOCK_SIZE, :READ_AHEAD, :JUMP_AHEAD, :MAX_BLOCKS, :END_SIZE, :OPEN_TIMEOUT_SEC, :TIMEOUT_SEC, :CLOSE_TIMEOUT_SEC, :CHECK_SEC, :TARGET_RATE_KBPS

        # Part of the file: `name` of the local file, and `state`: `:asked`, `:ready` or error message
        Part = Struct.new(:name, :offset, :size, :state) do
          def include?(position) = position >= offset && position < offset + size
        end
        private_constant :Part

        # @return [Integer] Size of the file in bytes
        attr_reader :size

        # @param path          [String]  Path of the file, as `source` in the transfer spec
        # @param size          [Integer] Size of the file in bytes
        # @param transfer_spec [Hash]    Address and credentials, see `SPEC_TYPES`
        # @param folder        [String]  Folder for the blocks, created
        # @param agent_options [Hash]    Parameters of agent `direct`
        def initialize(path:, size:, transfer_spec:, folder:, agent_options: {})
          Aspera.assert(path.is_a?(String) && !path.empty?, type: ParameterError) { 'path' }
          Aspera.assert(size.is_a?(Integer) && size.positive?, type: ParameterError) { 'size' }
          transfer_spec.each do |name, value|
            # `-`: would be an option of `ascp`
            valid = value.is_a?(SPEC_TYPES[name] || NilClass) && (value.is_a?(Integer) || !value.start_with?('-'))
            Aspera.assert(valid, type: ParameterError) { name }
          end
          %w[remote_host remote_user].each { |name| Aspera.assert(transfer_spec.key?(name), type: ParameterError) { name } }
          @path = path
          @size = size
          @folder = folder
          FileUtils.mkdir_p(@folder)
          # Index of block → part, the last used at the end
          @blocks = {}
          # Small parts, kept until the end, by offset
          @ranges = []
          # Name → part, for the messages of `ascp`
          @parts = {}
          # End of the last read
          @position = nil
          @mutex = Mutex.new
          @changed = ConditionVariable.new
          @started = false
          @error = nil
          limit = now + OPEN_TIMEOUT_SEC
          @agent = Direct::Agent.new(spawn_timeout_sec: OPEN_TIMEOUT_SEC, resume: {iter_max: 0}, config_dir: @folder, management_cb: ->(event) { on_event(event) }, **agent_options)
          @job_id = @agent.start_transfer(
            {
              **transfer_spec,
              'direction'        => Aspera::Transfer::Spec::DIRECTION_RECEIVE,
              'destination_root' => @folder,
              'keepalive'        => true,
              'resume_policy'    => 'none',
              'target_rate_kbps' => TARGET_RATE_KBPS
            }
          )
          @mutex.synchronize do
            wait_until(limit) { @started }
            # `ffmpeg` reads both ends of most files
            blocks = [0, *([@size - END_SIZE, 0].max / BLOCK_SIZE..last_block)].uniq
            blocks.each { |index| ask_block(index) }
            wait_until(limit) { blocks.none? { |index| @blocks[index].state.eql?(:asked) } }
          end
          ask_ranges
        rescue StandardError
          close
          raise
        end

        # @param offset [Integer] Position in the file
        # @param length [Integer] Maximum number of bytes
        # @return [String] Bytes read, up to the end of the part received: at least one
        def read(offset, length)
          @mutex.synchronize do
            part = range(offset) || block(offset)
            Aspera.assert(part.state.eql?(:ready), type: Aspera::Transfer::Error) { part.state.to_s }
            # `ascp` writes a range at its position, in a sparse file
            data = File.open(part_path(part), 'rb') { |file| file.pread([length, part.offset + part.size - offset].min, offset) }
            @position = offset + data.bytesize
            data
          end
        end

        # End the session of `ascp`, and delete the blocks
        # @return [nil]
        def close
          unless @job_id.nil?
            # no more session if it failed
            @agent.send_command({'type' => 'DONE', 'operation' => 'Shutdown'}, id: @job_id) if session&.dig(:io)
            session&.fetch(:thread)&.join(CLOSE_TIMEOUT_SEC)
            @job_id = nil
          end
          FileUtils.rm_rf(@folder) unless @folder.nil?
          nil
        rescue SystemCallError, IOError => e
          Log.log.debug { "end of ascp: #{e.message}" }
        end

        private

        def session = @agent.sessions_by_job(@job_id).first

        def part_path(part) = File.join(@folder, part.name)

        def last_block = (@size - 1) / BLOCK_SIZE

        # Wait for a condition, with the mutex held
        # @param limit [Float] Time of the failure
        def wait_until(limit = now + TIMEOUT_SEC)
          until yield
            raise Aspera::Transfer::Error, @error unless @error.nil?
            raise Aspera::Transfer::Error, 'session of ascp ended' unless session&.dig(:thread)&.alive?
            raise Aspera::Transfer::Error, 'no answer of ascp' if now > limit
            @changed.wait(@mutex, CHECK_SEC)
          end
        end

        def now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

        # Ask the small parts given by the index of the file, if it has one
        def ask_ranges
          found = IndexRanges.find(@size) do |offset, length|
            data = String.new(capacity: length)
            data << read(offset + data.bytesize, length - data.bytesize) while data.bytesize < length
            data
          end
          parts = found.map.with_index { |(offset, size), index| Part.new("range#{index}", offset, size, :asked) }
          @mutex.synchronize do
            parts.each { |part| @parts[part.name] = part }
            @ranges = parts.sort_by(&:offset)
          end
          # Without the mutex: `ascp` reads its messages only if its events are read
          parts.each { |part| send_start(part) }
        rescue Aspera::Transfer::Error, EOFError => e
          # e.g. file smaller than announced: not needed to read the rest
          Log.log.debug { "index of #{@path}: #{e.message}" }
        end

        # Small part at a position, received, with the mutex held
        # @return [Part, nil] `nil` if there is none, or if the block is already there
        def range(offset)
          return if @blocks[offset / BLOCK_SIZE]&.state.eql?(:ready)
          part = @ranges.bsearch { |range| range.offset + range.size > offset }
          return unless part&.include?(offset)
          wait_until { !part.state.eql?(:asked) }
          part if part.state.eql?(:ready)
        end

        # Block at a position, received or failed, with the mutex held
        # @return [Part]
        def block(offset)
          index = offset / BLOCK_SIZE
          # Less after a jump: `ffmpeg` can jump again, e.g. to search a time in MPEG-TS
          sequence = offset.eql?(@position) || @blocks.key?(index - 1)
          (index..[index + (sequence ? READ_AHEAD : JUMP_AHEAD), last_block].min).each { |number| ask_block(number) }
          part = @blocks[index]
          remove_blocks
          wait_until { !part.state.eql?(:asked) }
          part
        end

        # Ask a block, if not yet asked, with the mutex held
        def ask_block(index)
          part = @blocks.delete(index)
          if part.nil?
            offset = index * BLOCK_SIZE
            part = Part.new("block#{index}", offset, [BLOCK_SIZE, @size - offset].min, :asked)
            @parts[part.name] = part
            send_start(part)
          end
          # at the end of the list: last used
          @blocks[index] = part
        end

        # Keep the last blocks used, and both ends of the file: read by each start of `ffmpeg`
        def remove_blocks
          excess = @blocks.size - MAX_BLOCKS
          return unless excess.positive?
          @blocks.reject { |index, part| part.state.eql?(:asked) || [0, last_block].include?(index) }.first(excess).each do |index, part|
            @blocks.delete(index)
            @parts.delete(part.name)
            FileUtils.rm_f(part_path(part))
          end
        end

        def send_start(part)
          @agent.send_command(
            {
              'type'        => 'START',
              'source'      => @path,
              # in the destination folder of the session
              'destination' => part.name,
              'file_bytes'  => "#{part.offset}:#{part.offset + part.size}"
            },
            id: @job_id
          )
        end

        # Message of `ascp`, in the thread of the transfer
        def on_event(event)
          @mutex.synchronize do
            case event['Type']
            when 'SESSION' then @started = true
            when 'STOP' then part_state(event, :ready)
            # file missing, or not allowed by the token
            when 'FILEERROR' then part_state(event, event['Description'])
            when 'ERROR' then @error = event['Description']
            when 'DONE' then @error ||= 'session of ascp ended'
            else next
            end
            @changed.broadcast
          end
        end

        def part_state(event, state)
          part = @parts[File.basename(event['File'].to_s)]
          part.state = state if part&.state.eql?(:asked)
        end
      end
    end
  end
end
