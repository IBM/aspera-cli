# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/persistency_folder'
require 'tmpdir'

RSpec.describe(Aspera::PersistencyFolder) do
  around { |example| Dir.mktmpdir { |folder| @folder = folder; example.run } } # rubocop:disable Style/Semicolon

  # Another process has its own object for the same folder
  let(:mine) { described_class.new(@folder) }
  let(:other) { described_class.new(@folder) }

  describe '#synchronize' do
    it 'gives in the block the value saved by another process, and returns the result of the block' do
      mine.put('a', '1')
      other.put('a', '2')
      expect(mine.get('a')).to(eq('1'))
      expect(mine.synchronize('a') { mine.get('a') }).to(eq('2'))
    end

    it 'waits for another process with the same item, not for another item' do
      events = Queue.new
      locked = Queue.new
      thread = Thread.new do
        other.synchronize('a') do
          locked.push(true)
          sleep(0.1)
          events.push(:other_end)
        end
      end
      locked.pop
      mine.synchronize('b') { events.push(:b) }
      mine.synchronize('a') { events.push(:a) }
      thread.join
      expect(Array.new(3) { events.pop }).to(eq(%i[b other_end a]))
    end

    it 'releases the lock after an error in the block' do
      expect { mine.synchronize('a') { raise IOError, 'x' } }.to(raise_error(IOError, 'x'))
      expect(other.synchronize('a') { :done }).to(eq(:done))
    end

    it 'has a lock file which is not an item' do
      mine.synchronize('token_a') { mine.put('token_a', '1') }
      expect(mine.current_items('token')).to(eq({'token_a' => '1'}))
    end

    it 'executes the block without lock if the file cannot be locked' do
      allow(File).to(receive(:open).and_raise(Errno::EACCES))
      expect(mine.synchronize('a') { :done }).to(eq(:done))
    end
  end
end
