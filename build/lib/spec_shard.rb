# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

# Runs one part of the unit tests, so that CI runs the parts at the same time (Windows and JRuby are slow):
#   bundle exec ruby build/lib/spec_shard.rb <PART>/<PARTS> [<RSPEC_OPTIONS>...]
# Each spec file is in exactly one part: the parts together run the same examples as `rspec spec/`.
module SpecShard
  TOP = File.expand_path('../..', __dir__)
  # Loads the specs of the plugin bundles for `rspec spec/`: here they are listed one by one
  BUNDLE_LOADER = 'spec/plugin_bundle_specs_spec.rb'
  # Duration in seconds, with JRuby (the slowest), of the slowest files (most of them start processes), to balance the parts: an old value only makes a part longer
  SECONDS = {
    'spec/market_install_command_spec.rb'                                  => 312,
    'spec/plugin_api_contract_spec.rb'                                     => 128,
    'spec/secret/store/command_spec.rb'                                    => 111,
    'spec/exit_code_spec.rb'                                               => 71,
    'spec/completion_spec.rb'                                              => 70,
    'spec/secret/store/keepass_spec.rb'                                    => 54,
    'spec/ascp_managed_process_spec.rb'                                    => 39,
    'lib/aspera/plugins/xfer/spec/config_agents_jobs_spec.rb'              => 39,
    'lib/aspera/plugins/transferd/spec/transferd_service_cli_spec.rb'      => 36,
    'spec/plugin_skeleton_spec.rb'                                         => 33,
    'spec/rest/client_spec.rb'                                             => 29,
    'spec/oauth_load_spec.rb'                                              => 28,
    'spec/vault_manager_spec.rb'                                           => 27,
    'spec/runner_spec.rb'                                                  => 23,
    'spec/option_conflict_spec.rb'                                         => 22,
    'spec/startup_spec.rb'                                                 => 18,
    'spec/plugin_folder_spec.rb'                                           => 16,
    'spec/secret/store/azure_spec.rb'                                      => 16,
    'spec/gem_folder_spec.rb'                                              => 14,
    'lib/aspera/plugins/transferd/spec/transferd_service_commands_spec.rb' => 13,
    'spec/mcp/tool_spec.rb'                                                => 13,
    'spec/option_key_source_spec.rb'                                       => 11,
    'lib/aspera/plugins/xfer/spec/bundle_spec.rb'                          => 11,
    'spec/environment_spec.rb'                                             => 9,
    'lib/aspera/plugins/node/spec/bundle_spec.rb'                          => 8,
    'spec/command/help_schemas_spec.rb'                                    => 8,
    'spec/secret/store/hashicorp_vault_spec.rb'                            => 8,
    'spec/inflate_spec.rb'                                                 => 7,
    'spec/embedding_spec.rb'                                               => 7,
    'lib/aspera/plugins/direct/spec/agent_direct_async_spec.rb'            => 7,
    'spec/secret/store/encrypted_hash_spec.rb'                             => 7,
    'spec/oauth_jwt_spec.rb'                                               => 7,
    'lib/aspera/plugins/transferd/spec/bundle_spec.rb'                     => 6,
    'lib/aspera/plugins/faspio/spec/faspio_commands_spec.rb'               => 6,
    'lib/aspera/plugins/transferd/spec/transferd_client_spec.rb'           => 6,
    'spec/layer_boundary_spec.rb'                                          => 6,
    'spec/agent_factory_spec.rb'                                           => 6,
    'spec/secret/reference_encrypted_file_spec.rb'                         => 6,
    'spec/secret/hider_spec.rb'                                            => 5,
    'spec/test_kit_spec.rb'                                                => 5
  }.freeze
  DEFAULT_SECONDS = 0.7
  private_constant :SECONDS, :DEFAULT_SECONDS

  class << self
    # @return [Array<String>] Spec files, relative to the top folder
    def files
      Dir.glob(%w[spec/**/*_spec.rb lib/aspera/plugins/*/spec/**/*_spec.rb], base: TOP).reject { |file| file.eql?(BUNDLE_LOADER) || file.start_with?('spec/fixtures/') }.sort
    end

    # @param count [Integer] Number of parts
    # @return [Array<Array<String>>] Files of each part, about the same duration: the slowest files first, each in the shortest part
    def parts(count)
      parts = Array.new(count) { {seconds: 0, files: []} }
      files.map { |file| [SECONDS.fetch(file, DEFAULT_SECONDS), file] }.sort_by { |seconds, file| [-seconds, file] }.each do |seconds, file|
        part = parts.min_by { |candidate| candidate[:seconds] }
        part[:seconds] += seconds
        part[:files].push(file)
      end
      parts.map { |part| part[:files].sort }
    end
  end
end

if $PROGRAM_NAME.eql?(__FILE__)
  match = ARGV.shift.to_s.match(%r{\A([1-9]\d*)/([1-9]\d*)\z})
  abort("Usage: #{__FILE__} <PART>/<PARTS> [<RSPEC_OPTIONS>...]") if match.nil? || match[1].to_i > match[2].to_i
  Dir.chdir(SpecShard::TOP)
  # In this process: a command line with all the files would be too long on Windows
  require 'rspec/core'
  exit(RSpec::Core::Runner.run(ARGV + SpecShard.parts(match[2].to_i)[match[1].to_i - 1]))
end
