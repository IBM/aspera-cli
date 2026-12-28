# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'spec_helper'
require_relative '../lib/aspera/sync/operations'
require_relative '../lib/aspera/plugins/direct/agent'
require 'tmpdir'

RSpec.describe(Aspera::Sync::Operations) do
  # `conf` format: `local` at top level, `args` format: `sessions` list
  let(:conf_db)    { {'name' => 's1', 'local' => {'path' => '/l'}, 'local_db_dir' => '/db'} }
  let(:conf_local) { {'name' => 's1', 'local' => {'path' => '/l'}} }
  let(:conf_none)  { {'name' => 's1', 'local' => {}} }
  let(:args_db)    { {'sessions' => [{'name' => 's2', 'local_dir' => '/l', 'local_db_dir' => '/db'}]} }
  let(:args_local) { {'sessions' => [{'name' => 's2', 'local_dir' => '/l'}]} }
  let(:args_none)  { {'sessions' => [{'name' => 's2'}]} }

  describe '.local_db_folder' do
    it 'prefers local_db_dir, then local folder' do
      expect(described_class.local_db_folder(conf_db)).to(eq('/db'))
      expect(described_class.local_db_folder(conf_local)).to(eq('/l'))
      expect(described_class.local_db_folder(args_db)).to(eq('/db'))
      expect(described_class.local_db_folder(args_local)).to(eq('/l'))
    end

    it 'fails without any local folder' do
      expect { described_class.local_db_folder(conf_none) }.to(raise_error(Aspera::Error, /local.path/))
      expect { described_class.local_db_folder(args_none) }.to(raise_error(Aspera::Error, /local_dir/))
      expect { described_class.local_db_folder({}) }.to(raise_error(Aspera::Error, /must be present/))
    end
  end

  describe '.session_name' do
    it 'reads name in both formats' do
      expect(described_class.session_name(conf_local)).to(eq('s1'))
      expect(described_class.session_name(args_local)).to(eq('s2'))
    end
  end

  describe '.admin_status' do
    def admin_args(sync_info)
      captured = nil
      allow(Aspera::Environment).to(receive(:secure_execute)) do |*args, **|
        captured = args
        ['']
      end
      described_class.admin_status(sync_info)
      captured
    end

    it 'passes database folder or local folder to asyncadmin' do
      expect(admin_args(conf_db)).to(eq(%w[asyncadmin --quiet --name=s1 --local-db-dir=/db]))
      expect(admin_args(conf_local)).to(eq(%w[asyncadmin --quiet --name=s1 --local-dir=/l]))
      expect(admin_args(args_db)).to(eq(%w[asyncadmin --quiet --name=s2 --local-db-dir=/db]))
      expect(admin_args(args_local)).to(eq(%w[asyncadmin --quiet --name=s2 --local-dir=/l]))
    end

    it 'fails without any local folder' do
      expect { described_class.admin_status(conf_none) }.to(raise_error(Aspera::Error, /local.path/))
      expect { described_class.admin_status(args_none) }.to(raise_error(Aspera::Error, /local_dir/))
    end
  end

  describe '.remote_certificates' do
    it 'removes SSH parameters for web socket sessions' do
      remote = {'connect_mode' => 'ws', 'port' => 33001, 'fingerprint' => 'x', 'ws_port' => 443}
      expect(described_class.remote_certificates(remote)).to(eq([]))
      expect(remote).to(eq({'connect_mode' => 'ws', 'ws_port' => 443}))
    end
  end

  describe '.start' do
    let(:server_ts) { {'remote_host' => 'h', 'target_rate_kbps' => 5} }

    # `async` is not started
    # @yieldparam exec_spec [Aspera::ExecSpec] Arguments and environment given to `async`
    def stub_process
      allow(Aspera::Ascp::ManagedProcess).to(receive(:new)) do |exec_spec, **|
        yield(exec_spec) if block_given?
        instance_double(Aspera::Ascp::ManagedProcess, run: nil)
      end
    end

    # @return [Hash] `conf` given to async
    def start_conf(sync_info, opt_ts)
      exec_spec = nil
      stub_process { |given| exec_spec = given }
      described_class.start(sync_info, opt_ts) { server_ts.dup }
      JSON.parse(Base64.strict_decode64(exec_spec.args.first.delete_prefix('--conf64=')))
    end

    # @return [Array<String>] command line arguments given to async
    def start_args(sync_info, opt_ts)
      captured = nil
      allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(:async).and_return('async'))
      allow(Aspera::Environment).to(receive(:secure_execute)) { |*args, **| captured = args }
      described_class.start(sync_info, opt_ts) { server_ts.dup }
      captured
    end

    def conf_info(transport = nil)
      {'name' => 's1', 'local' => {'path' => '/l'}, 'remote' => {'path' => '/r'}, 'transport' => transport}.compact
    end

    def args_info(session = {})
      {'sessions' => [{'name' => 's2', 'local_dir' => '/l', 'remote_dir' => '/r'}.merge(session)]}
    end

    it 'gives the handling of symbolic links to async (args)' do
      expect(start_args(args_info('direction' => 'pull', 'symbolic_links' => 'skip'), {}).each_cons(2)).to(include(%w[--symbolic-links skip]))
      expect(start_args(args_info('direction' => 'pull'), {}).grep(/symbolic/)).to(be_empty)
      expect { start_args(args_info('symbolic_links' => 'other'), {}) }.to(raise_error(Aspera::ParameterError, /symbolic_links/))
    end

    it 'runs async without a transfer agent (conf)' do
      expect(Aspera::Agent::Factory).not_to(receive(:instance))
      expect(start_conf(conf_info, {}).dig('remote', 'host')).to(eq('h'))
    end

    it 'connects with SSH without transfer spec nor connect_mode (conf)' do
      exec_spec = nil
      stub_process { |given| exec_spec = given }
      described_class.start(conf_info)
      conf = JSON.parse(Base64.strict_decode64(exec_spec.args.first.delete_prefix('--conf64=')))
      expect(conf['remote']).to(eq('path' => '/r', 'connect_mode' => 'ssh'))
      expect(exec_spec.env).to(be_empty)
    end

    it 'gives the remote password and token in environment variables, not in the command line (conf)' do
      exec_spec = nil
      stub_process { |given| exec_spec = given }
      described_class.start(conf_info, {}) { server_ts.merge('remote_password' => '<PASSWORD>', 'token' => '<TOKEN>') }
      expect(exec_spec.env).to(include('ASPERA_SCP_PASS' => '<PASSWORD>', 'ASPERA_SCP_TOKEN' => '<TOKEN>'))
      command_line = exec_spec.args.join(' ')
      conf = JSON.parse(Base64.strict_decode64(exec_spec.args.first.delete_prefix('--conf64=')))
      expect(conf['remote']).not_to(include('pass', 'token'))
      expect(conf.dig('remote', 'host')).to(eq('h'))
      # the encoded configuration may still contain a secret that async reads only from it (e.g. proxy password)
      expect(Aspera::Secret::Hider.instance.hidden_copy(command_line)).not_to(include(exec_spec.args.first.delete_prefix('--conf64=')))
    end

    it 'gives the private key of the client in an environment variable, instead of the key shared by clients (conf)' do
      exec_spec = nil
      stub_process { |given| exec_spec = given }
      described_class.start(conf_info, {}) { server_ts.merge('token' => '<TOKEN>', 'ssh_private_key' => '<PRIVATE_KEY>') }
      expect(exec_spec.env).to(include('ASPERA_SCP_KEY' => '<PRIVATE_KEY>'))
      expect(JSON.parse(Base64.strict_decode64(exec_spec.args.first.delete_prefix('--conf64=')))['remote']).not_to(include('private_key_paths'))
    end

    it 'does not use the private key of the client with Web Socket (conf)' do
      exec_spec = nil
      stub_process { |given| exec_spec = given }
      described_class.start(conf_info, {}) { server_ts.merge('token' => '<TOKEN>', 'ssh_private_key' => '<PRIVATE_KEY>', 'wss_enabled' => true) }
      expect(exec_spec.env).not_to(include('ASPERA_SCP_KEY'))
    end

    it 'gives the private key of the client in an environment variable, instead of the key shared by clients (args)' do
      env = nil
      args = nil
      allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(:async).and_return('async'))
      allow(Aspera::Environment).to(receive(:secure_execute)) { |*a, **kwargs| args, env = a, kwargs[:env] }
      described_class.start(args_info, {}) { server_ts.merge('token' => '<TOKEN>', 'ssh_private_key' => '<PRIVATE_KEY>') }
      expect(env).to(include('ASPERA_SCP_KEY' => '<PRIVATE_KEY>'))
      expect(args).not_to(include('--private-key-path'))
    end

    it 'uses the actual remote folder given with the transfer spec (conf and args)' do
      stub_process
      conf = conf_info
      described_class.start(conf, {}) { [server_ts.dup, '/actual'] }
      expect(conf['remote']['path']).to(eq('/actual'))
      allow(Aspera::Ascp::Installation.instance).to(receive(:path).with(:async).and_return('async'))
      allow(Aspera::Environment).to(receive(:secure_execute))
      args = args_info
      described_class.start(args, {}) { [server_ts.dup, '/actual'] }
      expect(args['sessions'].first['remote_dir']).to(eq('/actual'))
    end

    it 'uses target_rate_kbps of transfer spec (conf)' do
      expect(start_conf(conf_info, {}).dig('transport', 'target_rate')).to(eq(5_000))
    end

    it 'uses pseudo-parameter target_rate (bps) of transfer spec (conf)' do
      expect(start_conf(conf_info, {'target_rate' => '100m'}).dig('transport', 'target_rate')).to(eq(100_000_000))
    end

    it 'converts string target_rate of sync info, with priority over transfer spec (conf)' do
      expect(start_conf(conf_info({'target_rate' => '2m'}), {'target_rate' => '100m'}).dig('transport', 'target_rate')).to(eq(2_000_000))
    end

    it 'uses pseudo-parameter target_rate (bps) of transfer spec (args)' do
      expect(start_args(args_info, {'target_rate' => '100m'}).each_cons(2)).to(include(%w[--target-rate 100000000]))
    end

    it 'converts string target_rate of sync info (args)' do
      expect(start_args(args_info('target_rate' => '2m'), {'target_rate' => '100m'}).each_cons(2)).to(include(%w[--target-rate 2000000]))
    end

    it 'fails on invalid target_rate' do
      expect { start_args(args_info('target_rate' => 'fast'), {}) }.to(raise_error(Aspera::ParameterError, /Invalid rate/))
    end
  end

  # Options of the execution of `async`: those of the agent `direct`
  describe 'agent_options of .start' do
    let(:events) { [] }
    let(:progress) { double('progress').tap { |recorder| allow(recorder).to(receive(:event)) { |type, info: nil, **| events.push([type, info]) } } }
    let(:process) { instance_double(Aspera::Ascp::ManagedProcess) }
    let(:mgt_events) do
      [
        {'Type' => 'INIT'},
        {'Type' => 'STATS', 'TransferBytes' => '10', 'FileBytes' => '10'},
        {'Type' => 'DONE', 'TransferBytes' => '20', 'FileBytes' => '20'}
      ]
    end

    before do
      allow(Aspera::Ascp::ManagedProcess).to(receive(:new).and_return(process))
      allow(process).to(receive(:run)) do |state_cb:, &block|
        %i[started connected].each { |state| state_cb.call(state) }
        mgt_events.each(&block)
        state_cb.call(:disconnected)
        nil
      end
    end

    def start(**agent_options)
      described_class.start({'name' => 's1', 'local' => {'path' => '/l'}, 'remote' => {'path' => '/r'}}, agent_options: agent_options)
    end

    it 'gives the management port and its timeout to the process' do
      start
      expect(Aspera::Ascp::ManagedProcess).to(have_received(:new).with(anything, monitor: true, spawn_timeout_sec: 2))
      start(monitor: false, spawn_timeout_sec: 5)
      expect(Aspera::Ascp::ManagedProcess).to(have_received(:new).with(anything, monitor: false, spawn_timeout_sec: 5))
    end

    it 'notifies the progress' do
      start(progress: progress, progress_default: true)
      expect(events).to(eq([
        [:sessions_init, 'starting'],
        [:sessions_init, 'waiting for async to start'],
        [:session_start, nil],
        [:skip, 0],
        [:transfer, 10],
        [:transfer, 20],
        [:session_size, 20],
        [:session_end, nil]
      ]))
    end

    it 'does not notify a progress that is a default choice if not quiet' do
      start(progress: progress, progress_default: true, quiet: false)
      expect(events).to(be_empty)
      start(progress: progress, progress_default: false, quiet: false)
      expect(events).not_to(be_empty)
    end

    it 'gives the events to management_cb' do
      received = []
      start(management_cb: ->(event) { received.push(event) })
      expect(received).to(eq(mgt_events))
    end

    it 'deletes the command file, with a warning: async receives no command' do
      Dir.mktmpdir do |folder|
        file = File.join(folder, "send_#{::Process.pid}")
        File.write(file, '{"type":"RATE","rate":300000}', perm: 0o600)
        expect(Aspera::Log.log).to(receive(:warn).with('No transfer session').once)
        start(config_dir: folder)
        expect(File.exist?(file)).to(be(false))
      end
    end

    it 'refuses the options that the agent direct refuses' do
      [{unknown: 1}, {unknown: 1, other: 2}, {resume: {unknown: 1}}].each do |options|
        message = nil
        expect { Aspera::Plugins::Direct::Agent.new(**options) }.to(raise_error(ArgumentError) { |error| message = error.message })
        expect { start(**options) }.to(raise_error(ArgumentError, message))
      end
      [{resume: 1}, {resume: {iter_max: 'a'}}].each do |options|
        message = nil
        expect { Aspera::Plugins::Direct::Agent.new(**options) }.to(raise_error(Aspera::AssertError) { |error| message = error.message })
        expect { start(**options) }.to(raise_error(Aspera::AssertError, message))
      end
      expect(process).not_to(have_received(:run))
    end

    it 'accepts each option of the agent direct, and no other' do
      names = ->(method) { method.parameters.filter_map { |type, name| name if type.eql?(:key) } }
      agent = [Aspera::Plugins::Direct::Agent, Aspera::Agent::Base].flat_map { |klass| names.call(klass.instance_method(:initialize)) }
      expect(names.call(described_class.method(:run_async)) + described_class.const_get(:IGNORED_AGENT_OPTIONS)).to(match_array(agent))
    end
  end

  describe '.local_parameters' do
    it 'lists, in the elements of a list, the file of a filter rule and the keys that are not parameters' do
      filters = [
        {'rule' => 'exclude', 'value' => '*.tmp'},
        {'rule' => 'exclude_from', 'value' => '/f/excluded'},
        {'rule' => 'include_from', 'value' => '/f/included'},
        # Only the rules that take a pattern have a value that is not a file
        {'rule' => 'other', 'value' => '/f/other', 'key' => 1}
      ]
      expect(described_class.local_parameters(conf_local.merge('filters' => filters))).to(contain_exactly(
        ['local.path', :sync, '/l'],
        ['filters.1.value', :read, '/f/excluded'],
        ['filters.2.value', :read, '/f/included'],
        ['filters.3.value', :read, '/f/other'],
        ['filters.3.key', :unknown, 1]
      ))
    end
  end

  describe '.args_to_conf' do
    it 'converts preserve time and scp-like remote' do
      # -t: on Windows, also the creation time
      allow(Aspera::Environment.instance).to(receive(:os).and_return(Aspera::Environment::OS_LINUX))
      expect(described_class.args_to_conf(%w[-t --name=s1 -r user@host:/path])).to(eq({
        'preserve_modification_time' => true,
        'name'                       => 's1',
        'remote'                     => {'path' => '/path', 'user' => 'user', 'host' => 'host'}
      }))
    end

    it 'sets enum value of special switches' do
      expect(described_class.args_to_conf(%w[-C --ws-connect -D])).to(eq({
        'mode'   => 'continuous',
        'remote' => {'connect_mode' => 'ws'},
        'log'    => {'level' => 'dbg1'}
      }))
    end

    it 'converts scan intervals to milliseconds' do
      expect(described_class.args_to_conf(%w[--scan-interval=30m --remote-scan-interval 45])).to(eq({
        'local_scan_interval_milliseconds'  => 1_800_000,
        'remote_scan_interval_milliseconds' => 45_000
      }))
    end

    it 'converts integer options to Integer' do
      expect(described_class.args_to_conf(%w[--pending-max=10000 --local-fs-threads 8])).to(eq({
        'pending_max'      => 10_000,
        'local_fs_threads' => 8
      }))
    end

    it 'enables resume, and takes the default of an optional value only given without =' do
      expect(described_class.args_to_conf(%w[--support-resume --local-move-cache-timeout --remote-move-cache-timeout=30 --name=s1])).to(eq({
        'resume'                            => {'enabled' => true, 'min_size' => 1_048_576},
        'local_move_cache_timeout_seconds'  => 10,
        'remote_move_cache_timeout_seconds' => 30,
        'name'                              => 's1'
      }))
      expect(described_class.args_to_conf(%w[--support-resume=2000])).to(eq({'resume' => {'enabled' => true, 'min_size' => 2000}}))
    end

    it 'translates options of the configuration that have a different name' do
      expect(described_class.args_to_conf(%w[--db-cache-size=32000 --stat-cache-size=100 --remote-stat-cache-size=200 --check-sshfp=SHA256:abc
                                             --file-manifest-path=/m --ascp-dir=/a --monitor-buffer-size=4096 --notifications-sharing-retry-max=5
                                             --ignore-remote-host-sync-name])).to(eq({
                                               'db_cache_size'                   => 32_000,
        'local_stat_cache_size'           => 100,
        'remote_stat_cache_size'          => 200,
        'remote'                          => {'fingerprint' => 'SHA256:abc'},
        'manifest_path'                   => '/m',
        'ascp_dir'                        => '/a',
        'monitor_buffer_size'             => 4096,
        'notifications_sharing_retry_max' => 5,
        'ignore_remote_host_sync_name'    => true
                                             }))
    end

    it 'translates the time or duration of exclude-dirs-older-than' do
      expect(described_class.args_to_conf(%w[--exclude-dirs-older-than=1766275200])).to(eq({'exclude_dirs_older_than' => {'absolute' => '2025-12-21T00:00:00Z'}}))
      expect(described_class.args_to_conf(%w[--exclude-dirs-older-than=2026-12-20T10:00:00])).to(eq({'exclude_dirs_older_than' => {'absolute' => '2026-12-20T10:00:00Z'}}))
      expect(described_class.args_to_conf(%w[--exclude-dirs-older-than=1d])).to(eq({'exclude_dirs_older_than' => {'relative_seconds' => 86_400}}))
    end

    it 'rejects a non-integer value for an integer option' do
      expect { described_class.args_to_conf(%w[--pending-max=many]) }.to(raise_error(Aspera::ParameterError, /expected an integer/))
    end
  end
end
