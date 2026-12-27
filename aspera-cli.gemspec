# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require_relative 'lib/aspera/cli/version'
require_relative 'lib/aspera/cli/info'
require 'openssl'

# expected extension of gemspec file
GEMSPEC_EXT = '.gemspec'
Gem::Specification.new do |spec|
  # get location of this file (shall be in project root)
  gemspec_file = File.expand_path(__FILE__)
  raise "Error: this file extension must be '#{GEMSPEC_EXT}'" unless gemspec_file.end_with?(GEMSPEC_EXT)
  raise "This file shall be named: #{Aspera::Cli::Info::GEM_NAME}#{GEMSPEC_EXT}" unless
    Aspera::Cli::Info::GEM_NAME.eql?(File.basename(gemspec_file, GEMSPEC_EXT).downcase)
  # the base name of this file shall be the gem name
  spec.name          = Aspera::Cli::Info::GEM_NAME
  spec.version       = Aspera::Cli::VERSION
  spec.authors       = ['Laurent Martin']
  spec.email         = ['laurent.martin.aspera@fr.ibm.com']
  spec.summary       = 'The automation interface for IBM Aspera, from command line to AI agents: ' \
    'transfers, packages, files and administration of Aspera on Cloud, Faspex, Shares, Node, Console, Orchestrator, High Speed Transfer Server'
  spec.description   = 'Open-source toolkit to automate, integrate and operate IBM Aspera products: high-speed transfers with FASP (ascp), ' \
    'send and receive packages, manage files and administer Aspera on Cloud, Faspex, Shares, Node, Console, Orchestrator and High Speed Transfer Server. ' \
    'Structured output for scripts and pipelines, presets and secret vaults for multiple environments, analysis of ascp logs. ' \
    'Usable by AI assistants and AI agents: in a shell (see llms.txt and the agent skill), or through its MCP (Model Context Protocol) server.'
  spec.homepage      = Aspera::Cli::Info::SRC_URL
  spec.license       = 'Apache-2.0'
  raise 'RubyGems 2.0 or newer is required' unless spec.respond_to?(:metadata)
  spec.metadata['allowed_push_host'] = 'https://rubygems.org' # push only to rubygems.org
  spec.metadata['homepage_uri']      = spec.homepage
  spec.metadata['source_code_uri']   = File.join(spec.homepage, 'tree/main/lib/aspera')
  spec.metadata['changelog_uri']     = File.join(spec.homepage, 'blob/main/CHANGELOG.md')
  spec.metadata['rubygems_uri']      = Aspera::Cli::Info::GEM_URL
  spec.metadata['documentation_uri'] = Aspera::Cli::Info::DOC_URL
  spec.require_paths = ['lib']
  spec.bindir        = 'bin'
  # list git files from specified location in root folder of project (this gemspec is in project root folder)
  files = Dir.chdir(File.dirname(gemspec_file)) { %x(git ls-files -z lib bin skills *.md LICENSE llms.txt docs/README.md docs/test-mcp-with-ai.md).split("\x0") }
  # development files of plugin bundles (specs, fixtures, tests, manual section) stay in the repository
  dev_patterns = %w[lib/aspera/plugins/*/spec/**/* lib/aspera/plugins/*/manual.erb.md]
  spec.files = files.reject { |file| dev_patterns.any? { |pattern| File.fnmatch?(pattern, file, File::FNM_PATHNAME) } }
  # specify executable names: must be after lines defining: spec.bindir and spec.files
  spec.executables = spec.files.grep(/^#{spec.bindir}/) { |f| File.basename(f) }
  spec.cert_chain  = ['certs/aspera-cli-public-cert.pem']
  if ENV.key?('SIGNING_KEY')
    signing_key = ENV.fetch('SIGNING_KEY')
    spec.signing_key = signing_key.start_with?('-----BEGIN ') ? OpenSSL::PKey.read(signing_key) : File.expand_path(signing_key)
    raise "Missing SIGNING_KEY file: #{spec.signing_key}" if spec.signing_key.is_a?(String) && !File.exist?(spec.signing_key)
  end
  spec.required_ruby_version = ">= #{Aspera::Cli::Info::RUBY_MINIMUM_VERSION}"
  spec.add_dependency('base64', '~> 0.3')
  spec.add_dependency('chunky_png', '~> 1.4')
  spec.add_dependency('csv', '~> 3.0')
  spec.add_dependency('execjs', '~> 2.0')
  spec.add_dependency('jmespath', '~> 1.6')
  spec.add_dependency('json_schemer', '~> 2.4')
  spec.add_dependency('jwt', '>= 2.0') # keep quite open as long as used methods are compatible. (for Orchestrator)
  spec.add_dependency('marcel', '>= 1.0', '< 3') # 1.x: Rails (Active Storage). Bundle `preview` requires 2.1
  spec.add_dependency('net-smtp', '~> 0.5')
  spec.add_dependency('net-ssh', '>= 7.3', '< 9') # 7.x: `net-scp` 4.1 and `net-sftp` 4.0 (Orchestrator)
  spec.add_dependency('rainbow', '~> 3.0')
  spec.add_dependency('regexp_parser', '!= 2.13.2') # 2.13.2 breaks json_schemer 2.5.0 at load
  spec.add_dependency('ruby-progressbar', '~> 1.0')
  spec.add_dependency('rubyzip', '~> 3.1')
  spec.add_dependency('terminal-table', '~> 4.0')
  spec.add_dependency('tty-spinner', '~> 0.9')
  spec.add_dependency('vault', '~> 0.18')
  spec.add_dependency('webrick', '~> 1.7')
  spec.add_dependency('websocket', '~> 1.2')
  spec.add_dependency('xml-simple', '~> 1.0')
end
