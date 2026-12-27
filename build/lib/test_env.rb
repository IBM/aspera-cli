# frozen_string_literal: true

# SPDX-FileCopyrightText: IBM Corp.
# SPDX-License-Identifier: Apache-2.0

require 'set'
require 'json'
require_relative '../../lib/aspera/log'
require_relative '../../lib/aspera/assert'
require_relative '../../lib/aspera/uri_reader'
require_relative '../../lib/aspera/yaml'
require_relative 'paths'
require_relative '../../lib/aspera/hash_ext'
using Aspera::HashExt

# Test environment configuration and test definition management
# Provides utilities to load test configuration (servers, credentials) and parse test definitions
module TestEnv
  # Environment variable name that contains the URL to fetch test configuration
  # The configuration typically includes server URLs, credentials, and other test parameters
  ENV_VAR_REF_CONF = 'ASPERA_CLI_TEST_CONF_URL'
  # Strings of the configuration that mean `true`
  TRUE_STRINGS = %w[yes true].freeze
  # Allowed keys in test definitions (regular tests and template members, without `template`): See tests/README.md for detailed documentation
  ALLOWED_KEYS = %i{command args harness tags depends_on priority description pre post env $comment stdin expect vars}.freeze
  # Allowed keys in template instance definitions (entries with `instantiate`)
  INSTANCE_KEYS = %i{instantiate args tags vars priority description $comment}.freeze
  # Tags of tests that will (or might) fail
  EXPECTED_FAIL = %i[cleanup must_fail flaky].freeze
  # Tags that change the way a test is executed (see `rakelib/test.rake`)
  SPECIAL_TAGS = (EXPECTED_FAIL + %i[save_output tmp_conf background tty]).freeze
  # Active tags: they have an effect, so they are valid even if used by a single test.
  # Other tags only group tests: a grouping tag used by a single test is probably a typo.
  ACTIVE_TAGS = (SPECIAL_TAGS + %i[interactive no_doc]).freeze

  # Execution context for a running test case, injected as `t` in every eval binding.
  #
  # Holds the current test's full name and, for a test generated from a template instance,
  # the instance name and the names of the template members (siblings).
  #
  # All file-based helpers operate on test-case names → state files under PATH_TMP_STATES.
  # When called without argument they target the current test; when called with the name
  # of a sibling template member, they qualify it with the instance name. Other names are
  # used unchanged:
  #
  #   t.out_file                        # PATH_TMP_STATES/aoc_user_suite.current_test.out
  #   t.out_file('sibling_test')        # PATH_TMP_STATES/aoc_user_suite.sibling_test.out
  #   t.saved_output('sibling_test')    # reads  aoc_user_suite.sibling_test.out
  #   t.saved_output('regular_test')    # reads  regular_test.out
  #   t.stop_process('background')      # kills  aoc_user_suite.background (if sibling)
  class Context
    # @param name     [String] fully-qualified name of the current test case
    # @param prefix   [String, nil] instance name for cross-references, or nil
    # @param siblings [Array<String>] names of template members qualified with prefix
    def initialize(name, prefix = nil, siblings = [])
      @name     = name
      @prefix   = prefix
      @siblings = siblings
    end

    # Resolve a test-case name to its fully-qualified form.
    # When called without argument (nil sentinel), returns the current test name unchanged.
    # When called with a sibling template member name, prepends the instance name.
    # @param name [String, Symbol, nil] test name, or nil to mean the current test
    # @return [String] fully-qualified test-case name
    def resolve(name)
      return @name if name.nil?
      name = name.to_s
      @siblings.include?(name) ? "#{@prefix}.#{name}" : name
    end

    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [Pathname] .out file for the current test (no arg) or a named sibling
    def out_file(name = nil)
      PATH_TMP_STATES / "#{resolve(name)}.out"
    end

    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [Pathname] .err file for the current test (no arg) or a named sibling
    def err_file(name = nil)
      PATH_TMP_STATES / "#{resolve(name)}.err"
    end

    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [Pathname] .pid file for the current test (no arg) or a named sibling
    def pid_file(name = nil)
      PATH_TMP_STATES / "#{resolve(name)}.pid"
    end

    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [Integer] PID stored by a `background` test case
    def pid_of_test(name = nil)
      pid_file(name).read.to_i
    end

    # Read the value saved by a `save_output` test case
    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [String] Saved output, without final newline
    def saved_output(name = nil)
      state_file = out_file(name)
      value = state_file.read.chomp
      Aspera::Log.instance.logger.info("Read: #{state_file}: #{value}")
      value
    end

    # Terminate the process started by a `background` test case, and wait for its end
    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [void]
    def stop_process(name = nil)
      Aspera::Log.instance.logger.info("Stopping process for test case: #{resolve(name)}")
      pid = pid_of_test(name)
      Process.kill('TERM', pid)
      _, status = Process.waitpid2(pid)
      Aspera::Log.instance.logger.info("Status: #{status}")
    rescue Errno::ECHILD
      nil
    end

    # Check that the process started by a `background` test case is still running
    # @param name [String, Symbol, nil] test name, see {#resolve}
    # @return [void]
    # @raise [Errno::ESRCH] If the process is not running
    def check_process(name = nil)
      pid = pid_of_test(name)
      r = Process.kill(0, pid)
      Aspera::Log.instance.logger.info("Kill 0 : #{r}")
    end
  end
  # Regular expression pattern that plugin names must match (lowercase alphanumeric and underscores only)
  PLUGIN_NAME_PATTERN = /\A[a-z0-9_]+\z/

  # Load the full test configuration parameters (servers, credentials) from file or other source (e.g. vault)
  # Configuration is loaded from the URL specified in ENV_VAR_REF_CONF environment variable
  # Results are memoized and frozen to prevent accidental modification
  # @return [Hash] Full test configuration parameters (frozen)
  def configuration
    return @configuration if defined?(@configuration)
    Aspera.assert(ENV.key?(ENV_VAR_REF_CONF), "Missing env var: #{ENV_VAR_REF_CONF}", type: :warn)
    @configuration =
      if ENV.key?(ENV_VAR_REF_CONF)
        Aspera::Yaml.safe_load(Aspera::UriReader.read(ENV[ENV_VAR_REF_CONF]))
      else
        {}
      end
    # Boolean keys of `ui` are booleans in a configuration file: `'no'` (a String) is refused by the schema of the option
    ui = @configuration.dig('cli_default', 'ui')
    %w[interactive ask_optional hidden_silent].each do |key|
      ui[key] = TRUE_STRINGS.include?(ui[key]) if ui.is_a?(Hash) && ui[key].is_a?(String)
    end
    @configuration.freeze
  end

  # Retrieve a test environment config parameter.
  # A string value `@extend:...@preset:path@...` is expanded with the other parameters of the configuration.
  # @param path [String] Dot-separated path in config
  # @return [Object] Value found at given path
  def conf_data(path)
    current = configuration
    path.split('.').each do |k|
      current = current[k]
      raise "Missing config: #{k} for #{path}" if current.nil?
    end
    current = current.delete_prefix('@extend:').gsub(/@preset:([^@]+)@/) { conf_data(Regexp.last_match(1)).to_s } if current.is_a?(String) && current.start_with?('@extend:')
    current
  end

  # Normalize one raw test definition loaded from [`tests.yml`](tests/tests.yml).
  #
  # This step validates supported keys and applies per-definition defaults, but it
  # intentionally does not derive the plugin tag from the first command yet.
  # Plugin/tag derivation is done on all tests in [`descriptions()`](build/lib/test_env.rb).
  # Template members are normalized once instantiated, i.e. with the instance arguments.
  #
  # @param name [String] Test definition name as found in the YAML file
  # @param properties [Hash] Mutable raw test definition properties
  # @return [Hash] The normalized properties hash
  def normalize_test(name, properties)
    properties.symbolize_keys!
    unsupported_keys = properties.keys - ALLOWED_KEYS
    raise "Unsupported key(s): #{unsupported_keys} in #{name}" unless unsupported_keys.empty?
    properties[:command] = Aspera::Cli::Info::CMD_NAME unless properties.key?(:command)
    properties[:args] ||= []
    properties[:tags] ||= []
    properties[:tags].map!(&:to_sym)
    properties[:tags].push(:ats) if properties[:args].include?('ats') && !properties[:tags].include?(:ats)
    raise "harness must be a Hash in #{name}" unless properties[:harness].nil? || properties[:harness].is_a?(Hash)
    raise "Priority must be a positive integer in #{name}: #{properties[:priority].inspect}" unless properties[:priority].nil? || (properties[:priority].is_a?(Integer) && properties[:priority].positive?)
    raise "Tags `tty` and `background` cannot be combined in #{name}" if properties[:tags].include?(:tty) && properties[:tags].include?(:background)
    if properties[:args].include?('wizard')
      properties[:env] ||= {}
      # A test can set its own value, e.g. `ASCLI_WIZ_TEST: ~` (unset) to run the interactive steps of the wizard
      properties[:env]['ASCLI_WIZ_TEST'] = 'yes' unless properties[:env].key?('ASCLI_WIZ_TEST')
    end
    properties
  end

  # Generate the tests of one template instance.
  #
  # Each member of the template gives a test `<instance>.<member>`, with the instance
  # arguments prepended, the instance name and tags added, and the instance vars merged.
  # References to sibling members in `depends_on` are qualified with the instance name.
  #
  # @param instance_name [String] Name of the `instantiate` entry
  # @param instance [Hash] Properties of the `instantiate` entry
  # @param templates [Hash{String=>Hash{String=>Hash}}] Template members by template name
  # @return [Hash{String=>Hash}] Generated test definitions indexed by test name
  def instantiate(instance_name, instance, templates)
    unsupported_keys = instance.keys - INSTANCE_KEYS
    raise "Unsupported key(s): #{unsupported_keys} in #{instance_name}" unless unsupported_keys.empty?
    members = templates.fetch(instance[:instantiate]) { raise "Unknown template: #{instance[:instantiate]} in #{instance_name}" }
    siblings = members.keys
    members.to_h do |member_name, member|
      test_name = "#{instance_name}.#{member_name}"
      context = Context.new(test_name, instance_name, siblings)
      properties = Marshal.load(Marshal.dump(member))
      properties[:args] = (instance[:args] || []) + (properties[:args] || [])
      properties[:tags] = [instance_name, *properties[:tags], *instance[:tags]].map(&:to_sym).uniq
      properties[:vars] = (properties[:vars] || {}).merge(instance[:vars]) if instance.key?(:vars)
      properties[:priority] = instance[:priority] if instance.key?(:priority)
      properties[:depends_on] = properties[:depends_on].map { |dependency| context.resolve(dependency) } if properties.key?(:depends_on)
      normalize_test(test_name, properties)
      properties[:instance_prefix] = instance_name
      properties[:siblings] = siblings
      [test_name, properties]
    end
  end

  # Load test definitions, expand template instances, and finalize derived tags.
  #
  # An entry with `template` is a member of that template and is not executable by itself.
  # An entry with `instantiate` is replaced, at its position, by the tests generated from
  # the members of that template.
  # Tests are then ordered by `order`: dependencies, `priority`, then position in `tests.yml`.
  #
  # @param files [Array<Pathname>] Files of definitions: `tests/tests.yml`, then those of the bundles
  # @return [Hash{String=>Hash}] Executable test definitions indexed by final test name
  def descriptions(files = definition_files)
    entries = {}
    files.each do |file|
      Aspera::Yaml.safe_load(file.read).each do |name, properties|
        raise "Test #{name} of #{file} is already defined" if entries.key?(name)
        entries[name] = properties.symbolize_keys
      end
    end
    templates = {}
    entries.each do |name, properties|
      next unless properties.key?(:template)
      raise "Template member cannot instantiate a template: #{name}" if properties.key?(:instantiate)
      (templates[properties[:template]] ||= {})[name] = properties.except(:template)
    end
    unused = templates.keys - entries.values.filter_map { |properties| properties[:instantiate] }
    raise "Template(s) never instantiated: #{unused.join(', ')}" unless unused.empty?
    tests = {}
    entries.each do |name, properties|
      next if properties.key?(:template)
      if properties.key?(:instantiate)
        tests.merge!(instantiate(name, properties, templates))
      else
        tests[name] = normalize_test(name, properties)
      end
    end
    # Grouping tags written in the definitions (not active, not derived from the plugin or the instance name)
    declared = Set.new
    tests.each_value do |properties|
      plugin_sym = properties[:args].find { |s| !s.start_with?('-', '@') }&.to_sym
      raise "Plugin name must match #{PLUGIN_NAME_PATTERN}: #{plugin_sym}" unless plugin_sym.nil? || plugin_sym.to_s.match?(PLUGIN_NAME_PATTERN)
      properties[:plugin] = plugin_sym unless plugin_sym.nil?
      declared.merge(properties[:tags] - ACTIVE_TAGS - [plugin_sym, properties[:instance_prefix]&.to_sym, :ats])
      properties[:tags].unshift(plugin_sym) unless plugin_sym.nil? || properties[:tags].include?(plugin_sym)
    end
    # A grouping tag shall select at least 2 tests (with those that have it through their plugin): else it is probably a typo
    single = declared.select { |tag| tests.count { |_name, properties| properties[:tags].include?(tag) } < 2 }
    raise "Grouping tag(s) used by a single test (typo?): #{single.to_a.join(', ')}. Active tags: #{ACTIVE_TAGS.join(', ')}" unless single.empty?
    order(tests)
  end

  # @param top [Pathname] Top folder of the project
  # @return [Array<Pathname>] `tests/tests.yml`, then the `spec/tests.yml` of each bundle in `lib/aspera/plugins/`, by name of bundle
  def definition_files(top = Paths::TOP)
    [top / Paths::TEST_DEFS.relative_path_from(Paths::TOP)].concat(top.glob(Paths::BUNDLE_TEST_DEFS_GLOB).sort)
  end

  # Order tests for execution.
  #
  # Sort levels, first one wins:
  # 1. A test comes after the tests in its `depends_on`.
  # 2. `priority`: 1 is the highest, a test without priority comes after all tests with one.
  # 3. Position in `tests.yml`.
  #
  # So a test with a priority brings its dependencies forward with it.
  #
  # @param tests [Hash{String=>Hash}] Test definitions in `tests.yml` order
  # @return [Hash{String=>Hash}] The same test definitions in execution order
  def order(tests)
    position = tests.keys.each_with_index.to_h
    sort_key = ->(name) { [tests[name][:priority] || Float::INFINITY, position[name]] }
    ordered = {}
    visiting = []
    visit = lambda do |name|
      return if ordered.key?(name)
      raise "Circular dependency: #{[*visiting.drop_while { |n| n != name }, name].join(' -> ')}" if visiting.include?(name)
      visiting.push(name)
      (tests[name][:depends_on] || []).sort_by(&sort_key).each do |dependency|
        raise "Unknown test in depends_on of #{name}: #{dependency}" unless tests.key?(dependency)
        visit.call(dependency)
      end
      visiting.pop
      ordered[name] = tests[name]
    end
    tests.keys.sort_by(&sort_key).each { |name| visit.call(name) }
    ordered
  end

  # Command-line options of `harness`: added to the command, not to the manual.
  # A Hash or Array value is given as `@json:`, other values as is.
  #
  # @param harness [Hash, nil] Option name => value, e.g. `{poll: {interval: 5}}`
  # @return [Array<String>] Options, e.g. `['--poll=@json:{"interval":5}']`
  def harness_args(harness)
    (harness || {}).map do |name, value|
      "--#{name}=#{value.is_a?(Hash) || value.is_a?(Array) ? "@json:#{JSON.generate(value)}" : value}"
    end
  end
  module_function :configuration, :conf_data, :normalize_test, :instantiate, :descriptions, :definition_files, :order, :harness_args
end
