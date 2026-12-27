# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../log'
require 'securerandom'

module Aspera
  module Ascp
    # Converts the events of the management port of `ascp` and `async` to progress events.
    # The state of a session is kept by the caller, in a `Hash`:
    # - `:progress_id`  : session identifier for progress, one per process, same on resume
    # - `:size_sent`    : `true` when total size was notified (PreTransferBytes)
    # - `:last_size`    : last notified transferred size
    # - `:skipped`      : size of whole files already at destination
    # - `:last_skipped` : last notified size not transferred (already at destination)
    class ProgressEvents
      # @param notify [Proc] Receives the progress events: `(type, session_id:, info:)`
      def initialize(&notify)
        @notify = notify
      end

      # The program is about to be started
      def starting
        @notify.call(:sessions_init, info: 'starting')
      end

      # The program is started
      # @param exec [Symbol] Program: `:ascp` or `:async`
      def started(exec)
        @notify.call(:sessions_init, info: "waiting for #{exec} to start")
      end

      # Notify the progress given by an event
      # @param session [Hash] State of the session, empty at first, modified
      # @param event   [Hash] Management port event
      def process(session, event)
        # Not the `ascp` session id: must be the same when session is resumed
        progress_id = session[:progress_id] ||= SecureRandom.uuid
        # The first event may be an error
        session[:skipped] ||= 0
        case event['Type']
        when 'INIT'
          session[:size_sent] = false
          session[:last_size] = nil
          session[:skipped] = 0
          session[:last_skipped] = nil
          @notify.call(:session_start, session_id: progress_id)
        when 'NOTIFICATION' # sent from remote
          if event.key?('PreTransferBytes')
            session[:size_sent] = true
            @notify.call(:session_size, session_id: progress_id, info: event['PreTransferBytes'])
          end
        when 'STATS' # during transfer
          notify_transferred(session, event)
        when 'STOP' # one file is completed
          size = event['Size'].to_i
          # Whole file already at destination (resume): not transferred, and not in `FileBytes`.
          # Note: in multi-session, each session notifies all such files: progress bar limits progress to size of session.
          session[:skipped] += size if size.positive? && event['StartByte'].to_i.eql?(size)
          notify_transferred(session, event)
        when 'DONE', 'ERROR' # end of session
          notify_transferred(session, event)
          total_size = session[:last_size] + session[:last_skipped]
          @notify.call(:session_size, session_id: progress_id, info: total_size) if !session[:size_sent] && !total_size.zero?
          @notify.call(:session_end, session_id: progress_id)
        when 'SESSION'
        when 'ARGSTOP'
        when 'FILEERROR'
          Log.log.error { "#{event['Type']} #{event['Description']}" }
        else
          Log.log.debug { "Unknown event type for progress: #{event['Type']}" }
        end
      end

      private

      # Notify transferred size, and size not transferred because already at destination (resume), if changed
      # @param session [Hash] State of the session
      # @param event   [Hash] Management port event, with `TransferBytes` and `FileBytes`
      def notify_transferred(session, event)
        transferred = event['TransferBytes'].to_i
        # `FileBytes` also includes the part of files already at destination.
        # Note: `StartByte` is not used: in multi-session, it is the offset of the part of file transferred by the session.
        skipped = session[:skipped] + [event['FileBytes'].to_i - transferred, 0].max
        if session[:last_skipped] != skipped
          session[:last_skipped] = skipped
          @notify.call(:skip, session_id: session[:progress_id], info: skipped)
        end
        return if session[:last_size].eql?(transferred)
        session[:last_size] = transferred
        @notify.call(:transfer, session_id: session[:progress_id], info: transferred)
      end
    end
  end
end
