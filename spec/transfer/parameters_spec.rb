# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/transfer/parameters'
require 'securerandom'
require 'tmpdir'
require 'base64'
require 'bundler/setup'

module Aspera
  module Transfer
    RSpec.describe(Parameters) do
      let(:job_spec) do
        {'direction' => 'send', 'remote_host' => 'h', 'remote_user' => 'u', 'paths' => [{'source' => 'a'}], 'destination_root' => '/d'}
      end

      # @return [Array<String>] arguments of `ascp` for the given parameters added to the job spec
      def ascp_args(**parameters)
        described_class.new(job_spec.merge(parameters.transform_keys(&:to_s)), file_list: false).ascp_args.args
      end

      describe 'ssh_args' do
        it 'gives one --ssh-arg per argument, value attached, as an argument starts with a dash' do
          expect(Log.log).not_to(receive(:warn))
          args = ascp_args(ssh_args: ['-oBatchMode=yes', '-v'])
          expect(args.grep(/^--ssh-arg/)).to(eq(['--ssh-arg=-oBatchMode=yes', '--ssh-arg=-v']))
          # before the source and destination arguments
          expect(args.index('--ssh-arg=-v')).to(be < args.index('a'))
        end

        it 'refuses an argument that is not a string' do
          expect { ascp_args(ssh_args: [1]) }.to(raise_error(ParameterError, /ssh_args/))
        end
      end

      describe 'http_fallback_port and https_fallback_port' do
        # @return [Array<String>] values of option `-t`
        def fallback_ports(**parameters)
          args = ascp_args(**parameters)
          args.each_index.select { |i| args[i].eql?('-t') }.map { |i| args[i + 1] }
        end

        it 'gives one -t: the HTTPS port if the transfer is encrypted' do
          expect(fallback_ports(http_fallback_port: 8080, https_fallback_port: 8443)).to(eq(['8443']))
          expect(fallback_ports(http_fallback_port: 8080, https_fallback_port: 8443, cipher: 'aes-128')).to(eq(['8443']))
        end

        it 'gives the HTTP port without encryption, or if no HTTPS port' do
          expect(fallback_ports(http_fallback_port: 8080, https_fallback_port: 8443, cipher: 'none')).to(eq(['8080']))
          expect(fallback_ports(http_fallback_port: 8080)).to(eq(['8080']))
        end

        it 'gives no port without encryption if only the HTTPS port is set' do
          expect(fallback_ports(https_fallback_port: 8443, cipher: 'none')).to(eq([]))
          expect(fallback_ports(https_fallback_port: 8443)).to(eq(['8443']))
        end
      end

      describe 'http_fallback' do
        it 'adds the fallback certificate for true and force' do
          allow(Ascp::Installation.instance).to(receive(:path)) { |name| "/#{name}" }
          expect(ascp_args(http_fallback: true)).to(include('-y', '1', '-I', '/fallback_certificate'))
          expect(ascp_args(http_fallback: 'force')).to(include('-y', 'F', '-I', '/fallback_certificate'))
          expect(ascp_args(http_fallback: false)).to(include('-y', '0'))
          expect(ascp_args(http_fallback: false)).not_to(include('-I'))
        end

        it 'refuses a value other than true, false and force' do
          expect { ascp_args(http_fallback: '1') }.to(raise_error(ParameterError, /http_fallback/))
        end
      end

      describe 'filters' do
        it 'gives -N and -E in the order of the list' do
          expect(Log.log).not_to(receive(:warn))
          args = ascp_args(filters: [{'include' => '*.txt'}, {'exclude' => '*'}, {'include' => 'b'}])
          options = %w[-N -E]
          expect(args.each_index.select { |i| options.include?(args[i]) }.map { |i| args[i, 2] }).to(eq([%w[-N *.txt], %w[-E *], %w[-N b]]))
          # before the source and destination arguments
          expect(args.index('-N')).to(be < args.index('a'))
        end

        it 'refuses a rule that is not one key include or exclude' do
          expect { ascp_args(filters: [{'match' => 'a'}]) }.to(raise_error(ParameterError, /filters/))
        end
      end

      describe 'read_block_size, write_block_size, use_ipv6' do
        it 'give -g, -G, -6' do
          expect(Log.log).not_to(receive(:warn))
          args = ascp_args(read_block_size: 1_048_576, write_block_size: 2_097_152, use_ipv6: true)
          expect(args.each_cons(2).to_a).to(include(['-g', '1048576'], ['-G', '2097152']))
          expect(args).to(include('-6'))
          expect(ascp_args(use_ipv6: false)).not_to(include('-6'))
        end
      end

      describe 'http_fallback_proxy' do
        it 'gives -x, and the credentials in environment' do
          expect(Log.log).not_to(receive(:warn))
          proxy_password = SecureRandom.hex(8)
          exec_spec = described_class.new(job_spec.merge('http_fallback_proxy' => {'url' => 'proxy.example.com:3128', 'username' => 'pu', 'password' => proxy_password}), file_list: false).ascp_args
          expect(exec_spec.args.each_cons(2).to_a).to(include(['-x', 'proxy.example.com:3128']))
          expect(exec_spec.env).to(include('ASPERA_SCP_PROXY_AUTH_USER' => 'pu', 'ASPERA_SCP_PROXY_AUTH_PASSWORD' => proxy_password))
        end

        it 'sets no credentials if not given' do
          exec_spec = described_class.new(job_spec.merge('http_fallback_proxy' => {'url' => 'proxy.example.com'}), file_list: false).ascp_args
          expect(exec_spec.args.each_cons(2).to_a).to(include(['-x', 'proxy.example.com']))
          expect(exec_spec.env.keys.grep(/PROXY_AUTH/)).to(be_empty)
        end

        it 'refuses a proxy without url' do
          expect { ascp_args(http_fallback_proxy: {'username' => 'pu'}) }.to(raise_error(ParameterError, /http_fallback_proxy.url/))
        end
      end

      describe 'wss_cert_auth_path' do
        let(:wss_spec) { {'wss_enabled' => true, 'wss_port' => 443} }

        it 'is the certificate given with -i for Web Socket, before the trusted certificates' do
          expect(Log.log).not_to(receive(:warn))
          exec_spec = described_class.new(job_spec.merge(wss_spec, 'wss_cert_auth_path' => '/ca.pem'), file_list: false, trusted_certs: ['/store.pem']).ascp_args
          expect(exec_spec.args.each_cons(2).to_a).to(include(['-i', '/ca.pem']))
          expect(exec_spec.args).not_to(include('/store.pem'))
          expect(exec_spec.args).to(include('--ws-connect'))
        end

        it 'is not used without Web Socket, without warning' do
          expect(Log.log).not_to(receive(:warn))
          expect(ascp_args(wss_cert_auth_path: '/ca.pem')).not_to(include('/ca.pem'))
        end
      end

      describe 'sources and destination (operands)' do
        let(:dest64) { Base64.strict_encode64('/d') }

        it 'places them after --: a source starting with - is a path, not an option' do
          args = ascp_args(paths: [{'source' => '--ssh-arg=-oProxyCommand=x'}, {'source' => '-L.'}])
          expect(args.last(4)).to(eq(['--', '--ssh-arg=-oProxyCommand=x', '-L.', dest64]))
          expect(args.count('--')).to(eq(1))
        end

        it 'places --, after the options and ascp_args, before the destination given with a file list' do
          Dir.mktmpdir do |folder|
            described_class.file_list_folder = folder
            args = described_class.new(job_spec.merge('paths' => [{'source' => '-a'}]), ascp_args: ['-DD']).ascp_args.args
            expect(args.last(2)).to(eq(['--', dest64]))
            expect(args.index('-DD')).to(be < args.index('--'))
            expect(args.grep(/^--file-list=/).length).to(eq(1))
          ensure
            described_class.file_list_folder = nil
          end
        end

        it 'refuses a line break in a file list: it would add a path or shift the pairs' do
          Dir.mktmpdir do |folder|
            described_class.file_list_folder = folder
            expect { described_class.new(job_spec.merge('paths' => [{'source' => "a\n-b"}])).ascp_args }.to(raise_error(ParameterError, /line break/))
            expect { described_class.new(job_spec.merge('paths' => [{'source' => 'a', 'destination' => "b\nc"}])).ascp_args }.to(raise_error(ParameterError, /line break/))
          ensure
            described_class.file_list_folder = nil
          end
        end

        it 'refuses for ascp4 a source or destination_root starting with - (no end of options)' do
          ascp4 = {'use_ascp4' => true}
          expect { described_class.new(job_spec.merge(ascp4, 'paths' => [{'source' => '--ssh-arg=x'}]), file_list: false).ascp_args }.to(raise_error(ParameterError, /ascp4/))
          expect { described_class.new(job_spec.merge(ascp4, 'destination_root' => '-L.'), file_list: false).ascp_args }.to(raise_error(ParameterError, /ascp4/))
          args = described_class.new(job_spec.merge(ascp4), file_list: false).ascp_args.args
          expect(args.last(2)).to(eq(['a', '/d']))
          expect(args).not_to(include('--'))
        end
      end

      describe 'compression, read_threads, write_threads' do
        it 'are given to ascp4' do
          expect(Log.log).not_to(receive(:warn))
          exec_spec = described_class.new(job_spec.merge('use_ascp4' => true, 'compression' => 'lz4', 'read_threads' => 4, 'write_threads' => 2), file_list: false).ascp_args
          expect(exec_spec.exec).to(eq(:ascp4))
          expect(exec_spec.args).to(include('--compression=lz4', '--read-threads=4', '--write-threads=2'))
        end

        it 'are ignored by ascp, with a warning' do
          expect(Log.log).to(receive(:warn)) { |&block| expect(block.call).to(include('compression')) }
          args = ascp_args(compression: 'lz4')
          expect(args.grep(/compression/)).to(be_empty)
        end
      end
    end
  end
end
