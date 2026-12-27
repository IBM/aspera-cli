# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'bundler/setup'
require 'json'
require 'open3'
require 'rbconfig'

# The library in the process of another application, with Rails (e.g. Orchestrator): see `fixtures/embedding/host.rb`, run once in its own process
RSpec.describe('Library in the process of an application') do
  # Methods that the library, or a gem that it uses, adds to shared classes on purpose: none replaces an existing one
  added = ['Object#Rainbow']
  # Reopened by `aspera/log`, until the trace levels are only on the loggers of the library
  logger = /\ALogger(?:::Severity)?[#. ]/

  before(:all) do
    out, @error, status = Open3.capture3(RbConfig.ruby, File.expand_path('fixtures/embedding/host.rb', __dir__))
    raise "host.rb failed: #{@error}" unless status.success?
    @host = JSON.parse(out.lines.last)
  end

  it 'does not change the classes of Ruby and Rails' do
    expect(@host['changed'].grep_v(logger) - added).to(eq([]))
    expect(@host['deep_merge']).to(eq({'a' => 3}))
  end

  it 'does not change the other loggers' do
    pending('aspera/log reopens ::Logger')
    expect(@host['changed'].grep(logger)).to(eq([]))
    expect(@host['other_logger_same']).to(be(true))
  end

  it 'gets one token for the clients with the same credential, without configuration' do
    expect(@host['authorizations']).to(eq((['Bearer token1'] * 5) + ['Bearer token2']))
  end

  it 'has settings of TLS for each client, in threads' do
    expect(@host['tls']).to(eq({'insecure' => ['accepted'] * 3, 'default' => ['refused'] * 3}))
  end

  it 'logs in the logger of the application, without secrets, and does not modify it' do
    lines = ['password=', 'RuntimeError', 'visible']
    expect(@host['logger']).to(eq({'secret_shown' => [false, false], 'lines' => [lines, lines], 'tagged' => [true, false], 'unchanged' => true}))
  end

  it 'does not load the CLI, except the identity of the gem' do
    expect(@host['cli_files']).to(eq(%w[cli/info.rb cli/version.rb]))
  end
end
