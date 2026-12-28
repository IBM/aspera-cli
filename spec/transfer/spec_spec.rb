# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative '../../lib/aspera/transfer/spec'
require_relative '../../lib/aspera/schema/documentation'
require_relative '../../lib/aspera/schema/validator'
require 'bundler/setup'

module Aspera
  module Transfer
    RSpec.describe(Spec) do
      describe '.resolve_target_rate' do
        it 'converts target_rate (bps) into target_rate_kbps' do
          ts = {'target_rate' => '100m'}
          described_class.resolve_target_rate(ts)
          expect(ts).to(eq({'target_rate_kbps' => 100_000}))
        end

        it 'rounds down to kbps' do
          ts = {'target_rate' => 1_999}
          described_class.resolve_target_rate(ts)
          expect(ts).to(eq({'target_rate_kbps' => 1}))
        end

        it 'overrides target_rate_kbps' do
          ts = {'target_rate_kbps' => 5, 'target_rate' => '1g'}
          described_class.resolve_target_rate(ts)
          expect(ts).to(eq({'target_rate_kbps' => 1_000_000}))
        end

        it 'removes a nil target_rate and keeps target_rate_kbps' do
          ts = {'target_rate_kbps' => 5, 'target_rate' => nil}
          described_class.resolve_target_rate(ts)
          expect(ts).to(eq({'target_rate_kbps' => 5}))
        end

        it 'leaves a transfer spec without target_rate unchanged' do
          ts = {'target_rate_kbps' => 5}
          described_class.resolve_target_rate(ts)
          expect(ts).to(eq({'target_rate_kbps' => 5}))
        end
      end

      describe '.stringify_exclude_times' do
        it 'sends an integer as a string, for the Node API and transferd, and leaves a string unchanged' do
          ts = {'exclude_newer_than' => -30, 'exclude_older_than' => '-86400', 'target_rate_kbps' => 5}
          described_class.stringify_exclude_times(ts)
          expect(ts).to(eq({'exclude_newer_than' => '-30', 'exclude_older_than' => '-86400', 'target_rate_kbps' => 5}))
        end
      end

      describe '.normalize' do
        it 'resolves pseudo-parameters, renames deprecated parameters, and removes nil values, also nested ones' do
          allow(Log.log).to(receive(:warn))
          ts = {
            'target_rate' => '10M', 'target_rate_kbps' => 5, 'exclude_newer_than' => -30, 'remove_empty_source_dir' => true,
            'sshfp' => nil, 'create_dir' => false, 'tags' => {'a' => nil, 'b' => {'c' => nil, 'd' => 1}}
          }
          described_class.normalize(ts)
          expect(ts).to(eq({
            'target_rate_kbps' => 10_000, 'exclude_newer_than' => '-30', 'remove_empty_source_directory' => true,
            'create_dir' => false, 'tags' => {'b' => {'d' => 1}}
          }))
        end

        it 'removes a deprecated parameter without value' do
          allow(Log.log).to(receive(:warn))
          ts = {'remove_empty_source_dir' => nil, 'target_rate' => nil}
          described_class.normalize(ts)
          expect(ts).to(be_empty)
        end
      end

      describe '.for_agent' do
        it 'renames the parameters that the agent reads under another name' do
          ts = {'overwrite' => 'always', 'resume_policy' => 'none', 'content_protection_password' => 'x', 'sshfp' => 'fp'}
          described_class.for_agent(ts, :connect)
          expect(ts).to(eq({'overwrite_policy' => 'always', 'resume' => 'none', 'content_protection_passphrase' => 'x', 'sshfp' => 'fp'}))
        end

        it 'renames for the Node API and transferd' do
          ts = {'sshfp' => 'fp', 'preserve_extended_attrs' => 'native', 'remove_empty_source_directory' => true}
          node_ts = ts.dup
          described_class.for_agent(node_ts, :node)
          expect(node_ts).to(eq({'ssh_fingerprint' => 'fp', 'preserve_xattrs' => 'native', 'remove_empty_source_directory' => true}))
          described_class.for_agent(ts, :transferd)
          expect(ts).to(eq({'ssh_fingerprint' => 'fp', 'preserve_extended_attrs' => 'native', 'remove_empty_source_dir' => true}))
        end

        it 'keeps the name of the agent if already given' do
          ts = {'overwrite' => 'always', 'overwrite_policy' => 'older'}
          described_class.for_agent(ts, :connect)
          expect(ts).to(eq({'overwrite_policy' => 'older'}))
        end

        it 'converts the names of an agent into those of another agent' do
          ts = {'ssh_fingerprint' => 'fp', 'preserve_xattrs' => 'native', 'remove_empty_source_directory' => true}
          described_class.for_agent(ts, :transferd, from: :node)
          expect(ts).to(eq({'ssh_fingerprint' => 'fp', 'preserve_extended_attrs' => 'native', 'remove_empty_source_dir' => true}))
        end

        it 'converts the values that the agent reads differently, then renames' do
          ts = {'resume_policy' => 'sparse_csum', 'overwrite' => 'never', 'http_fallback' => 'force'}
          described_class.for_agent(ts, :connect)
          expect(ts).to(eq({'resume' => 'sparse_checksum', 'overwrite_policy' => 'none', 'http_fallback' => true}))
        end

        it 'keeps a value already converted, or not listed' do
          ts = {'resume_policy' => 'sparse_checksum', 'overwrite' => 'always', 'http_fallback' => false}
          described_class.for_agent(ts, :transferd)
          expect(ts).to(eq({'resume_policy' => 'sparse_checksum', 'overwrite' => 'always', 'http_fallback' => false}))
        end

        it 'converts the values of the schema for the Node API emulator' do
          ts = {'resume_policy' => 'attrs', 'http_fallback' => 'force'}
          described_class.for_agent(ts, :transferd, from: :node)
          expect(ts).to(eq({'resume_policy' => 'attributes', 'http_fallback' => true}))
        end

        it 'gives force to the Node API as true, and keeps resume_policy' do
          ts = {'resume_policy' => 'attrs', 'http_fallback' => 'force'}
          described_class.for_agent(ts, :node)
          expect(ts).to(eq({'resume_policy' => 'attrs', 'http_fallback' => true}))
        end

        it 'leaves the transfer spec of agent direct unchanged' do
          ts = {'overwrite' => 'never', 'sshfp' => 'fp', 'resume_policy' => 'attrs', 'http_fallback' => 'force'}
          described_class.for_agent(ts, :direct)
          expect(ts).to(eq({'overwrite' => 'never', 'sshfp' => 'fp', 'resume_policy' => 'attrs', 'http_fallback' => 'force'}))
        end
      end

      describe '.restrict_to_peer' do
        it 'removes the parameters restricted by the security level, and the keys that are not parameters' do
          ts = {'remote_host' => 'h', 'ssh_args' => ['-v'], 'extra_opts' => [{'key' => '-v'}], 'session_initiation' => {}, :cipher => 'none'}
          ts.merge!('use_system_ssh' => true, 'ssh_private_key_path' => 'id_rsa', 'wss_cert_auth_path' => 'ca.pem')
          expect(described_class.restrict_to_peer(ts)).to(eq(%w[ssh_args extra_opts session_initiation use_system_ssh ssh_private_key_path wss_cert_auth_path]))
          expect(ts).to(eq({'remote_host' => 'h', :cipher => 'none'}))
        end

        it 'removes the parameters that act on the local host in the direction of the command' do
          ts = {'remote_host' => 'h', 'remove_after_transfer' => true, 'source_root' => '/home', 'proxy' => 'dnat://p', 'delete_before_transfer' => true}
          expect(described_class.restrict_to_peer(ts.dup, direction: 'send')).to(eq(%w[remove_after_transfer source_root proxy]))
          expect(described_class.restrict_to_peer(ts.dup, direction: 'receive')).to(eq(%w[proxy delete_before_transfer]))
          # the Node API emulator: its client sets them, as on a real node
          expect(described_class.restrict_to_peer(ts.dup)).to(be_empty)
        end

        it 'removes without report a parameter with a local effect that the peer leaves unset' do
          ts = {'remote_host' => 'h', 'source_root' => nil, 'delete_source' => false, 'ssh_args' => nil}
          expect(described_class.restrict_to_peer(ts, direction: 'send')).to(eq(['ssh_args']))
          expect(ts).to(eq({'remote_host' => 'h'}))
          # HSTS answers so to `files/upload_setup`
          expect(described_class.restrict_to_peer({'source_root' => ''}, direction: 'send')).to(be_empty)
        end

        it 'refuses an unknown direction' do
          expect { described_class.restrict_to_peer({}, direction: 'upload') }.to(raise_error(AssertError, /direction/))
        end

        it 'accepts the names of the agent of the peer' do
          ts = {'ssh_fingerprint' => 'fp', 'sshfp' => 'fp', 'ssh_args' => ['-v']}
          expect(described_class.restrict_to_peer(ts, from: :node)).to(eq(['ssh_args']))
          expect(ts).to(eq({'ssh_fingerprint' => 'fp', 'sshfp' => 'fp'}))
        end
      end

      describe '.filter_rules' do
        it 'gives the kind and pattern of each rule, in the order of the list' do
          expect(described_class.filter_rules([{'include' => '*.txt'}, {'exclude' => '*'}, {'include' => 'a'}])).to(eq([%w[include *.txt], %w[exclude *], %w[include a]]))
        end

        it 'refuses a rule that is not one key include or exclude with a string' do
          [{'include' => 'a', 'exclude' => 'b'}, {}, {'match' => 'a'}, {'include' => 1}, 'a'].each do |rule|
            expect { described_class.filter_rules([rule]) }.to(raise_error(ParameterError, /filters/), rule.inspect)
          end
          expect { described_class.filter_rules({'include' => 'a'}) }.to(raise_error(ParameterError, /filters/))
        end
      end

      describe '.for_agent with filters' do
        it 'gives filters as is to the Node API, in any order' do
          ts = {'filters' => [{'exclude' => 'a'}, {'include' => 'b'}, {'exclude' => 'c'}]}
          described_class.for_agent(ts, :node)
          expect(ts).to(eq({'filters' => [{'exclude' => 'a'}, {'include' => 'b'}, {'exclude' => 'c'}]}))
        end

        it 'gives filters as is to transferd, with include rules first' do
          ts = {'filters' => [{'include' => 'a'}, {'include' => 'b'}, {'exclude' => 'c'}]}
          described_class.for_agent(ts, :transferd)
          expect(ts).to(eq({'filters' => [{'include' => 'a'}, {'include' => 'b'}, {'exclude' => 'c'}]}))
        end

        it 'refuses for transferd an exclude rule before an include rule' do
          expect { described_class.for_agent({'filters' => [{'exclude' => 'a'}, {'include' => 'b'}]}, :transferd) }
            .to(raise_error(ParameterError, /transferd applies the include rules before the exclude rules/))
        end

        it 'checks the order of filters of the Node API emulator, for transferd' do
          expect { described_class.for_agent({'filters' => [{'exclude' => 'a'}, {'include' => 'b'}]}, :transferd, from: :node) }
            .to(raise_error(ParameterError, /transferd/))
        end

        it 'gives Connect lists of patterns, with exclude rules first' do
          ts = {'filters' => [{'exclude' => 'a'}, {'include' => 'b'}, {'include' => 'c'}]}
          described_class.for_agent(ts, :connect)
          expect(ts).to(eq({'exclude_patterns' => ['a'], 'include_patterns' => %w[b c]}))
          ts = {'filters' => [{'exclude' => 'a'}]}
          described_class.for_agent(ts, :connect)
          expect(ts).to(eq({'exclude_patterns' => ['a']}))
        end

        it 'refuses for Connect an include rule before an exclude rule' do
          expect { described_class.for_agent({'filters' => [{'include' => 'a'}, {'exclude' => 'b'}]}, :connect) }
            .to(raise_error(ParameterError, /connect applies the exclude rules before the include rules/))
        end

        it 'renames read_block_size and write_block_size for Connect' do
          ts = {'read_block_size' => 1024, 'write_block_size' => 2048}
          described_class.for_agent(ts, :connect)
          expect(ts).to(eq({'read_size' => 1024, 'write_size' => 2048}))
        end
      end

      describe 'schema of filters' do
        it 'accepts a list of rules with one key, include or exclude' do
          errors = ->(value) { Schema::Validator.instance.errors({'filters' => value}, Schema::Registry::TRANSFER_SPEC, partial: true) }
          expect(errors.call([{'include' => '*.txt'}, {'exclude' => '*'}])).to(be_empty)
          [[{'include' => 'a', 'exclude' => 'b'}], [{}], [{'match' => 'a'}], [{'include' => 1}], ['a'], {'include' => 'a'}].each do |value|
            expect(errors.call(value)).not_to(be_empty, value.inspect)
          end
        end
      end

      describe 'schema of http_fallback' do
        it 'accepts true, false and force only' do
          errors = ->(value) { Schema::Validator.instance.errors({'http_fallback' => value}, Schema::Registry::TRANSFER_SPEC, partial: true) }
          [true, false, 'force'].each { |value| expect(errors.call(value)).to(be_empty, value.inspect) }
          ['1', '0', 1, 'yes'].each { |value| expect(errors.call(value)).not_to(be_empty, value.inspect) }
        end
      end

      describe '.replace_deprecated' do
        it 'renames remove_empty_source_dir to remove_empty_source_directory, with a warning' do
          ts = {'remove_empty_source_dir' => true}
          expect(Log.log).to(receive(:warn)) { |&block| expect(block.call).to(include('remove_empty_source_directory')) }
          described_class.replace_deprecated(ts)
          expect(ts).to(eq({'remove_empty_source_directory' => true}))
        end

        it 'keeps the value of the new name if both are given' do
          ts = {'remove_empty_source_dir' => true, 'remove_empty_source_directory' => false}
          allow(Log.log).to(receive(:warn))
          described_class.replace_deprecated(ts)
          expect(ts).to(eq({'remove_empty_source_directory' => false}))
        end

        it 'replaces a deprecated parameter by a known parameter' do
          properties = described_class::SCHEMA.current['properties']
          properties.each do |name, node|
            next unless node.key?('x-replaced-by')
            expect(properties).to(have_key(node['x-replaced-by']), name)
            expect(node).to(have_key('x-deprecation'), name)
          end
        end
      end

      describe 'schema of exclude_newer_than and exclude_older_than' do
        it 'accepts an integer and a string, as the manual shows (hot folder)' do
          errors = ->(ts) { Schema::Validator.instance.errors(ts, Schema::Registry::TRANSFER_SPEC, partial: true) }
          valid_values = [-8, '-8']
          described_class::EXCLUDE_TIMES.each do |key|
            valid_values.each { |value| expect(errors.call({key => value})).to(be_empty, "#{key}: #{value.inspect}") }
            expect(errors.call({key => 1.5})).not_to(be_empty)
          end
        end
      end

      describe 'x-agents of the schema' do
        it 'names only known agents' do
          known = Agent::Factory::ALL.keys.map(&:to_s)
          described_class::SCHEMA.current['properties'].each do |name, node|
            expect(node.fetch('x-agents', []) - known).to(be_empty, "#{name}: unknown agent in x-agents")
          end
        end

        it 'gives x-agent-read only for agents that support the parameter: a name and values of the enum' do
          described_class::SCHEMA.current['properties'].each do |name, node|
            node.fetch('x-agent-read', {}).each do |agent, read|
              expect(CommandLineBuilder.supported_by_agent(agent, node)).to(be(true), "#{name}: x-agent-read for #{agent}")
              expect(read.keys).to(satisfy { |keys| !keys.empty? && (keys - %w[name values]).empty? }, "#{name}: x-agent-read of #{agent}: #{read.keys}")
              expect(read['name']).to(be_a(String), "#{name}: name for #{agent}") if read.key?('name')
              values = read.fetch('values', {})
              expect(values.keys - node.fetch('enum', values.keys)).to(be_empty, "#{name}: values for #{agent} not in the enum")
            end
          end
        end
      end

      describe '.doc_options' do
        # Formatter without styling
        let(:formatter) do
          Module.new do
            module_function

            def markdown_text(text) = text.to_s
            def special_format(special) = "<#{special}>"
            def tick(yes) = yes ? 'Y' : ' '
          end
        end

        # @return [Hash] row of each parameter, by name
        def rows(agent = nil)
          Schema::Documentation.new(formatter, described_class::SCHEMA, **described_class.doc_options(agent)).build.rows.to_h { |row| [row['name'], row] }
        end

        it 'lists supported agents, if not all, and the ascp option in the description' do
          expect(rows['preserve_acls']['description'].last(2)).to(eq(['(A, N, T)', '(`--preserve-acls={enum}`)']))
          expect(rows['cipher']['description']).not_to(include(a_string_starting_with('(A')))
        end

        it 'gives the name read by an agent, if not the same' do
          expect(rows['sshfp']['description']).to(include('(sent as `ssh_fingerprint` to N, T)'))
          expect(rows['cipher']['description']).not_to(include(a_string_starting_with('(sent as')))
        end

        it 'gives the values read by an agent, if not the same' do
          expect(rows['resume_policy']['description']).to(include('(values sent to C, D, H, T: `attrs` as `attributes`, `sparse_csum` as `sparse_checksum`, `full_csum` as `full_checksum`)'))
          expect(rows['overwrite']['description']).to(include('(values sent to C: `never` as `none`)'))
          expect(rows['cipher']['description']).not_to(include(a_string_starting_with('(values sent')))
        end

        it 'hides parameters supported by no agent' do
          expect(rows.keys).not_to(include('fasp_url'))
        end

        it 'lists only parameters supported by the given agent' do
          expect(rows(:direct).keys).to(include('preserve_acls'))
          expect(rows(:direct).keys).not_to(include('authentication'))
        end

        it 'adds one column per agent for the overview, without line of agents' do
          documentation = Schema::Documentation.new(formatter, described_class::SCHEMA, **described_class.doc_options(described_class::DOC_OVERVIEW)).build
          expect(documentation.columns).to(eq(%w[name type a c d h n t description]))
          preserve_acls = documentation.rows.find { |row| row['name'].eql?('preserve_acls') }
          expect(preserve_acls.slice('a', 'c', 'n', 't')).to(eq({'a' => 'Y', 'c' => ' ', 'n' => 'Y', 't' => 'Y'}))
          expect(preserve_acls['description']).not_to(include('(A, N, T)'))
        end
      end
    end
  end
end
