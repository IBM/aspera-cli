# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../assert'
require_relative '../../log'
require_relative '../../transfer/error'
require_relative '../../transfer/spec'
require_relative '../direct/agent'
require 'fileutils'

module Aspera
  module Plugins
    module Preview
      # Random reads of a video with `ascp`, for a server on the same host or network (see `StreamEngine`).
      #
      # A persistent session of `ascp` receives blocks of the file, asked on its management port (`START` with a range of bytes).
      # `ascp` handles these messages about once per second, whatever their number and size:
      # blocks are large, and the next ones are asked in advance.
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
        # Number of blocks asked after the one that is read
        READ_AHEAD = 4
        # Maximum number of blocks on disk
        MAX_BLOCKS = 48
        TIMEOUT_SEC = 20
        # Period of the check that `ascp` still runs
        CHECK_SEC = 0.5
        TARGET_RATE_KBPS = 10_000_000
        private_constant :SPEC_TYPES, :BLOCK_SIZE, :READ_AHEAD, :MAX_BLOCKS, :TIMEOUT_SEC, :CHECK_SEC, :TARGET_RATE_KBPS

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
          # Index of block → `:asked`, `:ready` or error message, the last used at the end
          @blocks = {}
          @mutex = Mutex.new
          @changed = ConditionVariable.new
          @started = false
          @error = nil
          @agent = Direct::Agent.new(spawn_timeout_sec: TIMEOUT_SEC, resume: {iter_max: 0}, config_dir: @folder, management_cb: ->(event) { on_event(event) }, **agent_options)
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
          @mutex.synchronize { wait_until { @started } }
        rescue StandardError
          close
          raise
        end

        # @param offset [Integer] Position in the file
        # @param length [Integer] Maximum number of bytes
        # @return [String] Bytes read, up to the end of the block: at least one
        def read(offset, length)
          index = offset / BLOCK_SIZE
          @mutex.synchronize do
            ask(index)
            wait_until { !@blocks[index].eql?(:asked) }
            Aspera.assert(@blocks[index].eql?(:ready), type: Aspera::Transfer::Error) { @blocks[index].to_s }
            # `ascp` writes a range at its position, in a sparse file
            File.open(block_path(index), 'rb') { |file| file.pread([length, ((index + 1) * BLOCK_SIZE) - offset].min, offset) }
          end
        end

        # End the session of `ascp`, and delete the blocks
        # @return [nil]
        def close
          unless @job_id.nil?
            # no more session if it failed
            @agent.send_command({'type' => 'DONE', 'operation' => 'Shutdown'}, id: @job_id) if session&.dig(:io)
            session&.fetch(:thread)&.join(TIMEOUT_SEC)
            @job_id = nil
          end
          FileUtils.rm_rf(@folder) unless @folder.nil?
          nil
        rescue SystemCallError, IOError => e
          Log.log.debug { "end of ascp: #{e.message}" }
        end

        private

        def session = @agent.sessions_by_job(@job_id).first

        def block_path(index) = File.join(@folder, index.to_s)

        # Wait for a condition, with the mutex held
        def wait_until
          limit = now + TIMEOUT_SEC
          until yield
            raise Aspera::Transfer::Error, @error unless @error.nil?
            raise Aspera::Transfer::Error, 'session of ascp ended' unless session&.dig(:thread)&.alive?
            raise Aspera::Transfer::Error, 'no answer of ascp' if now > limit
            @changed.wait(@mutex, CHECK_SEC)
          end
        end

        def now = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

        # Ask a block and the next ones, if not yet asked, with the mutex held
        def ask(first)
          last = [first + READ_AHEAD, (@size - 1) / BLOCK_SIZE].min
          (first..last).each do |index|
            # at the end of the list: last used
            state = @blocks.delete(index)
            @blocks[index] = state || :asked
            next unless state.nil?
            start = index * BLOCK_SIZE
            @agent.send_command(
              {
                'type'        => 'START',
                'source'      => @path,
                # in the destination folder of the session
                'destination' => index.to_s,
                'file_bytes'  => "#{start}:#{[start + BLOCK_SIZE, @size].min}"
              },
              id: @job_id
            )
          end
          excess = @blocks.size - MAX_BLOCKS
          return unless excess.positive?
          @blocks.reject { |_index, state| state.eql?(:asked) }.keys.first(excess).each do |index|
            @blocks.delete(index)
            FileUtils.rm_f(block_path(index))
          end
        end

        # Message of `ascp`, in the thread of the transfer
        def on_event(event)
          @mutex.synchronize do
            case event['Type']
            when 'SESSION' then @started = true
            when 'STOP' then block_state(event, :ready)
            # file missing, or not allowed by the token
            when 'FILEERROR' then block_state(event, event['Description'])
            when 'ERROR' then @error = event['Description']
            when 'DONE' then @error ||= 'session of ascp ended'
            else next
            end
            @changed.broadcast
          end
        end

        def block_state(event, state)
          index = File.basename(event['File'].to_s).to_i
          @blocks[index] = state if @blocks[index].eql?(:asked)
        end
      end
    end
  end
end
