# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::OnePasswordCli: with a simulated `op`, see also `store_spec.rb`.

require_relative '../../../lib/aspera/environment'
require_relative '../../../lib/aspera/log'
require_relative '../../../lib/aspera/secret/resolver'
require 'json'
require 'open3'
require 'securerandom'

RSpec.describe('Aspera::Secret::Store::OnePasswordCli') do
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(16) }
  let(:success) { instance_double(Process::Status, success?: true, exitstatus: 0) }
  let(:failure) { instance_double(Process::Status, success?: false, exitstatus: 1) }
  let(:parameters) { {type: '1password', source: 'cli'} }
  let(:store) { Aspera::Secret::Store::Factory.create(parameters) }

  def op_replies(*result) = allow(Open3).to(receive(:capture3).with('op', any_args).and_return(result))

  # @return [String] Logs of the block, at the most detailed level
  def logs
    lines = []
    log = Aspera::Log.instance
    level = log.level
    log.level = :trace2
    allow(Aspera::Log.log).to(receive(:add).and_wrap_original { |_, *args, &block| lines << [*args, block&.call].join(' ') })
    yield
    lines.join("\n")
  ensure
    log.level = level
  end

  it 'reports that the item to delete is missing' do
    op_replies('', '[ERROR] 2026/11/15 14:47:58 "none" isn\'t an item in any vault.', failure)
    expect { store.delete(label: 'none') }.to(raise_error(Aspera::Secret::NotFound, "Secret 'none' not found"))
    op_replies('', '[ERROR] 2026/11/15 14:47:58 You are not currently signed in.', failure)
    expect { store.delete(label: 'none') }.to(raise_error(Aspera::Secret::Error, "1Password CLI failed for 'none': You are not currently signed in."))
    op_replies('', '', success)
    expect(store.delete(label: 'app', id: 'abc')).to(be_nil)
    expect(Open3).to(have_received(:capture3).with('op', 'item', 'delete', 'abc'))
  end

  it 'refuses a label that is an option of the tool, e.g. in a reference' do
    allow(Open3).to(receive(:capture3))
    resolver = Aspera::Secret::Resolver.new({stores: {op: parameters}})
    expect { resolver.resolve('secret://op/--help') }.to(raise_error(Aspera::Secret::Error, 'secret reference secret://op/--help: invalid name: --help: it would be an option of op'))
    expect { store.delete(label: '-x') }.to(raise_error(Aspera::Secret::Error, /it would be an option/))
    expect(Open3).not_to(have_received(:capture3))
  end

  it 'explains that the tool is missing' do
    allow(Open3).to(receive(:capture3).and_raise(Errno::ENOENT))
    expect { store.ids }.to(raise_error(Aspera::Secret::Error, /\Aop not found: install 1Password CLI/))
  end

  it 'does not log the secrets' do
    op_replies(JSON.generate({'id' => 'abc', 'title' => 'app', 'fields' => [{'id' => 'password', 'value' => secret}]}), '', success)
    text = logs { expect(store.get(label: 'app')[:password]).to(eq(secret)) }
    expect(text).to(include('op item get app'))
    expect(text).not_to(include(secret))
  end
end
