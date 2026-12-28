# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Unit tests for Aspera::Plugins::Preview::Commands event processing on remote storage (`--root-url=aspera:`).
# Node API, transfer agent and preview generator are doubled: no node server, no ImageMagick/ffmpeg needed.

require_relative '../../../cli/context'
require_relative '../../../cli/parser'
require_relative '../commands'
require_relative '../../direct/agent'
require_relative '../../xfer/transfer_agent'
require_relative '../../../cli/runner'
require_relative '../../../persistency_folder'
require 'securerandom'
require 'tmpdir'

module Aspera
  module Plugins
    module Preview
      RSpec.describe(Commands) do
        let(:node) { instance_double(Node::Api, base_url: 'https://node.example.com') }
        let(:transfer) { instance_double(Xfer::TransferAgent, user_transfer_spec: {}, assert_no_dry_run: nil) }
        let(:generator) { instance_double(Generator, conversion_type: :image, error_asset: error_asset) }
        let(:tmp) { Dir.mktmpdir }
        let(:error_asset) { File.join(tmp, 'error.png').tap { |f| File.write(f, 'png') } }
        # Directions of started transfers
        let(:transfers) { [] }
        # Logged errors and warnings
        let(:logged) { [] }
        # File in a folder, as listed by node API
        let(:file_entry) { {'id' => 'f2', 'name' => 'a.png', 'type' => 'file', 'content_type' => 'image/png'} }

        before do
          allow(Node::Api).to(receive(:new).and_return(node))
          allow(Utils).to(receive(:check_tools))
          allow(VectorConverter).to(receive(:check))
          allow(Generator).to(receive(:new).and_return(generator))
          allow(generator).to(receive(:generate).and_raise('conversion failed'))
          allow(TempFileManager.instance).to(receive(:global_temp).and_return(tmp))
          %i[error warn].each do |level|
            allow(Log.log).to(receive(level)) { |*args, &block| logged.push(block ? block.call : args.first) }
          end
          allow(node).to(receive(:read)) do |path, *_args, **_kwargs|
            case path
            when 'access_keys/self' then {'id' => 'ak1', 'root_file_id' => '1', 'storage' => {'type' => 's3'}}
            when 'info' then {}
            when 'files/d1' then {'id' => 'd1', 'path' => '/d', 'type' => 'folder'}
            when 'files/f2' then {'id' => 'f2'}
            when 'files/f2/preview' then raise Rest::CallError, 'no preview'
            when 'events' then events.shift || []
            else raise Rest::CallError, "unexpected #{path}"
            end
          end
          allow(node).to(receive(:read_folder_content)) do |id, *_args|
            case id
            when '1' then [{'id' => 'p1', 'name' => 'previews'}]
            when 'd1' then [file_entry, {'id' => 'l1', 'name' => 'lnk', 'type' => 'link'}, {'id' => 'u1', 'name' => 'u', 'type' => 'weird'}]
            end
          end
          allow(node).to(receive(:transfer_spec_gen4)) { |_id, direction, _ts| {'direction' => direction} }
          allow(transfer).to(receive(:start)) do |tspec|
            transfers.push(tspec['direction'])
            # Simulate the download of the original file
            File.write(File.join(transfer.user_transfer_spec['destination_root'], 'a.png'), 'png') if tspec['direction'].eql?('receive')
            Transfer::Result::Success.new
          end
        end

        after { FileUtils.rm_rf(tmp) }

        # @param argv [Array<String>] command line
        def execute(*argv)
          context = Cli::Context.new
          context.man_header = false
          context.options = Cli::Parser.new('test', argv + ['--url=https://node.example.com', '--username=ak1', "--password=#{SecureRandom.alphanumeric(12)}"])
          context.options.declare(:once_only, description: 'Process only new items', allowed: Cli::Option::Type::BOOLEAN, default: false)
          context.transfer = transfer
          context.persistency = PersistencyFolder.new(File.join(tmp, 'persistency'))
          described_class.new(context: context).execute_action
        end

        describe 'type of a remote file, with the real generator' do
          let(:events) { [[{'id' => 1, 'data' => {'direction' => 'receive', 'status' => 'completed', 'error_code' => 0, 'file_id' => 'd1'}}]] }
          # Generators whose preview is generated
          let(:generated) { [] }

          before do
            allow(Generator).to(receive(:new).and_call_original)
            recorded = generated
            allow_any_instance_of(Generator).to(receive(:generate)) do |instance|
              recorded.push(instance.conversion_type)
              File.write(instance.destination, 'preview')
            end
          end

          it 'is found before the download, by name and MIME type, then by content' do
            execute('trevents', '--skip.formats=mp4')
            expect(transfers).to(eq(%w[receive send]))
            expect(generated).to(eq(%i[image]))
          end

          it 'is not downloaded if not supported' do
            file_entry.merge!('name' => 'a.bin', 'content_type' => 'application/octet-stream')
            execute('trevents')
            expect(transfers).to(be_empty)
            expect(logged).to(eq(['unknown entry type: weird']))
          end

          it 'is not downloaded if the type is skipped' do
            execute('trevents', '--skip.types=@list:,image')
            expect(transfers).to(be_empty)
          end

          it 'logs an error other than a type not supported' do
            allow(Generator).to(receive(:new).and_raise(EnvironmentError, 'no tool'))
            execute('trevents')
            expect(logged).to(include(/no tool/))
          end
        end

        describe 'existing remote preview' do
          let(:events) { [[{'id' => 1, 'data' => {'direction' => 'receive', 'status' => 'completed', 'error_code' => 0, 'file_id' => 'd1'}}]] }

          before { allow(node).to(receive(:read).with('files/f2/preview', anything).and_return('png')) }

          %w[never mtime].each do |overwrite|
            it "is not generated again with overwrite #{overwrite}" do
              execute('trevents', "--overwrite=#{overwrite}")
              expect(transfers).to(be_empty)
            end
          end
        end

        describe 'scan of local storage' do
          let(:events) { [] }
          let(:storage) { File.join(tmp, 'storage').tap { |dir| FileUtils.mkdir_p(File.join(dir, 'previews')) } }

          it 'writes the access key marker, and ignores errors in folders' do
            allow(node).to(receive(:read_folder_content).with('d1').and_raise(Rest::CallError, 'folder gone'))
            expect(execute('scan', '%id:d1', "--root-url=#{UriReader.file_url(storage)}").data).to(eq('scan finished'))
            expect(File.read(File.join(storage, 'previews', '.aspera_access_key'))).to(eq('ak1'))
            expect(logged).to(include('An error occurred: folder gone, ignoring'))
          end
        end

        describe 'root of local storage that is a symbolic link' do
          let(:events) { [] }
          let(:storage) { File.join(tmp, 'storage').tap { |dir| FileUtils.mkdir_p([File.join(dir, 'previews'), File.join(dir, 'd')]) } }
          # Same folder, and a folder in a link, e.g. `/tmp/storage` on macOS
          let(:links) do
            File.symlink(storage, File.join(tmp, 'link'))
            File.symlink(tmp, File.join(tmp, 'parent'))
            [File.join(tmp, 'link'), File.join(tmp, 'parent', 'storage')]
          end

          before do
            skip('symbolic links need a privilege') if Gem.win_platform?
            File.write(File.join(storage, 'd', 'a.png'), 'png')
            allow(Generator).to(receive(:new)) do |_source, destination, *_args, **_options|
              generator.tap { |g| allow(g).to(receive(:generate)) { File.write(destination, 'preview') } }
            end
          end

          it 'has previews' do
            links.each do |link|
              expect(execute('scan', '%id:d1', "--root-url=#{UriReader.file_url(link)}", '--overwrite=always', '--skip.formats=mp4').data).to(eq('scan finished (previews generated: 1)'))
              expect(File.read(File.join(storage, 'previews', 'f2.asp-preview', 'preview.png'))).to(eq('preview'))
              FileUtils.rm_rf(File.join(storage, 'previews', 'f2.asp-preview'))
            end
            expect(logged).to(all(include('unknown entry type')))
          end

          it 'refuses an entry outside of the storage' do
            File.write(File.join(tmp, 'outside.png'), 'png')
            file_entry['path'] = '/../outside.png'
            expect(execute('scan', '%id:d1', "--root-url=#{UriReader.file_url(links.first)}").data).to(eq('scan finished (files failed: 1)'))
            expect(logged).to(include('Ignore: /../outside.png: assertion failed: Preview entry path traversal attempt detected'))
          end
        end

        it 'refuses a relative path as local storage' do
          expect { execute('scan', '%id:d1', "--root-url=#{UriReader.file_url('storage')}") }.to(raise_error(Cli::BadArgument, /not local storage: storage/))
        end

        describe 'local storage and security level' do
          let(:events) { [] }
          let(:security) { Cli::Security.instance }
          let(:storage) { File.join(tmp, 'storage').tap { |dir| FileUtils.mkdir_p(File.join(dir, 'previews')) } }
          let(:marker) { File.join(storage, 'previews', '.aspera_access_key') }
          # Orphan preview of a file that does not exist: it is deleted by a scan, if the storage is accepted
          let(:orphan) { File.join(storage, 'previews', 'f9.asp-preview').tap { |dir| FileUtils.mkdir_p(dir) } }

          before do
            allow(node).to(receive(:resolve_api_fid).and_return(Node::NodeFileId.new(node, '1')))
            allow(node).to(receive(:read).with('files/1').and_return({'id' => '1', 'path' => '/', 'type' => 'folder'}))
            allow(node).to(receive(:read).with('files/f9').and_raise(Rest::CallError.new(messages: ['HTTP 404'], response: instance_double(Net::HTTPResponse, code: '404'))))
            allow(node).to(receive(:read_folder_content).with('1').and_return([]))
          end

          after { security.reset }

          # @param level [String] Security level
          # @param paths [Hash]   `allowed_paths` and `writable_paths`
          def set_security(level, **paths)
            security.reset
            security.options = {'level' => level}.merge(paths.transform_keys(&:to_s))
          end

          # @return [Cli::Result] result of the scan of the storage
          def scan_storage = execute('scan', "--root-url=#{UriReader.file_url(storage)}")

          it 'does not write nor delete in a folder chosen by the client at level high' do
            orphan
            set_security('high')
            expect { scan_storage }.to(raise_error(Cli::BadArgument, /disabled by security level high/))
            expect(File.exist?(marker)).to(be(false))
            expect(File.directory?(orphan)).to(be(true))
          end

          it 'does not write nor delete outside of writable paths at level medium' do
            orphan
            set_security('medium', allowed_paths: [storage])
            expect { scan_storage }.to(raise_error(Cli::BadArgument, /not in security.writable_paths/))
            expect(File.exist?(marker)).to(be(false))
            expect(File.directory?(orphan)).to(be(true))
          end

          it 'does not read outside of allowed paths at level medium' do
            set_security('medium', writable_paths: [storage])
            expect { scan_storage }.to(raise_error(Cli::BadArgument, /no such file in security.allowed_paths/))
            expect(File.exist?(marker)).to(be(false))
          end

          it 'accepts a folder in allowed and writable paths at level medium' do
            orphan
            set_security('medium', allowed_paths: [storage], writable_paths: [storage])
            expect(scan_storage.data).to(eq('scan finished'))
            expect(File.read(marker)).to(eq('ak1'))
            expect(File.exist?(orphan)).to(be(false))
          end

          it 'refuses a previews folder that leaves the storage root at level medium' do
            set_security('medium', allowed_paths: [storage], writable_paths: [File.join(storage, 'previews')])
            FileUtils.mkdir_p(File.join(tmp, 'outside'))
            expect { execute('scan', "--root-url=#{UriReader.file_url(storage)}", '--previews-folder=../outside') }.to(raise_error(Cli::BadArgument, /not in security.writable_paths/))
            expect(File.exist?(File.join(tmp, 'outside', '.aspera_access_key'))).to(be(false))
          end
        end

        describe 'test and show: local files and tool options by security level' do
          let(:events) { [] }
          let(:security) { Cli::Security.instance }
          let(:allowed) { File.join(tmp, 'allowed').tap { |dir| FileUtils.mkdir_p(dir) } }
          let(:writable) { File.join(tmp, 'writable').tap { |dir| FileUtils.mkdir_p(dir) } }
          let(:outside) { File.join(tmp, 'outside').tap { |dir| FileUtils.mkdir_p(dir) } }
          let(:source) { File.join(allowed, 'a.mp4').tap { |f| File.write(f, 'mp4') } }

          before { allow(generator).to(receive(:generate)) }

          after { security.reset }

          # @param level [String] Security level
          def set_security(level)
            security.reset
            security.options = {'level' => level, 'allowed_paths' => [allowed], 'writable_paths' => [writable]}
          end

          it 'refuses test and show at level high (local programs)' do
            set_security('high')
            %w[test show].each do |command|
              expect { execute(command, source) }.to(raise_error(Cli::BadArgument, /disabled by security level high/))
            end
            expect(Generator).not_to(have_received(:new))
          end

          it 'does not write the preview outside of writable paths at level medium' do
            set_security('medium')
            expect { execute('test', source, 'mp4', "--base=#{File.join(outside, 'p')}") }.to(raise_error(Cli::BadArgument, /not in security.writable_paths/))
            expect(Generator).not_to(have_received(:new))
          end

          it 'writes the preview in writable paths at level medium' do
            set_security('medium')
            expect(execute('test', source, 'mp4', "--base=#{File.join(writable, 'p')}").data).to(start_with('Generated: ').and(end_with('p.mp4')))
          end

          it 'refuses options given to ffmpeg as they are at level medium (other inputs and outputs)' do
            set_security('medium')
            expect { execute('test', source, 'mp4', "--base=#{File.join(writable, 'p')}", '--reencode-ffmpeg=@json:{"in":["-i","/etc/hosts"]}') }
              .to(raise_error(Cli::BadArgument, /option reencode_ffmpeg: disabled by security level medium/))
          end

          it 'accepts options given to ffmpeg as they are at level low' do
            set_security('low')
            expect(execute('test', source, 'mp4', "--base=#{File.join(writable, 'p')}", '--reencode-ffmpeg=@json:{"out":["-crf","30"]}').data).to(start_with('Generated: '))
          end

          it 'refuses a scale that leaves the quotes of the ffmpeg filter, at any level' do
            set_security('low')
            expect { execute('test', source, 'mp4', "--video-scale=1:1',movie=/etc/hosts") }.to(raise_error(Cli::BadArgument, /video_scale: invalid value/))
            expect { execute('test', source, 'png', '--thumb-vid-scale=1:1\\') }.to(raise_error(Cli::BadArgument, /thumb_vid_scale: invalid value/))
            expect { execute('test', source, 'mp4', '--video-codec=-i') }.to(raise_error(Cli::BadArgument, /video_codec: invalid value/))
            # A line break: `^`/`$` of Ruby would match the first line only
            expect { execute('test', source, 'mp4', "--video-scale=1:1\n',movie=/etc/hosts") }.to(raise_error(Cli::BadArgument, /video_scale: invalid value/))
            expect(execute('test', source, 'mp4', "--base=#{File.join(writable, 'p')}", '--video-scale=w=min(iw,360):h=-2').data).to(start_with('Generated: '))
          end
        end

        describe 'scan: previews of deleted files' do
          let(:events) { [] }
          # @param id [String] file id
          # @return [Rest::CallError] error of the Node API for a file that does not exist
          def not_found(id) = Rest::CallError.new(messages: ["HTTP 404 #{id}"], response: instance_double(Net::HTTPResponse, code: '404'))

          before do
            # Storage root contains folder `d` (`d1`, with file `f2`), and the previews folder (skipped)
            allow(node).to(receive(:resolve_api_fid).with('1', '/').and_return(Node::NodeFileId.new(node, '1')))
            allow(node).to(receive(:read).with('files/1').and_return({'id' => '1', 'path' => '/', 'type' => 'folder'}))
            allow(node).to(receive(:read_folder_content).with('1').and_return([{'id' => 'p1', 'name' => 'previews', 'type' => 'folder'}, {'id' => 'd1', 'name' => 'd', 'type' => 'folder'}]))
            # `f8` exists, not found by the scan (e.g. skipped folder), `f9` was deleted
            allow(node).to(receive(:read).with('files/f8').and_return({'id' => 'f8', 'type' => 'file'}))
            allow(node).to(receive(:read).with('files/f9').and_raise(not_found('f9')))
            allow(node).to(receive(:delete))
          end

          context 'with remote storage' do
            before do
              allow(node).to(receive(:read_folder_content).with('p1').and_return(%w[f2 f8 f9].map { |id| {'id' => "pv-#{id}", 'name' => "#{id}.asp-preview"} }))
              allow(node).to(receive(:read_folder_content).with('p1', {name: 'f9.asp-preview'}).and_return([{'id' => 'pv-f9', 'name' => 'f9.asp-preview'}]))
            end

            it 'deletes them after a scan of the storage root' do
              expect(execute('scan').data).to(eq('scan finished (error images: 2)'))
              expect(node).to(have_received(:delete).once.with('files/pv-f9'))
              expect(node).not_to(have_received(:read).with('files/f2'))
            end

            it 'keeps them after a scan of a folder' do
              execute('scan', '%id:d1')
              expect(node).not_to(have_received(:delete))
            end

            it 'keeps a preview whose file cannot be checked' do
              allow(node).to(receive(:read).with('files/f9').and_raise(Rest::CallError.new(messages: ['HTTP 500'], response: instance_double(Net::HTTPResponse, code: '500'))))
              expect(execute('scan').data).to(eq('scan finished (error images: 2)'))
              expect(node).not_to(have_received(:delete))
              expect(logged).to(include('Cannot check preview f9.asp-preview: HTTP 500'))
            end
          end

          it 'deletes them on local storage, other files are kept' do
            storage = File.join(tmp, 'storage')
            FileUtils.mkdir_p(File.join(storage, 'd'))
            File.write(File.join(storage, 'd', 'a.png'), 'png')
            previews = File.join(storage, 'previews')
            %w[f2 f8 f9].each { |id| FileUtils.mkdir_p(File.join(previews, "#{id}.asp-preview")) }
            execute('scan', "--root-url=#{UriReader.file_url(storage)}")
            expect(Dir.children(previews).sort).to(eq(%w[.aspera_access_key f2.asp-preview f8.asp-preview]))
          end
        end

        describe 'trevents' do
          # Download completed in folder `d1`
          let(:download) { {'id' => 1, 'data' => {'direction' => 'receive', 'status' => 'completed', 'error_code' => 0, 'file_id' => 'd1'}} }
          let(:events) { [[download]] }

          it 'downloads, generates (error asset on failure) and uploads previews of files of the folder' do
            expect(execute('trevents').data).to(eq('trevents finished (error images: 2)'))
            expect(transfers).to(eq(%w[receive send]))
            expect(logged).to(include('Ignoring: /d/a.png: RuntimeError conversion failed', 'unknown entry type: weird'))
          end

          it 'tells how many files have no preview' do
            allow(transfer).to(receive(:start).and_raise(Transfer::Error, 'no transfer'))
            expect(execute('trevents').data).to(eq('trevents finished (files failed: 1)'))
            expect(logged).to(include('Ignore: /d/a.png: no transfer'))
          end

          describe 'at security level medium, with the checks of the transfer service' do
            # Service `transfer`, whose agent writes the original file on the local host
            let(:transfer) do
              context = Cli::Context.new
              # As the commands of `mcp server`
              context.options = Cli::Parser.new('test', ['--transfer.asynchronous=true'])
              context.options.declare(:notify, schema: Schema::Registry::NOTIFY_OPTIONS)
              context.options.declare(:dry_run, description: 'Dry run', allowed: Cli::Option::Type::BOOLEAN, default: false)
              Xfer::TransferAgent.new(context)
            end
            # Folders of the downloads
            let(:folders) { [] }

            before do
              agent = instance_double(Direct::Agent, local_files?: true, wait_for_completion: Transfer::Result::Success.new)
              allow(agent).to(receive(:start_transfer)) do |spec, **_|
                next unless spec['direction'].eql?('receive')
                folders.push(spec['destination_root'])
                File.write(File.join(spec['destination_root'], 'a.png'), 'png')
              end
              allow(transfer).to(receive_messages(agent_instance: agent, start: nil))
              allow(transfer).to(receive(:start).and_call_original)
              Cli::Security.instance.options = {'level' => 'medium'}
            end

            after { Cli::Security.instance.reset }

            it 'downloads the files in the temporary folder of the command, which is not in writable_paths, and waits for the transfers' do
              expect(execute('trevents').data).to(eq('trevents finished (error images: 2)'))
              expect(folders.length).to(eq(1))
              expect(File.basename(folders.first)).to(start_with('prev_tmp.'))
              # Only while the command is executed
              expect { Cli::Security.instance.writable_path(folders.first) }.to(raise_error(Cli::BadArgument, /not in security.writable_paths/))
            end
          end

          it 'retries without iteration token if refused' do
            calls = 0
            allow(node).to(receive(:read).with('events', anything)) do
              calls += 1
              raise Rest::CallError, 'Invalid iteration_token' if calls.eql?(1)
              []
            end
            execute('trevents')
            expect(calls).to(eq(2))
            expect(logged).to(include(/Retrying without iteration token/))
          end

          it 'raises other errors' do
            allow(node).to(receive(:read).with('events', anything).and_raise(Rest::CallError, 'forbidden'))
            expect { execute('trevents') }.to(raise_error(Rest::CallError, 'forbidden'))
          end

          it 'skips a folder that no longer exists (404), raises other errors' do
            allow(node).to(receive(:read).with('files/d1').and_raise(Rest::CallError.new(messages: ['HTTP 404'], response: instance_double(Net::HTTPResponse, code: '404'))))
            expect(execute('trevents').data).to(eq('trevents finished'))
            expect(transfers).to(be_empty)
            events.replace([[download]])
            allow(node).to(receive(:read).with('files/d1').and_raise(Rest::CallError.new(messages: ['HTTP 500'], response: instance_double(Net::HTTPResponse, code: '500'))))
            expect { execute('trevents') }.to(raise_error(Rest::CallError, /HTTP 500/))
          end

          it 'skips a format' do
            execute('trevents', '--skip.formats=mp4')
            expect(transfers).to(eq(%w[receive send]))
          end

          it 'skips formats given as a list' do
            execute('trevents', '--skip.formats=@list:,mp4,png')
            expect(transfers).to(be_empty)
          end

          it 'skips types' do
            execute('trevents', '--skip.types=image')
            expect(transfers).to(be_empty)
          end

          it 'skips with the deprecated options' do
            execute('trevents', '--skip-format=mp4')
            expect(transfers).to(eq(%w[receive send]))
            transfers.clear
            execute('trevents', '--skip-types=image')
            expect(transfers).to(be_empty)
          end

          it 'refuses an unknown format or type' do
            expect { execute('trevents', '--skip.formats=gif') }.to(raise_error(Cli::BadArgument, /skip/))
            expect { execute('trevents', '--skip.types=sound') }.to(raise_error(Cli::BadArgument, /skip/))
          end
        end

        describe 'name or id from the Node API that is a path' do
          let(:events) { [[{'id' => 1, 'data' => {'direction' => 'receive', 'status' => 'completed', 'error_code' => 0, 'file_id' => 'd1'}}]] }
          # Victim file, outside of the temporary folder of the plugin (a subfolder of `tmp`)
          let(:victim) { File.join(tmp, 'victim.txt').tap { |f| File.write(f, 'important') } }

          before do
            # The listing of the folder is not trusted: the name is a path that leads to the victim, from the temporary folder
            allow(node).to(receive(:read_folder_content).with('d1').and_return([file_entry.merge('name' => "../#{File.basename(victim)}")]))
            allow(transfer).to(receive(:start))
          end

          it 'does not delete a file outside of the temporary folder' do
            execute('trevents')
            expect(File.exist?(victim)).to(be(true))
            expect(transfers).to(be_empty)
            expect(logged.grep(/path traversal/)).not_to(be_empty)
          end

          it 'does not use an id that is a path as a preview folder' do
            allow(node).to(receive(:read_folder_content).with('d1').and_return([file_entry.merge('id' => '../outside')]))
            execute('trevents')
            expect(transfers).to(be_empty)
            expect(logged.grep(/path traversal/)).not_to(be_empty)
          end

          it 'does not delete a local preview folder outside of the previews folder' do
            storage = File.join(tmp, 'storage')
            FileUtils.mkdir_p(File.join(storage, 'previews'))
            outside = File.join(storage, 'outside.asp-preview').tap { |dir| FileUtils.mkdir_p(dir) }
            events.replace([[{'id' => 1, 'types' => ['file.deleted'], 'data' => {'type' => 'file', 'id' => '../outside', 'parent_file_id' => 'd1'}}]])
            execute('events', "--root-url=#{UriReader.file_url(storage)}")
            expect(File.directory?(outside)).to(be(true))
            expect(logged.grep(/path traversal/)).not_to(be_empty)
          end
        end

        describe 'events' do
          # @param types [Array<String>] types of the file event
          def file_event(*types) = {'id' => 1, 'types' => types, 'data' => {'type' => 'file', 'id' => 'f2', 'parent_file_id' => 'd1'}}

          let(:events) { [[file_event('file.created')]] }

          before { allow(node).to(receive(:read).with('files/f2').and_return(file_entry.merge('path' => '/d/a.png'))) }

          it 'generates previews of new files' do
            expect(execute('events').data).to(eq('events finished (error images: 2)'))
            expect(transfers).to(eq(%w[receive send]))
          end

          it 'applies the filter' do
            execute('events', '--filter=*.mxf')
            expect(transfers).to(be_empty)
          end

          context 'with a deleted file' do
            before { events.replace([[file_event('file.deleted')]]) }

            it 'deletes its preview folder on remote storage' do
              allow(node).to(receive(:read_folder_content).with('p1', {name: 'f2.asp-preview'}).and_return([{'id' => 'pv2', 'name' => 'f2.asp-preview'}]))
              allow(node).to(receive(:delete))
              execute('events')
              expect(node).to(have_received(:delete).with('files/pv2'))
              expect(node).not_to(have_received(:read).with('files/f2'))
            end

            it 'does nothing on remote storage if there is no preview' do
              allow(node).to(receive(:read_folder_content).with('p1', anything).and_return([]))
              allow(node).to(receive(:delete))
              execute('events')
              expect(node).not_to(have_received(:delete))
            end

            it 'deletes its preview folder on local storage' do
              storage = File.join(tmp, 'storage')
              preview_dir = File.join(storage, 'previews', 'f2.asp-preview')
              FileUtils.mkdir_p(preview_dir)
              File.write(File.join(preview_dir, 'preview.png'), 'png')
              execute('events', "--root-url=#{UriReader.file_url(storage)}")
              expect(File.exist?(preview_dir)).to(be(false))
            end

            it 'logs an error if the preview cannot be deleted' do
              allow(node).to(receive(:read_folder_content).with('p1', anything).and_return([{'id' => 'pv2', 'name' => 'f2.asp-preview'}]))
              allow(node).to(receive(:delete).and_raise(Rest::CallError, 'forbidden'))
              expect(execute('events').data).to(eq('events finished'))
              expect(logged).to(include('Cannot delete preview of f2: forbidden'))
            end
          end

          context 'when reading the entry of the file fails' do
            # @param code [String] HTTP code
            def failing_read(code)
              allow(node).to(receive(:read).with('files/f2').and_raise(Rest::CallError.new(messages: ["HTTP #{code}"], response: instance_double(Net::HTTPResponse, code: code))))
            end

            it 'skips a file that no longer exists (404)' do
              failing_read('404')
              expect(execute('events').data).to(eq('events finished'))
              expect(transfers).to(be_empty)
            end

            it 'raises other errors of the API (500)' do
              failing_read('500')
              expect { execute('events') }.to(raise_error(Rest::CallError, /HTTP 500/))
            end
          end

          it 'resumes from the last processed event with once only' do
            filters = []
            allow(node).to(receive(:read).with('events', anything)) do |_path, filter|
              filters.push(filter.dup)
              filters.length.eql?(1) ? [{'id' => 7, 'data' => {'type' => 'folder'}}] : []
            end
            2.times { execute('events', '--once-only=yes') }
            expect(filters.map { |filter| filter['iteration_token'] }).to(eq([nil, '7']))
          end
        end

        it 'requires the previews folder on remote storage' do
          allow(node).to(receive(:read_folder_content).and_return([]))
          expect { execute('scan') }.to(raise_error(Cli::Error, /Folder \.?previews does not exist on node/))
        end
      end
    end
  end
end
