# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Xfer::SyncActions: the database read by `sync admin`, and the parameters of a sync that act on the local host,
# are checked against the security level — no async needed.

require_relative '../../../cli/security'
require_relative '../sync_actions'
require 'fileutils'
require 'tmpdir'

module Aspera
  module Cli
    RSpec.describe(Aspera::Plugins::Xfer::SyncActions) do
      subject(:host) do
        Class.new do
          class << self
            # DSL of the plugin class that includes the mixin: not used here
            def option(*, **); end
          end
          include Aspera::Plugins::Xfer::SyncActions

          public :admin_sync_info, :readable_db_files, :check_sync_local_access
        end.new
      end

      let(:security) { Security.instance }
      # Real path: on macOS, the temporary folder is behind a symbolic link (/var -> /private/var)
      let(:folder) { File.realpath(Dir.mktmpdir('sync_actions_spec')) }
      let(:allowed) { File.join(folder, 'allowed').tap { |path| Dir.mkdir(path) } }
      let(:outside) { File.join(folder, 'outside').tap { |path| Dir.mkdir(path) } }

      # @param local_db_dir [String] folder of the databases
      # @param name         [String] name of the session
      # @return [String] database file of the session, created
      def make_db(local_db_dir, name)
        session = File.join(local_db_dir, Sync::Operations.const_get(:PRIVATE_FOLDER), name).tap { |path| FileUtils.mkdir_p(path) }
        File.join(session, 'snap.db').tap { |path| File.write(path, '') }
      end

      before do
        make_db(allowed, 'in')
        make_db(outside, 'out')
        security.options = {'level' => 'medium', 'allowed_paths' => [allowed]}
      end

      after do
        security.reset
        FileUtils.rm_rf(folder)
      end

      it 'reads the database of a session in the folder given as argument' do
        expect(host.admin_sync_info(path: allowed, sync_info: {'name' => 'in'})['local']['path']).to(eq(allowed))
        expect(host.readable_db_files(allowed).keys).to(eq(['in']))
      end

      it 'refuses a database folder given by sync_info outside of allowed paths' do
        expect { host.admin_sync_info(path: allowed, sync_info: {'name' => 'out', 'local_db_dir' => outside}) }
          .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
        expect { host.admin_sync_info(path: allowed, sync_info: {'sessions' => [{'name' => 'out', 'local_db_dir' => outside}]}) }
          .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
      end

      it 'refuses a session name that leads outside of allowed paths' do
        name = File.join('..', '..', 'outside', Sync::Operations.const_get(:PRIVATE_FOLDER), 'out')
        expect(File.exist?(File.join(allowed, Sync::Operations.const_get(:PRIVATE_FOLDER), name, 'snap.db'))).to(be(true))
        expect { host.admin_sync_info(path: allowed, sync_info: {'name' => name}) }
          .to(raise_error(BadArgument, /no such file in security.allowed_paths/))
      end

      it 'skips a session whose folder is a symbolic link outside of allowed paths' do
        File.symlink(File.dirname(make_db(outside, 'other')), File.join(allowed, Sync::Operations.const_get(:PRIVATE_FOLDER), 'linked'))
        expect(host.readable_db_files(allowed).keys).to(eq(['in']))
        expect { host.admin_sync_info(path: allowed, sync_info: {'name' => 'linked'}) }.to(raise_error(BadArgument, /no such file in security.allowed_paths/))
      end

      context 'with the parameters of a sync session' do
        let(:writable) { File.join(folder, 'writable').tap { |path| Dir.mkdir(path) } }

        before do
          security.reset
          security.options = {'level' => 'medium', 'allowed_paths' => [allowed], 'writable_paths' => [writable]}
        end

        # @param direction [String] Direction of the sync
        # @param local     [String] Local folder
        # @param other     [Hash]   Other parameters
        # @return [Hash] Parameters of a session, `conf` format
        def conf(direction, local, other = {})
          {'name' => 's', 'direction' => direction, 'local' => {'path' => local}, 'remote' => {'host' => 'host.example.com', 'path' => '/'}}.merge(other)
        end

        it 'checks nothing at level low' do
          security.reset
          expect(host.check_sync_local_access(conf('pull', outside, 'ascp_dir' => outside, 'other_key' => 1))).to(be_nil)
        end

        it 'refuses a local folder to push that is not in allowed paths' do
          expect { host.check_sync_local_access(conf('push', outside, 'local_db_dir' => writable)) }
            .to(raise_error(BadArgument, /sync_info: local.path: no such file in security.allowed_paths/))
          expect(host.check_sync_local_access(conf('push', allowed, 'local_db_dir' => writable))).to(be_nil)
        end

        it 'refuses a database folder that is not in writable paths, also the default one: the local folder' do
          expect { host.check_sync_local_access(conf('push', allowed)) }
            .to(raise_error(BadArgument, /sync_info: local_db_dir.*not in security.writable_paths/))
          expect { host.check_sync_local_access(conf('push', allowed, 'local_db_dir' => outside)) }
            .to(raise_error(BadArgument, /sync_info: local_db_dir.*not in security.writable_paths/))
        end

        it 'refuses a local folder to pull or to sync both ways that is not in writable paths' do
          expect { host.check_sync_local_access(conf('pull', allowed)) }
            .to(raise_error(BadArgument, /sync_info: local.path: .*not in security.writable_paths/))
          expect { host.check_sync_local_access(conf('bidi', writable)) }
            .to(raise_error(BadArgument, /sync_info: local.path: no such file in security.allowed_paths/))
          expect(host.check_sync_local_access(conf('pull', writable))).to(be_nil)
        end

        it 'refuses to remove the files pushed from a folder that is not in writable paths' do
          expect { host.check_sync_local_access(conf('push', allowed, 'local_db_dir' => writable, 'remove_after_transfer' => true)) }
            .to(raise_error(BadArgument, /sync_info: local.path: .*not in security.writable_paths/))
        end

        it 'refuses the parameters that execute or cannot be checked, and a key that is not a parameter' do
          {
            'ascp_dir'            => writable,
            'local_apply_docroot' => true,
            'local_db_store_dir'  => writable,
            'watchd'              => {'datastore' => 'redis'},
            'transport'           => {'raw_options' => ['--tags=x']},
            'other_key'           => 1,
            'local'               => {'path' => writable, 'other_key' => 1}
          }.each do |key, value|
            expect { host.check_sync_local_access(conf('pull', writable, key => value)) }
              .to(raise_error(BadArgument, /sync_info: #{key}.*disabled by security level medium/))
          end
        end

        it 'checks the other local paths: read in allowed paths, written in writable paths' do
          expect { host.check_sync_local_access(conf('pull', writable, 'remote' => {'private_key_paths' => [File.join(outside, 'key')]})) }
            .to(raise_error(BadArgument, /sync_info: remote.private_key_paths: no such file in security.allowed_paths/))
          expect { host.check_sync_local_access(conf('pull', writable, 'local_mount_signature' => File.join(outside, 'x'))) }
            .to(raise_error(BadArgument, /sync_info: local_mount_signature: no such file in security.allowed_paths/))
          %w[local_keep_dir manifest_path].each do |key|
            expect { host.check_sync_local_access(conf('pull', writable, key => outside)) }
              .to(raise_error(BadArgument, /sync_info: #{key}: .*not in security.writable_paths/))
          end
          expect { host.check_sync_local_access(conf('pull', writable, 'log' => {'local_dir' => outside})) }
            .to(raise_error(BadArgument, /sync_info: log.local_dir: .*not in security.writable_paths/))
          expect(host.check_sync_local_access(conf('pull', writable, 'local_keep_dir' => File.join(writable, 'kept'), 'log' => {'local_dir' => writable, 'level' => 'dbg1'}))).to(be_nil)
        end

        it 'does not let links lead outside: followed when pushed, created when pulled' do
          expect { host.check_sync_local_access(conf('push', allowed, 'local_db_dir' => writable, 'symbolic_links' => 'follow')) }
            .to(raise_error(BadArgument, /sync_info: symbolic_links: follow.*disabled by security level medium/))
          expect { host.check_sync_local_access(conf('pull', writable, 'symbolic_links' => 'copy')) }
            .to(raise_error(BadArgument, /sync_info: symbolic_links: copy.*disabled by security level medium/))
          expect(host.check_sync_local_access(conf('push', allowed, 'local_db_dir' => writable, 'symbolic_links' => 'copy'))).to(be_nil)
          expect(host.check_sync_local_access(conf('pull', writable, 'symbolic_links' => 'follow'))).to(be_nil)
          # Not given: links are not created by a pull
          pulled = conf('pull', writable)
          host.check_sync_local_access(pulled)
          expect(pulled['symbolic_links']).to(eq('skip'))
          pushed = conf('push', allowed, 'local_db_dir' => writable)
          host.check_sync_local_access(pushed)
          expect(pushed).not_to(have_key('symbolic_links'))
        end

        it 'does not let links lead outside in the format of the command line: same rule' do
          session = {'name' => 's', 'direction' => 'pull', 'local_dir' => writable, 'remote_dir' => '/'}
          expect { host.check_sync_local_access({'sessions' => [session.merge('symbolic_links' => 'copy')]}) }
            .to(raise_error(BadArgument, /sync_info: symbolic_links: copy.*disabled by security level medium/))
          expect(host.check_sync_local_access({'sessions' => [session.merge('symbolic_links' => 'follow')]})).to(be_nil)
          # Not given: links are not created by a pull
          pulled = {'sessions' => [session.dup]}
          host.check_sync_local_access(pulled)
          expect(pulled['sessions'].first['symbolic_links']).to(eq('skip'))
          push = session.merge('direction' => 'push', 'local_dir' => allowed, 'local_db_dir' => writable)
          expect { host.check_sync_local_access({'sessions' => [push.merge('symbolic_links' => 'follow')]}) }
            .to(raise_error(BadArgument, /sync_info: symbolic_links: follow.*disabled by security level medium/))
          pushed = {'sessions' => [push.dup]}
          host.check_sync_local_access(pushed)
          expect(pushed['sessions'].first).not_to(have_key('symbolic_links'))
        end

        it 'checks the file of a filter rule that reads its patterns from a file, not a pattern' do
          patterns = File.join(allowed, 'patterns').tap { |path| File.write(path, "*.tmp\n") }
          %w[include_from exclude_from].each do |rule|
            expect { host.check_sync_local_access(conf('pull', writable, 'filters' => [{'rule' => 'exclude', 'value' => '*.tmp'}, {'rule' => rule, 'value' => File.join(outside, 'x')}])) }
              .to(raise_error(BadArgument, /sync_info: filters.1.value: no such file in security.allowed_paths/))
            expect(host.check_sync_local_access(conf('pull', writable, 'filters' => [{'rule' => rule, 'value' => patterns}]))).to(be_nil)
          end
          # A pattern is not a path
          expect(host.check_sync_local_access(conf('pull', writable, 'filters' => [{'rule' => 'include', 'value' => File.join(outside, '*')}, {'rule' => 'exclude', 'value' => '/etc/*'}]))).to(be_nil)
        end

        it 'refuses a key that is not a parameter in an element of a list' do
          expect { host.check_sync_local_access(conf('pull', writable, 'filters' => [{'rule' => 'exclude', 'value' => '*.tmp', 'other_key' => 1}])) }
            .to(raise_error(BadArgument, /sync_info: filters.0.other_key.*disabled by security level medium/))
          expect(host.check_sync_local_access(conf('pull', writable, 'transfer_threads' => [{'size' => -1, 'threads' => 2}]))).to(be_nil)
        end

        it 'checks the parameters given in the format of the command line' do
          session = {'name' => 's', 'direction' => 'pull', 'local_dir' => outside, 'remote_dir' => '/'}
          expect { host.check_sync_local_access({'sessions' => [session]}) }
            .to(raise_error(BadArgument, /sync_info: sessions.0.local_dir: .*not in security.writable_paths/))
          expect { host.check_sync_local_access({'sessions' => [session.merge('local_dir' => writable)], 'instance' => {'alt_logdir' => outside}}) }
            .to(raise_error(BadArgument, /sync_info: instance.alt_logdir: .*not in security.writable_paths/))
          expect { host.check_sync_local_access({'sessions' => [session.merge('local_dir' => writable)], 'instance' => {'watchd' => 'redis:host.example.com:6379'}}) }
            .to(raise_error(BadArgument, /sync_info: instance.watchd: disabled by security level medium/))
          expect(host.check_sync_local_access({'sessions' => [session.merge('local_dir' => writable)]})).to(be_nil)
        end
      end
    end
  end
end
