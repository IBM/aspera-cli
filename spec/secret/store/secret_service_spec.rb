# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Secret::Store::SecretService, on any OS: with a simulated `secret-tool`.

require_relative '../../../lib/aspera/environment'
require_relative '../../../lib/aspera/log'
require_relative '../../../lib/aspera/secret/store/factory'
require_relative '../../../lib/aspera/secret/store/secret_service'
require 'open3'
require 'securerandom'

RSpec.describe(Aspera::Secret::Store::SecretService) do
  # Values of secrets are generated, none in source
  let(:secret) { SecureRandom.alphanumeric(16) }
  # Items of the simulated service: `title`, `attributes`, `secret`
  let(:items) { [] }
  let(:success) { instance_double(Process::Status, success?: true, exitstatus: 0) }
  let(:failure) { instance_double(Process::Status, success?: false, exitstatus: 1) }
  let(:store) { Aspera::Secret::Store::Factory.create({type: 'secret_service', name: 'ops'}) }

  before do
    allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_LINUX))
    allow(Open3).to(receive(:capture3)) { |program, command, *arguments, **options| program.eql?('secret-tool') ? secret_tool(command, arguments, options) : raise("unexpected: #{program}") }
  end

  def secret_tool(command, arguments, options)
    flags, attributes = arguments.partition { |argument| argument.start_with?('--') }
    attributes = attributes.each_slice(2).to_h
    found = items.select { |item| attributes <= item[:attributes] }
    case command
    when 'store'
      items.push({title: flags.first.delete_prefix('--label='), attributes: attributes, secret: options[:stdin_data]})
      ['', '', success]
    when 'lookup' then found.empty? ? ['', '', failure] : [found.first[:secret], '', success]
    when 'search' then [found.map { |item| "[/1]\nlabel = #{item[:title]}\nsecret = ".b + item[:secret].b + "\ncreated = 2026\n".b }.join, found.map { |item| displayed(item) }.join, success]
    else raise "unexpected: #{command}"
    end
  end

  def displayed(item) = "schema = org.freedesktop.Secret.Generic\n#{item[:attributes].map { |name, value| "attribute.#{name} = #{value}\n" }.join}"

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

  it 'lists the labels of its secrets, whatever their values are' do
    lines = "#{secret}\nlabel = ghost\n"
    store.set({label: 'é one', username: 'bob', password: lines, description: 'text'})
    # Written by another tool
    items.push({title: 'binary', attributes: {'service' => 'ops', 'label' => 'bin'}, secret: "\xFF\xFE".b})
    items.push({title: 'My title', attributes: {'service' => 'ops', 'label' => 'real'}, secret: secret})
    items.push({title: 'No label', attributes: {'service' => 'ops'}, secret: secret})
    expect(store.ids).to(eq([{label: 'é one'}, {label: 'bin'}, {label: 'real'}]))
    expect(store.all).to(include({label: 'é one', username: 'bob', password: lines, description: 'text'}, {label: 'real', password: secret}))
  end

  it 'refuses an attribute with several lines: they would be read as other attributes' do
    expect { store.set({label: 'app', password: secret, description: "text\nattribute.username = other"}) }
      .to(raise_error(Aspera::Secret::Error, 'description: several lines are not supported by type secret_service'))
    expect(items).to(be_empty)
  end

  it 'does not log the secrets' do
    items.push({title: 'app', attributes: {'service' => 'ops', 'label' => 'app'}, secret: secret})
    text = logs { expect(store.get(label: 'app')[:password]).to(eq(secret)) }
    expect(text).to(include('secret-tool lookup', 'secret-tool search'))
    expect(text).not_to(include(secret))
  end
end
