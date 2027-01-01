# Architecture Documentation

## Overview

The IBM Aspera CLI (`ascli`) is a Ruby-based command-line interface that provides unified access to IBM Aspera's high-speed file transfer products and services. The architecture follows a modular, plugin-based design that separates concerns between command processing, API communication, and transfer execution.

## System Architecture

![Architecture Diagram](architecture.svg)

The architecture diagram illustrates the layered structure of `ascli` and its interactions with external components.
Source: [`architecture.drawio`](architecture.drawio), exported by `rake doc:diagrams`.

## Architectural Layers

### Local System Layer

The foundation layer consists of the local execution environment:

- **Operating System**: Cross-platform support (Linux, macOS, Windows)
- **Ruby Runtime**: Ruby interpreter, minimum version `RUBY_MINIMUM_VERSION` in [`lib/aspera/cli/info.rb`](../lib/aspera/cli/info.rb) (CI tests: matrix in [`.github/workflows/test.yml`](../.github/workflows/test.yml))
- **Ruby Gems**: Third-party dependencies managed via Bundler
- **Transfer Agents**: Multiple FASP client implementations, selected with option `--transfer`
  - `ascp` (client): The core FASP protocol implementation (`direct`)
  - Transfer SDK (trSDK): gRPC-based transfer daemon (`transferd`)
  - Connect: Browser-based transfer client (`connect`)
  - Desktop: Aspera Desktop Client integration, over JSON-RPC; the client runs the Transfer SDK underneath (`desktop`)
- **`async`** (Aspera Sync): FASP client started by the `sync` commands, see [Async Sync](#async-sync)
- **Remote Transfer Agents**: The transfer runs on a server, see [Remote Systems Layer](#remote-systems-layer)
  - HTTPGW: HTTP Gateway for firewall-friendly transfers (`httpgw`)
  - Node: Direct Node API transfers (`node`)

### Core Application Layer (`aspera-cli` gem)

The central green component in the diagram represents the Ruby gem that implements all CLI functionality.

#### Entry Point

**File**: [`bin/ascli`](../bin/ascli)

The main executable script that:

- Sets up UTF-8 encoding for internationalization
- Pre-parses early logging options before full initialization: `--log-level` / `--log.level`, `--log-format` / `--log.format`, `--logger` / `--log.type` (`--log-format` and `--logger` are deprecated)
- Loads optional code coverage (`aspera/coverage`)
- Fixes the home directory on Windows via `Environment.instance.fix_home`
- Delegates to the main CLI processor

```ruby
#!/usr/bin/env ruby
# Pre-parses logging options before full initialization
ARGV.each { |arg| ... }
require 'aspera/coverage'
require 'aspera/environment'
require 'aspera/cli/runner'
Aspera::Environment.instance.fix_home
Aspera::Cli::Runner.new(ARGV).run
```

#### Runner and Context

**Files**: [`lib/aspera/cli/runner.rb`](../lib/aspera/cli/runner.rb), [`lib/aspera/cli/context.rb`](../lib/aspera/cli/context.rb)

The `Runner` class orchestrates the full command lifecycle:

- **`run`**: Main entry point — calls `run_with_result`, displays the result via `Formatter`, handles all exceptions, and exits with the appropriate status code.
- **`run_with_result`**: Pure computation entry point — initializes all agents and options, resolves the target plugin, executes the action, and returns a `Result` object. Raises on error. Used by the MCP server ([`mcp/tool.rb`](../lib/aspera/cli/mcp/tool.rb)) to run commands in-process. With option `poll`, the repeated runs are executed by the block given by `run`, before the locks are released, the transfer agent is shut down and the temporary files are deleted; without block, the `Result::Poll` is returned and nothing is executed.

All shared objects are held in a `Context` instance and passed to plugins by reference.
Members: `options` (`Parser`), `transfer` (service `transfer` of bundle `xfer`: `Plugins::Xfer::TransferAgent`, created on first use), `config` (`Plugins::Config`), `formatter`, `persistency`, `man_header`, `presets` (`PresetManager`), `vault` (`VaultManager`), `http_config` (`Http`), `main_folder`, `mailer` (`Mailer`), `secret_finder`, plus `progress_bar` and `help_requested`.

`Runner#init_agents_and_options` builds the context in this order:

1. `Formatter` and `Parser`, then global options
2. [`Bootstrapper`](../lib/aspera/cli/bootstrapper.rb) (`run`): one-time setup of shared services, before any plugin is instantiated:
   - `main_folder` (option `home`), `persistency`, `presets` (config file), `vault` (options `vault`, `vault_password`), `http_config`, `progress_bar`
   - plugin lookup folders
   - `@preset:` and `@vault:` extended-value handlers
   - global singletons: `Rest::Parameters`, `OAuth::Factory`, SSL, `Rest::ErrorAnalyzer` (those of transfers, `Ascp::Installation` and `Transfer::Parameters`, are set by the service `transfer` when it is created)
3. `Plugins::Config` (only a CLI plugin: option declaration and command handlers), then `Mailer` and `SecretFinder`

`Context#validate` checks that all mandatory members are set.
Then `run_with_result` adds the plugin folders (option `plugin.folder`), includes the modules that their bundles mount on `config` with their options, and creates the service `transfer`: its options are declared after those of `config`, and option `transfer` is read when the agents of the bundles of the plugin folders are known.

#### CLI Options

**Files**:

- [`parser.rb`](../lib/aspera/cli/parser.rb) — `Cli::Parser`: command-line argument processing, `get_next_command`, `get_next_argument`, `instance_identifier`
- [`option.rb`](../lib/aspera/cli/option.rb) (`Cli::Option`, the declaration of an option) and, in [`option/`](../lib/aspera/cli/option), [`declarator.rb`](../lib/aspera/cli/option/declarator.rb), [`registry.rb`](../lib/aspera/cli/option/registry.rb), [`value.rb`](../lib/aspera/cli/option/value.rb), [`type.rb`](../lib/aspera/cli/option/type.rb), [`source.rb`](../lib/aspera/cli/option/source.rb) — option declaration, storage, type validation and sources of values
- [`bool_value.rb`](../lib/aspera/cli/bool_value.rb), [`complete.rb`](../lib/aspera/cli/complete.rb), [`error.rb`](../lib/aspera/cli/error.rb) (`SchemaRequest`) — boolean values, kinds of completion, request of a schema
- [`command_line.rb`](../lib/aspera/cli/command_line.rb) — the command line as tokens: `CommandLine::Option` and `CommandLine::Argument` (words of the command line, not declarations)
- [`extended_value.rb`](../lib/aspera/cli/extended_value.rb) — Extended Value Syntax (`@json:`, `@yaml:`, `@ruby:`, `@preset:`, `@vault:`, `@args:`, …)
- [`options.schema.yaml`](../lib/aspera/cli/options.schema.yaml) — schema for global options

Key responsibilities:

- Declare and validate CLI options (boolean, string, integer, array, hash types)
- Composite options with dot-notation sub-keys (e.g. `--out.format=json`, `--log.level=debug`)
- Handle sensitive data (passwords, secrets) with masking ([`secret/hider.rb`](../lib/aspera/secret/hider.rb))
- Provide option inheritance and defaults from presets

Options are declared with the `option` DSL of [`Option::Declarator`](../lib/aspera/cli/option/declarator.rb), not only by plugins: `Formatter`, `TransferAgent` and `Http` `extend Option::Declarator` (plugins include it through `Base`). `Formatter` and `TransferAgent` declare their options on the parser with `declare_options(parser, target: self)`, so that `on_set:` callbacks are methods of that instance. `Config` includes the options of `Http` with `use_options` (`target:` gives the object of the `on_set:` callbacks: `Context#http_config`).

Option replaced by a key of a `Hash` option: `deprecation: {last:, message:, key: 'tls.insecure'}`. The value of the deprecated option is given to this key with its source (`Parser#key_setter`), so the `Hash` option alone holds the state and is read: the source with the highest priority wins, whatever the form it uses, and the key wins over the deprecated option from the same source. `convert:` gives the value of the key when the forms differ (e.g. `http_proxy`). The shorthand `log_level` of `log.level` uses the same callback. The sources are not read in the order of their priority (the preset of `-P` is read after the command line): `Option::Value` keeps the value given by each source (`#givens`), and the value of a `Hash` is these values merged by priority (`#merge_by_priority`), so a callback `on_set` or `convert:` must not depend on the order of the calls.

Global and bootstrap options (`Runner#declare_global_options`, `Bootstrapper`, `Parser#initialize`) are intentionally declared with `options.declare`, not with the `option` DSL: their defaults are read at runtime (current state of `Log`, `TempFileManager`, `Secret::Hider` and `Environment` singletons, `config_file` under the `home` folder, `home` after `Environment#fix_home`), and each bootstrap phase parses its options right before using them.

Unknown options: options are declared progressively (global options, `config` with its mounts, service `transfer`, the plugin of the command, then, during the command, the plugins that it creates), so a long option of the command line that is not declared when the command starts may be declared later.
Before the command is executed (after `--show-config`, not with `--help`), `Runner#run_with_result` calls `Parser#refuse_unknown_options`: a long option that is neither declared nor one of the names that the command may still declare (or an abbreviation of one) is refused with `UnknownOptions` (a `BadArgument`: `unprocessed options`, exit code 2), so that a mistyped option is not ignored by the command.
These names are derived from the class-level declarations, and computed only if a long option is not declared:

- `Base.declarable_option_names`: options of the `option_sources` of the plugin class and, recursively, of its `used_plugin_classes`: the plugins of its mounts. `Config` adds all plugins (`config wizard` and `config options` create any plugin), which loads their code. A plugin that creates another plugin other than by a mount overrides `used_plugin_classes`.
- `Context#service_option_names`: options of the classes of the services (manifest `services`) that can be created.

`Parser#final_errors` reports, after the command, the options declared later but not used by the command, the short options and the positional arguments not used (not after `UnknownOptions`: the command was not executed). Values of presets and environment variables of options never declared are not reported.

#### Plugin System

**Directory**: [`lib/aspera/cli/plugins/`](../lib/aspera/cli/plugins/)

The plugin architecture enables modular command implementation for different Aspera products:

**Base Plugin** ([`base.rb`](../lib/aspera/cli/plugins/base.rb)):

- Provides the Command DSL (`command`, `commands_under`, `crud_commands`, `option`, …) and the dispatcher
- Provides standard CRUD operations: `create`, `list`, `modify`, `show`, `delete` (`Base::Operations`)
- Provides bulk operation support (`--bulk`, `--bfail`)
- Implements resource identifier resolution (including percent-selector syntax)
- Manages plugin context (options, transfer agent, config, formatter)

**Product Plugins** (registered and exposed as top-level commands):

- [`aoc/commands.rb`](../lib/aspera/plugins/aoc/commands.rb) - Aspera on Cloud. Large groups of commands are in modules that it includes, each one declares its commands with a class method: [`commands/packages.rb`](../lib/aspera/plugins/aoc/commands/packages.rb), [`commands/short_links.rb`](../lib/aspera/plugins/aoc/commands/short_links.rb), [`commands/workflows.rb`](../lib/aspera/plugins/aoc/commands/workflows.rb) (the operations on workflows are in class [`Aoc::Automation`](../lib/aspera/plugins/aoc/automation.rb), without CLI)
- [`ats/commands.rb`](../lib/aspera/plugins/ats/commands.rb) - Aspera Transfer Service
- [`faspex5/commands.rb`](../lib/aspera/plugins/faspex5/commands.rb) - Faspex 5
- [`shares/commands.rb`](../lib/aspera/plugins/shares/commands.rb) - Aspera Shares
- [`node/commands.rb`](../lib/aspera/plugins/node/commands.rb) - Node API
- [`console/commands.rb`](../lib/aspera/plugins/console/commands.rb) - Aspera Console
- [`orchestrator/commands.rb`](../lib/aspera/plugins/orchestrator/commands.rb) - Aspera Orchestrator
- [`server/commands.rb`](../lib/aspera/plugins/server/commands.rb) - HSTS (High-Speed Transfer Server)
- [`cos/commands.rb`](../lib/aspera/plugins/cos/commands.rb) - IBM Cloud Object Storage
- [`httpgw/commands.rb`](../lib/aspera/plugins/httpgw/commands.rb) - HTTP Gateway
- [`faspio/commands.rb`](../lib/aspera/plugins/faspio/commands.rb) - Fasp.io Gateway
- [`alee/commands.rb`](../lib/aspera/plugins/alee/commands.rb) - Aspera Line Enterprise Edition
- [`transferd/commands.rb`](../lib/aspera/plugins/transferd/commands.rb) - Transfer Daemon: SDK installation and system service

The Faspex 4 plugin was removed (end of support).

**Utility Plugins** (registered commands but not product-specific):

- [`config.rb`](../lib/aspera/cli/plugins/config.rb) - Configuration management (mixins, each with its commands and their declaration: `PresetActions`, `VaultActions`, `PluginActions` with `MarketActions`, `CatalogActions`, `CompletionActions`; bundle `xfer` mounts `SyncActions`, `AscpLogsActions`, `AscpActions`, `TransferActions`, `ConfigCommands`)
- [`preview/commands.rb`](../lib/aspera/plugins/preview/commands.rb) - File preview generation
- [`mcp.rb`](../lib/aspera/cli/plugins/mcp.rb) - Model Context Protocol server (exposes `ascli` to AI assistants)

**Internal Base Classes** (excluded from factory registration via `IGNORE_PLUGINS`):

- [`base.rb`](../lib/aspera/cli/plugins/base.rb) - Abstract base class for all plugins
- [`basic_auth.rb`](../lib/aspera/cli/plugins/basic_auth.rb) - Module included by plugins using basic authentication (url/username/password): its `included` hook gives them its options
- [`oauth.rb`](../lib/aspera/cli/plugins/oauth.rb) - Module included by plugins using OAuth (it includes `BasicAuth`); its options come from modules `OauthWebOptions` (`client_id`, `client_secret`, `redirect_uri`) and `OauthJwtOptions` (`private_key`, `passphrase`), which a plugin of the web flow only can add with `use_options`
- [`factory.rb`](../lib/aspera/cli/plugins/factory.rb) - Plugin factory (singleton); discovers plugins by scanning the plugin folders

**External Plugins**: files `<name>.rb`, and bundles `<name>/plugin.yaml` (see "Plugin bundles"), of the folders of option `plugin.folder` and of folder `plugins` of the main folder (added by `Bootstrapper`), registered by `Factory` at security level `low`. The file name is the plugin name, the class is `Plugins::<CamelCase name>`. The file is loaded with `require`: it requires the files of the gem it uses (e.g. `require 'aspera/cli/plugins/base'`), since built-in files use `require_relative` and load only what they need. On an unexpected error (not a `Cli::Error`), `Runner` logs at level `info` the first line of the backtrace in a plugin folder. See "Writing a plugin" in the manual.

#### Command DSL

All plugins declare their command tree using a class-level DSL defined in `Base`, which makes the full command tree statically introspectable, self-documenting, and testable without execution.

**Key files**:

- [`lib/aspera/cli/command.rb`](../lib/aspera/cli/command.rb), [`command/mount.rb`](../lib/aspera/cli/command/mount.rb), [`argument.rb`](../lib/aspera/cli/argument.rb), [`option.rb`](../lib/aspera/cli/option.rb) — declarations by kind: `Cli::Command` (with `Command::Mount`), `Cli::Argument`, `Cli::Option`
- [`lib/aspera/cli/command/registry.rb`](../lib/aspera/cli/command/registry.rb) — `Command::Registry`: flat registry keyed by full path (`Array<Symbol>`), with `validate!`
- [`lib/aspera/cli/plugins/base.rb`](../lib/aspera/cli/plugins/base.rb) — DSL class methods; it includes the next two modules
- [`lib/aspera/cli/command/dispatcher.rb`](../lib/aspera/cli/command/dispatcher.rb) — `Command::Dispatcher`: walk of the tree of commands, resolution of arguments, execution of the action
- [`lib/aspera/cli/command/entities.rb`](../lib/aspera/cli/command/entities.rb) — `Command::Entities`: `crud_commands` and the methods that execute them (`entity_list`...), `bulk_result`, `query_read_delete`

**DSL class methods** (in `Base`):

| Method | Purpose |
| --- | --- |
| `command(id, **kwargs)` | Register a `Command`; `parent:` defaults to the enclosing `commands_under` scope |
| `commands_under(parent, description: nil) { … }` | Scope block setting the default parent for nested `command` calls. Re-entrant; `parent` is relative to the current scope. Auto-declares the parent node (`"Manage <name>"`) if not yet declared |
| `crud_commands(api:, entity:, operations:, name:, lookup:, **kwargs)` | Declare one leaf command per CRUD verb for a REST entity (see below) |
| `define_action_method(path) { … }` | `define_method` with the conventional `action_<path>` name; used for homogeneous generated commands |
| `option(name, description:, short:, allowed:, default:, on_set:, shorthand:, deprecation:, schema:)` | Declare a plugin option (stored as `Option`, declared on the parser in `Base#initialize`). Raises if an ancestor already declares it. The option always stores its value (read with `get_option`, shown by `--show-config`, merged for `Hash`/`Array`). `on_set:` is only needed to push the value to another object: called with the new (merged) value each time it is set, or without argument when a flag (`allowed: Option::Type::NONE`) is found. Symbol: instance method; lambda: executed on the plugin instance (same style rule as actions); other: object responding to `call`, e.g. `Log.instance.method(:level=)`. `shorthand:` for a `Hash` option: a `String` value is stored as `{shorthand => value}` (e.g. `--transfer=node`). `deprecation:` `{last: '4.27.0', message: 'use --out.level'}`: `last` is the last released version supporting the option without deprecation (the next version is not known when coding), shown in the warning, in help (`deprecated after 4.27.0: use --out.level`) and by `config options`. `help_depth:` for an option with `schema:`: levels of keys listed below the option by `-h` and `config options`, one line each (`--out.query=VALUE`, from `title`, else the first sentence of `description` of the key), default `Option::Value::DEFAULT_HELP_DEPTH`, `0` for none (e.g. `ts`: about a hundred parameters, documented in the manual); keys of variants (`oneOf`) are not listed |
| `use_options(source, target:)` | Include options declared by another plugin class or `Option::Declarator` module. `target:` lambda executed on the plugin instance, returns the object for Symbol and lambda `on_set:` callbacks of `source` (default: the plugin instance), e.g. `use_options Http, target: -> { http_config }` |
| `describe_option(name, description)` | Give the plugin its own description of an option declared by a shared source (`use_options`, `BasicAuth`, `Oauth`): only the description changes. Inherited by subclasses, applied by `declare_options` on a copy of the `Option` (the source is not changed), refused if no source of the plugin declares the option. Used by built-in plugins for `url`, `username`, `password` |
| `application_name(name)` | Human-readable application name shown in wizards |

**Command declaration** (`Command` attributes):

| Parameter | Type | Meaning |
| --- | --- | --- |
| `id` | `Symbol` | Unique identifier within its parent's namespace |
| `parent` | `Symbol \| Array<Symbol> \| nil` | Full path to parent; `nil` for root commands (usually implied by `commands_under`) |
| `description` | `String` | User-facing help text |
| `arguments` | `Array<Argument \| Hash>` | Positional arguments in parse order. On an **intermediate** node they are resolved before child dispatch (e.g. parent instance id); on a **leaf** they are resolved just before the action |
| `action` | `Symbol \| Proc \| nil` | Leaf action. **(1)** omitted → convention `action_<full_path_joined_by_underscores>`; **(2)** `Symbol` → named instance method; **(3)** `Proc` → inline, executed with `instance_exec` |
| `setup` | `Symbol \| nil` | Instance method called with `**ctx` after the node's `arguments` are resolved; returns a `Hash` merged into `ctx` for all descendants |
| `aliases` | `Array<Symbol> \| nil` | Alternative names accepted for this command (e.g. `aliases: [:recv]`), not accepted when the command is excluded by `condition:` |
| `transfer_paths` | `:send \| :receive \| nil` | File-list resolution delegated to `TransferAgent` (reads what remains after declared `arguments`) |
| `condition` | `Symbol \| nil` | Instance method returning `Boolean`; if `false`, command is excluded from dispatch but shown in help with an annotation. Not evaluated with `--help` |
| `query_schema` | `String \| nil` | Schema path for `--query` help; the runner then hints `--query=help` |
| `mount` | `Hash \| nil` | Expose a sub-tree of another plugin class under this node (see [Mounting another plugin's commands](#mounting-another-plugins-commands)) |

**Argument declaration** (`Argument`, usually given as a `Hash`):

| Parameter | Type | Meaning |
| --- | --- | --- |
| `name` | `Symbol` | Key in `ctx`, also used in help and error messages |
| `description` | `String` | Mandatory in the gem (checked by `spec/plugin_registry_spec.rb`): what to give (format, default, special values), in a few words without final period, shown by `-h` of the command. `identifier_description` and `body_description` (`Command::Entities`) give the common wording |
| `type` | `Class \| Array<Class> \| :identifier \| nil` | Validated type, default `String` (not set when `allowed:` is given); `:identifier` resolves via `options.instance_identifier` (supports percent-selector); explicit `nil` accepts any value (e.g. `config echo`) |
| `mandatory` | `Boolean` | Default `true`; optional arguments must come after all mandatory ones |
| `multiple` | `Boolean \| String` | `true`: consume all remaining; `String`: consume until the named marker |
| `default` | `Object \| nil` | Default value when `mandatory: false` and no argument provided |
| `schema` | `String \| nil` | JSON schema name for validation and `--help` introspection |
| `bulk` | `Boolean` | Result is always an `Array`; with `--bulk=yes` the argument is read as an array. Other arguments (e.g. the id of a parent node) are single values with `--bulk=yes` |
| `lookup` | `Symbol \| Proc \| nil` | Percent-selector resolver for `:identifier`: `send(lookup, field, value, **ctx)` or `instance_exec(field, value, **ctx, &lookup)` |
| `allowed` | `Array<Symbol> \| nil` | Allowed values (accept list) |
| `interactive` | `Boolean` | Prompt for the value when missing, for this argument only (`options.with_interactive`): an action that prompts for other values uses `options.with_interactive` explicitly |
| `complete` | `Symbol \| nil` | Values proposed by shell completion, one of `Complete::KINDS`: `:file`, `:folder` (local paths), `:destination_folder` (local folder unless the command sends files), `:preset`, `:preset_parameter`, `:transfer_job`. Also a parameter of `option`, and `x-cli-complete` (`file`, `folder`) for a key of a schema |

Arguments already present in `ctx` are not read from the command line: this is how a caller (e.g. a mount seed) or a leaf `setup:` provides a value. If the next argument on the command line is that same value, or `ALL`, it is skipped (e.g. `faspex5 packages receive ALL` with a public link to a package): other arguments are left for the following declared arguments, or for `transfer_paths:`.

**Rule**: every positional argument is declared with `arguments:`, so that `--help`, completion and `config commands` show it. Plugins never read positional arguments themselves (`options.get_next_argument`, `options.instance_identifier`). When an argument may come from elsewhere, declare it anyway and let the leaf `setup:` inject it in `ctx`, since a leaf setup runs before its arguments are resolved:

```ruby
command :show, description: 'Show a package', setup: :setup_package_id,
  arguments: [{name: :package_id, type: :identifier}],
  action: ->(package_id:, **) { ... }

# With a public link to a package, the id comes from the link and is not read from the command line
def setup_package_id(**)
  return {} unless @api_v5.pub_link_context&.key?('package_id')
  {package_id: @api_v5.pub_link_context['package_id']}
end
```

**Static validation**: `Command::Registry#validate!` is run for every plugin by [`plugin_registry_spec.rb`](../spec/plugin_registry_spec.rb), and once per class at first dispatch. It checks that:

- the parent of each `commands_under` is declared
- each leaf has an action (explicit, or method `action_<path>`) accepting any keyword (`**`)
- the methods named by `setup:`, `condition:`, `lookup:` and mount `instance:` exist
- arguments are readable: no mandatory argument after an optional one, no argument after a `multiple: true` one, `lookup:` only with `type: :identifier`, `complete:` one of `Complete::KINDS`
- an alias designates a single command, and does not hide a sibling command
- mounts are consistent (see [Mounting another plugin's commands](#mounting-another-plugins-commands))

The spec also checks that the test command displayed by the wizard of each plugin (`test_args`) is a leaf command of the plugin (`Command::Registry#command_path`).

**`crud_commands` helper**:

For each verb in `operations:` (default `Operations::ALL` = `create list modify show delete`) it registers a leaf command whose action calls `entity_<verb>(api:, entity:, **kwargs, **ctx)`:

- `show` / `modify` / `delete` get an `{name: :id, type: :identifier, lookup: lookup}` argument (unless `is_singleton:`); `delete` is bulk-capable
- `create` / `modify` get a `data` `Hash` argument; with `body_component:` its schema is taken from the OpenAPI registry (`schema_id:` is the name of the identifier in the path of `modify`, if it is not `id`)
- `api:` is resolved at runtime: `:@ivar` → instance variable, other `Symbol` → method call, `Proc` → `instance_exec`
- `entity:` may be a `Symbol`, resolved at runtime from `ctx` (e.g. `:sf_entity` injected by a parent `setup:`)
- `display_fields:`, `items_key:`, `is_singleton:`… are given to every `entity_<verb>`; an unknown key is refused when the class is loaded
- `list` reads all pages if the API client declares its paging protocol (`Rest::Client#paging`), else it makes one request

```ruby
commands_under :workflows do
  crud_commands api: :@automation_api, entity: 'workflows'
end
```

**Dispatcher algorithm** (`Base#execute_action` → `dispatch_from_registry`):

`execute_action` validates the registry once per class (`Command::Registry#validate!`), then calls `dispatch_from_registry([])`.

```text
dispatch_from_registry(current_path, ctx = {})
  spec    = registry[current_path]
  is_leaf = spec has no children

  # Phase A (skipped when --help)
  if !is_leaf
    resolve spec.arguments into ctx          # e.g. parent instance id (:identifier + lookup)
  ctx = ctx.merge(send(spec.setup, **ctx)) if spec.setup

  # Phase B
  if is_leaf
    dispatch_leaf:  raise HelpRequest if --help
                    execute_leaf: resolve spec.arguments into ctx, invoke action_for(spec) with **ctx
  else
    dispatch_child: raise HelpRequest if --help and no more args
                    command = options.get_next_command(children not hidden by condition, aliases:)
                    raise HelpRequest if --help and no more args
                    if child is mounted and not --help
                      return dispatch_mount(...)   # continue on the target plugin instance
                    dispatch_from_registry(current_path + [command], ctx)
```

Key properties of the `ctx` hash:

- **Additive**: each resolved argument and each `setup:` call enriches the accumulated context; descendants can rely on everything resolved by ancestors.
- **Intermediate node**: arguments and setup are resolved before the child command is selected, so context is available to all children.
- **Leaf node**: setup runs, then arguments are resolved, then the action receives `ctx` as keyword arguments.
- `transfer_paths:` — `TransferAgent#ts_source_paths` reads the file list from what remains in the argument stream, depending on `--sources`.

#### Action style convention

Body size is counted in lines (excluding `do`/`end` or `def`/`end`):

| Action body | Form |
| --- | --- |
| 1 line | inline `command :x, …, action: ->(**){…}` (or `->(arg:, **){…}`), without parentheses on `command` |
| 2–3 lines | inline `command(:x, …, action: lambda do \|**\| … end)`, with parentheses on `command` |
| 4 lines or more | named method `def action_<full_path>(**)`, no `action:` |
| used by several commands | named method regardless of size |

Parentheses on `command` are only needed for `lambda do…end` (see precedence rule below), and when rubocop requires them: a call inside a method body (e.g. `command(...)` in a DSL class method such as `sync_admin_commands`) is not a macro.

Exception: commands declared by a loop or from a table (e.g. `COMMANDS_GEN4_SPEC`, `define_action_method` in an `each`) have no `command(...)` call of their own to hold an inline action: they use a named method (or a block shared by the loop) regardless of size.

An action always accepts any keyword (`**`): it receives the whole accumulated context, whose keys depend on setups and arguments of ancestors. `validate!` rejects a lambda or method without `**` (a non-lambda `proc` is not checked, as it ignores extra keywords).

The same convention applies to `lookup:`.

**Precedence rule**: `lambda do...end` has low binding priority — if `command` is called without parentheses, Ruby attaches the `do...end` to `command` instead of `lambda`, causing `tried to create Proc object without a block` at class load time. Always use `command(...)` with parentheses when the action is a `lambda do...end`.

**Do not** use `lambda{ }` (braces with `lambda` keyword): rubocop's `SpaceInsideBlockBraces` forbids inner spaces, making multi-line bodies unreadable. The codebase uses `->{}` for one-liners and `lambda do...end` for multi-line — no other form.

Examples:

```ruby
# 1 line
command :info, description: 'Show node info',
  action: ->(**){Result::SingleObject.new(@api_node.read('info'))}

command :show, description: 'Show a package',
  arguments: [{name: :package_id, type: :identifier}],
  action: ->(package_id:, **){Result::SingleObject.new(@api.read("packages/#{package_id}"))}

# 2–3 lines: parentheses are mandatory
command(
  :flush, description: 'Delete all cached OAuth tokens',
  action: lambda do |**|
    require 'aspera/plugins/node/api'
    Result::ValueList.new(OAuth::Factory.instance.flush_tokens, name: 'file')
  end
)

# 4 lines or more: implicit named method
commands_under :package do
  command :receive, description: 'Receive a package'
end

def action_package_receive(**)
  # many lines of logic...
end
```

All forms receive the `ctx` hash as keyword arguments and behave identically at runtime.

**Notable design decisions**:

| Decision | Rationale |
| --- | --- |
| Flat registry keyed by full path `Array<Symbol>` | Avoids recursive data structures; path lookup is O(1) |
| `arguments:` on intermediate nodes | Parent instance ids are declared statically, so help shows them and dispatch resolves them before child selection |
| `setup:` runs on the current node before dispatching | Derived context (entity paths, sub-tree specific API or scope, e.g. `aoc automation`, `preview scan`) computed once for the whole sub-tree; no virtual nodes needed |
| Main plugin API built by a lazy memoized accessor (e.g. `aoc_api`, `api_v5`, `api_node`), not in `initialize` nor by a `setup:` on each root command | Built on first use only: `--help` and `config commands` never need the URL or credentials; commands without authentication (e.g. `faspex5 health`) just do not call it |
| `condition:` commands visible in help but excluded at runtime | Static documentation is complete; runtime filtering via a method |
| `crud_commands` generates one leaf per verb | CRUD declarations stay DRY while each verb remains a real, introspectable `Command`; `api:` is resolved at runtime so the API object can be created lazily |
| `mount:` instead of re-declaring another plugin's commands | The target sub-tree is declared once: dispatch, `--help`, completion and `config commands` see it entirely, and changes in the target need no change in the hosts |
| `transfer_paths: :send\|:receive` | The `--sources` mechanism in `TransferAgent` cannot be expressed as static arguments |
| `define_action_method` for homogeneous command groups | Avoids repetitive action definitions for commands sharing the same body (e.g. `ADMIN_OBJECTS` in `aoc/commands.rb`, `RESOURCE_CONFIG` in `faspex5/commands.rb`) |

#### Entity identifier placement

**Convention**: The CLI uses two distinct argument-order patterns depending on the depth of the command tree:

| Pattern | Argument order | When to use |
| --- | --- | --- |
| **Leaf CRUD** | `<entity> <verb> <id>` | The id identifies the *target* of a terminal verb (`show`, `delete`, `modify`). The id comes **after** the verb. |
| **Intermediate selector** | `<entity> <sub-tree> <id> <verb>` | The id selects a *parent instance* whose children will be further dispatched. The id comes **before** the sub-tree verb. |

The second pattern is declared with an `:identifier` argument **on the intermediate node** — never read inside the leaf actions. If children need derived values (entity path, API object), add a `setup:` on the same node; it runs after the argument is resolved.

**Wrong** — identifier for an intermediate node read in the leaf action (too late):

```ruby
# BAD: forces the user to write: workspace dropbox list <id>
# but the convention requires:  workspace dropbox <id> list
def action_admin_workspace_dropbox_list(**)
  ws_id = options.instance_identifier   # ← consumed AFTER command selection
  ...
end
```

**Correct** — identifier declared on the intermediate node, derived context from `setup:` (from `faspex5/commands.rb`):

```ruby
commands_under %i[admin nodes] do
  command :shared_folders, description: 'Manage shared folders',
    arguments: [{name: :node_id, type: :identifier, lookup: :lookup_node_id}],
    setup: :setup_admin_nodes_shared_folders
end

commands_under %i[admin nodes shared_folders] do
  crud_commands entity: :sf_entity, api: :@api_v5, name: 'shared folder',
    lookup: :lookup_sf_id, items_key: 'shared_folders'
end

# node_id: already in ctx from arguments: on :shared_folders
def setup_admin_nodes_shared_folders(node_id:, **)
  {sf_entity: "nodes/#{node_id}/shared_folders"}
end
```

**Quick test**: if the id selects *which* sub-tree to enter (further commands follow), it belongs in the intermediate node's `arguments:`. If the id identifies the *object* of the terminal operation (nothing follows), it belongs in the leaf's `arguments:`.

**Examples in the codebase**:

| Node | Argument | Setup → injects into ctx |
| --- | --- | --- |
| `aoc admin workspace dropbox` | `workspace_id` | [`setup_admin_workspace_dropbox`](../lib/aspera/plugins/aoc/commands.rb) → `ws_res_id:` |
| `aoc admin workspace shared_folder` | `workspace_id` | [`setup_admin_workspace_shared_folder`](../lib/aspera/plugins/aoc/commands.rb) → `ws_res_id:`, `shared_folders:` |
| `faspex5 admin nodes shared_folders` | `node_id` | [`setup_admin_nodes_shared_folders`](../lib/aspera/plugins/faspex5/commands.rb) → `sf_entity:` |
| `faspex5 admin nodes shared_folders user` | `sf_id` | [`setup_admin_nodes_shared_folders_user`](../lib/aspera/plugins/faspex5/commands.rb) → `user_path:` |
| `node access_keys do` | `access_key_id` | [`setup_access_key_do`](../lib/aspera/plugins/node/commands.rb) → `do_root_file_id:` |
| `node access_keys do <id> permission` | `path` | [`setup_access_key_do_permission`](../lib/aspera/plugins/node/commands.rb) → `apifid:` |
| `aoc packages shared_inboxes short_link` | `link_type`, `dropbox_id` | [`setup_packages_short_link`](../lib/aspera/plugins/aoc/commands/short_links.rb) → `shared_data:`, … |

---

#### Mounting another plugin's commands

Several plugins expose commands of another plugin, typically `Node` (COS bucket, AoC files, ATS access key, Shares files).
The `mount:` attribute of a command node exposes the children of a node of another plugin class, instead of re-declaring them:

```ruby
command :node, description: 'Execute COS node commands',
  mount: {plugin: Node::Commands, instance: :cos_node_plugin, only: Node::Commands::COMMANDS_COS}

def cos_node_plugin(**)
  Node::Commands.new(context: context, api: Api.new(...))
end
```

| Key | Meaning |
| --- | --- |
| `plugin` | Target plugin class |
| `at` | Path in the target registry whose children are mounted (default `[]`: root) |
| `instance` | Host method called with `**ctx` (after the node's own `arguments:` and `setup:`), returning the target instance, or `[instance, seed_ctx]` |
| `only` / `except` | Filter the mounted children |
| `arguments` | Arguments read by the host right after the mounted command, before the target's own arguments, and passed to `instance` in `ctx` (mandatory only) |

Semantics:

- **Registry**: `Command::Registry#[]`, `children_of`, `leaf_paths` follow mounts, with paths in the host namespace. Host children declared under the mount node are merged with the mounted ones and take precedence on an id conflict.
- **Dispatch**: when a mounted child is selected, `dispatch_mount` resolves the mount `arguments`, calls `instance`, then `target.dispatch_from_registry(at + [command], seed_ctx)`. Arguments and setups **below** the mount point run normally in the target; those of `at` and its ancestors do not run: `seed_ctx` provides what they would have put in `ctx` (e.g. `do_root_file_id:` for `at: %i[access_keys do]`).
- **Arguments**: `Command::Registry#arguments_at(path)` returns the mount `arguments` followed by the node's own, e.g. `aoc packages ls <package_id> <path>`: `--help` and `config commands` use it.
- **Help**: with `--help`, the host keeps walking its mount-aware registry: the target is never instantiated (no API connection), and `condition:` of mounted commands is not evaluated.
- **Validation**: `validate!` checks that `instance` exists, that `at` and the `only`/`except` ids exist in the target, that the mount node has no `action:`, and that mount `arguments` are mandatory.

Mount points:

| Host | Target |
| --- | --- |
| `cos node` | `Node` root, `only: COMMANDS_COS` |
| `shares files` | `Node` root, `only: COMMANDS_SHARES` |
| `ats access_key node <id>` | `Node` `access_keys do` |
| `aoc files`, `aoc admin node do <id>`, `aoc admin workspace shared_folder <id> node <id>` | `Node` `access_keys do` (plus the AoC-specific `transfer`, and `short_link` for `files`) |
| `aoc packages` | `Node` `access_keys do`, `only: NODE4_READ_ACTIONS`, `arguments: <package_id>` |
| `aoc admin ats` | `Ats` root |
| `node access_keys do <id> v3` | `Node` root (a mount on itself: `leaf_paths` does not expand a cycle twice) |

`mount:` is the only cross-plugin delegation mechanism of the DSL.

#### Legitimate residual imperative reads

Commands, dispatch and arguments are declarative: plugins declare them with the Command DSL, and the plugin-level imperative reads of the next command word or of an argument have been eliminated. Option values are still read imperatively: plugin code calls `options.get_option` (and `get_option` of the plugin) where it needs the value of an option, and these calls are not covered by this section. The remaining occurrences of imperative dispatch and argument reads are infrastructure and are intentional:

| File | Location | Role |
| --- | --- | --- |
| [`parser.rb`](../lib/aspera/cli/parser.rb) | `get_next_command` | Infrastructure — defines `get_next_command` |
| [`dispatcher.rb`](../lib/aspera/cli/command/dispatcher.rb) | `dispatch_child` | Infrastructure — the DSL dispatcher itself calls `get_next_command` |
| [`runner.rb`](../lib/aspera/cli/runner.rb) | `run_with_result` | Top-level plugin selector (`case command_sym`), not a per-plugin dispatch |
| [`dispatcher.rb`](../lib/aspera/cli/command/dispatcher.rb) | `dispatch_from_registry`, `execute_leaf`, `resolve_argument` | Infrastructure — resolution of declared `arguments:` |
| [`transfer_agent.rb`](../lib/aspera/plugins/xfer/transfer_agent.rb) | `ts_source_paths` | Infrastructure — source file list of `transfer_paths:` commands (depends on `--sources`) |
| [`preset_actions.rb`](../lib/aspera/cli/preset_actions.rb) | `action_preset_ask` | `options.get_interactive(option_name)`: option names are only known at runtime, cannot be declared as interactive arguments |
| [`preset_actions.rb`](../lib/aspera/cli/preset_actions.rb) | `action_preset_set` | `param_value`: read only after the forms with a `Hash`, which have no other argument |

No `commands.rb` of a bundle uses `get_next_command`, `get_next_argument` or `instance_identifier`.

#### Transfer Agent Abstraction

**File**: [`lib/aspera/plugins/xfer/transfer_agent.rb`](../lib/aspera/plugins/xfer/transfer_agent.rb) (service `transfer` of bundle `xfer`)

The Transfer Agent provides a unified interface for initiating transfers across different FASP clients:

**Responsibilities**:

- Abstract transfer initiation across multiple agent types
- Manage transfer specifications (transfer_spec)
- Handle file list sources (`@args`, `@ts`, arrays)
- Coordinate transfer progress monitoring ([`transfer_progress.rb`](../lib/aspera/cli/transfer_progress.rb))
- Send transfer completion notifications
- Track asynchronous transfers: jobs are persisted by `job_id` in [`async_transfer_store.rb`](../lib/aspera/plugins/xfer/async_transfer_store.rb) and can be re-queried later

**Steps of `TransferAgent#start`**, in this order, which is a security property (a refused transfer spec does not reach the agent):

1. `spec_of_server`: copy of the transfer spec of the command, restricted to the parameters that a server can set (`Transfer::Spec.restrict_to_peer`)
2. `spec_of_user`: copy of option `ts`, with the destination (by kind of server) and the paths of this transfer
3. Both are merged in a new transfer spec, the only one that is changed afterwards, also by the agent: neither option `ts` (`user_transfer_spec`), nor the argument of the command is changed, so several transfers started with the same service (e.g. reception of packages) are independent.
   A command that changes the destination of each transfer sets `user_transfer_spec['destination_root']` before each `start`.
4. `check_credentials`: hosts that receive the credentials, then the agent is created (not in a dry run) and its URL is checked
5. `check_local_files`: files read or written, for an agent that works on the local system (in a dry run, the agent is created here for a download only)
6. `Transfer::Spec.normalize`, password of a protected content, secrets declared to `Secret::Hider`
7. Dry run: the final transfer spec is the result
8. `TransferCredentials.check_egress`, then `start_transfer` of the agent, and either `wait_for_completion` and notification, or `AsyncTransferStore#add`

**Agent Base Class** ([`lib/aspera/agent/base.rb`](../lib/aspera/agent/base.rb)):

```ruby
class Base
  # Optional: re-query a previously started transfer by id (desktop, node, connect, transferd, ...)
  def self.transfer_status(transfer_id, agent_params)
  # Optional: stop a previously started transfer by id (transferd)
  def self.transfer_cancel(transfer_id, agent_params)

  # Base options, the same for every agent
  def initialize(progress:, progress_default:, config_dir:, check_ignore_cb:, trusted_certs:, preset_lookup:, url_provider:)

  # Not defined in Base, each subclass must implement:
  #   start_transfer(transfer_spec, token_regenerator: nil)  start a transfer asynchronously
  #   wait_for_transfers_completion                          wait and return per-session statuses (`:success` or exception), or raise

  # Wait for completion; returns Transfer::Result::Success or Transfer::Result::Error (public API)
  def wait_for_completion

  # Job id of the last submitted transfer (in-process agents)
  def last_job_id

  # Async contract: id for transfer_status, runtime connection details, transfers in this process
  def transfer_id
  def async_params
  def in_process?

  # Optional: release resources
  def shutdown
end
```

**Agent library contract**: agents are used without the CLI (e.g. by Orchestrator add-ons), so they never require `cli/` and receive no CLI object.

- Base options: `TransferAgent#agent_instance` gives the same base options to every agent, after the agent parameters of option `transfer`; each agent uses those it needs. They are plain values and callable objects (duck-typed, e.g. Proc), all optional:

  | Base option | Type | Used by |
  | --- | --- | --- |
  | `progress` | object with `event(type, session_id:, info:)` | all |
  | `progress_default` | Boolean: `progress` is a default choice (option `progress_bar` not set) | `direct` and `sync`: drops `progress` when not `quiet` (native `ascp` progress bar) |
  | `config_dir` | String | `direct`: folder of the file of management commands `send_<PID>` (not read without it), `transferd`: files of a daemon left running |
  | `check_ignore_cb` | callable `(host, port)` → Boolean: certificate not checked | `direct` (WSS) |
  | `trusted_certs` | Array of String: files of trusted certificates (parameter `trusted_certs` of option `transfer` overrides it) | `direct` (WSS) |
  | `preset_lookup` | callable `(plugin)` → Hash: values of the default preset of the plugin | `node`, when `url` is not given |
  | `url_provider` | callable → String: URL given by the web application (`TransferAgent#httpgw_url_cb=`) | `httpgw`, when `url` is not given |

- Injection points of `TransferAgent` for plugins:
  - `agent_instance=`: the agent to use, instead of the one of option `transfer` (`aoc`: agent `node` for a transfer between two nodes)
  - `httpgw_url_cb=`: Proc that gives the URL of the HTTP Gateway, base option `url_provider` (`aoc`, `faspex5`)

- Async: `TransferAgent#start` with parameter `asynchronous` stores, with `AsyncTransferStore#add`, `transfer_id` and the agent parameters merged with `async_params` (`application_id` of `desktop`, `app_id` of `connect`, `url` of the daemon of `transferd`). Class methods `transfer_status(transfer_id, agent_params)` and `transfer_cancel` take them back. Parameters and results are JSON-compatible Hashes with String keys, except `'_agent_ref'`: for an agent with `in_process?` (`direct`, `httpgw`: `transfer_id` is the job id), the live agent is added to `agent_params` while the same process runs (never stored on disk). `AsyncTransferStore` releases it when a final status is saved, when the job is deleted, or at the start of the next job if the job ended.

Transfer outcomes are typed ([`transfer/result.rb`](../lib/aspera/transfer/result.rb)): `Transfer::Result::Success`, `Transfer::Result::Error`, `Transfer::Result::Async`.

**Supported Agents** ([`lib/aspera/agent/`](../lib/aspera/agent/), created by `Agent::Factory`):

- **Direct**: Direct `ascp` execution (default)
- **Connect**: Aspera Connect browser plugin
- **Node**: Node API-based transfers
- **Desktop**: Aspera Desktop Client, which runs the Transfer SDK underneath
- **Transfer Daemon (trSDK)**: gRPC-based transfer service ([`transferd/agent.rb`](../lib/aspera/plugins/transferd/agent.rb))
- **HTTPGW**: HTTP Gateway, transfers over HTTPS and WebSocket ([`httpgw/agent.rb`](../lib/aspera/plugins/httpgw/agent.rb))

### API Communication Layer

#### REST Client

**Folder**: [`lib/aspera/rest/`](../lib/aspera/rest/) (all loaded by [`lib/aspera/rest.rb`](../lib/aspera/rest.rb))

| File | Content |
|---|---|
| [`client.rb`](../lib/aspera/rest/client.rb) | `Rest::Client`: the HTTP client |
| [`parameters.rb`](../lib/aspera/rest/parameters.rb) | `Rest::Parameters`: global settings (singleton) |
| [`pacer.rb`](../lib/aspera/rest/pacer.rb) | `Rest::Pacer`: minimum time between the requests to a host, shared by the clients with a pace (`Rest::Client.new(pace:)`, singleton) |
| [`util.rb`](../lib/aspera/rest/util.rb) | `Rest.build_uri`, `Rest.php_style`, `Rest.query_to_h`, `Rest.parse_header`, `Rest.basic_authorization`, `Rest.start_http_session`, … |
| [`call_error.rb`](../lib/aspera/rest/call_error.rb) | `Rest::CallError`: raised on HTTP call errors |
| [`expect_continue.rb`](../lib/aspera/rest/expect_continue.rb) | `Rest::ExpectContinue`: a request with header `Expect: 100-continue`, given by the caller, waits for the answer of the server before it sends its body, e.g. a large file |
| [`error_analyzer.rb`](../lib/aspera/rest/error_analyzer.rb) | `Rest::ErrorAnalyzer`: finds the error of a response, the first handler that finds one gives it (singleton); message: the error, its details, then for a code other than 2XX an excerpt of the body if no handler recognizes it, and the method, URL and HTTP status; `Rest::CallError` has its message, `error_code` and `details` |
| [`aspera_errors.rb`](../lib/aspera/rest/aspera_errors.rb) | Generic error handlers for the shapes of error answers (JSON paths), registered on require, most specific first; the handlers of a product API are registered by its bundle (`ErrorAnalyzer#add_handler`: node, orchestrator, JSON-RPC), and named by the clients of this API (`Rest::Client.new(errors:)`), tried first |
| [`list.rb`](../lib/aspera/rest/list.rb) | `Rest::List`: `read_pages` reads all pages of a list (`max`, `pmax`, spinner), and lookup of an entity. `Rest::List::LimitOffset`: paging of an API client with `limit` and `offset` |
| [`paging.rb`](../lib/aspera/rest/paging.rb) | `Rest::Paging`: paging protocols given to `read_pages`: `Page` (page number), `Offset`, `Token` (token of the next page in the answer). An API client declares its own with parameter `paging` (or method `paging`): `Client#read_list`, used by `Base#entity_list`, then reads all pages |
| [`open_api.rb`](../lib/aspera/rest/open_api.rb) | `Rest::OpenApi`, not loaded by `rest.rb`, for the applications that embed the library (e.g. plugins of Orchestrator): `Document` (operations of an OpenAPI document 3.x), `Request` (request of an operation, from the values of its parameters), `Job` (state of a work that the API executes) |

`Rest::Client` is a custom HTTP client implementation providing:

- **HTTP Methods**: GET, POST, PUT, PATCH, DELETE, CANCEL
- **Authentication**: Basic, Bearer token, OAuth 2.0
- **Content Types**: JSON, form-encoded, multipart
- **Error Handling**: Automatic retry logic (network errors, HTTP 503 and 429, with the delay of `Retry-After`), error analysis
- **Pace**: optional minimum time between the requests to a host (`pace:`)
- **Progress Tracking**: File upload/download progress
- **Session Management**: Connection pooling, SSL/TLS configuration, proxy auto-config ([`proxy_auto_config.rb`](../lib/aspera/proxy_auto_config.rb))

Global HTTP settings are held in the `Rest::Parameters` singleton. The CLI HTTP/S and TLS options (`tls`, `http` with its key `proxy`, …) are declared and applied by [`Cli::Http`](../lib/aspera/cli/http.rb) (`Context#http_config`). Paginated listing is handled by `Rest::List.read_pages`, for all products.

#### Product API Clients

**Directory**: `api.rb` of each bundle in [`lib/aspera/plugins/`](../lib/aspera/plugins/)

**Node API Client** ([`api.rb`](../lib/aspera/plugins/node/api.rb)):

- **Access Key Management**: Gen4 access key support
- **Bearer Token Generation**: token of an access key, in the format of the Node API (not a JWT): JSON payload (user, scope, expiration) signed with the RSA private key (SHA-512), compressed (zlib), in Base64
- **File Operations**: Browse, upload, download, delete
- **Permission Management**: Fine-grained access control
- **Transfer Spec Generation**: Automatic transfer parameter creation
- **Cache control**: optional request header to bypass the server-side (Redis) cache

#### API Schemas

**Directory**: [`lib/aspera/schema/`](../lib/aspera/schema/)

`Schema::Registry`: schemas by key. Those of the framework are in `LOCATIONS` (`opts`: `cli/options.schema.yaml`, `manifest`); the domain library adds its own when the file that reads them is loaded (`Registry.register`: transfer spec, sync, `async` database tables, `ascp` logs), with options of `Documentation` for the whole schema (`doc_options`, e.g. the agents of the parameters of the transfer spec); the bundles add theirs with their manifest (OpenAPI definitions of the product APIs, options of the plugins). A `$ref` to a node of another schema of the registry, `<key>:#/<path>` (e.g. `opts:#/components/schemas/WebServerOptions`), is replaced by a copy of the node when the document is read. The schemas are used to:

- document request bodies of `create` / `modify` (`body_component:` in `crud_commands`)
- document `--query` parameters (`query_schema:`, shown with `--query=help`)

`Schema::Validator` validates values of options and arguments against their `schema:` (gem `json_schemer`), only for schemas owned by ascli (`Registry::OWNED`, the schemas added by the domain library, and those of bundles with `owned: true`): vendor API schemas are validated by the API. Option values are partial (merged from presets and command line): `required` is not enforced, and a `oneOf` whose `discriminator` property is absent is not checked. A `null` value of an option is a removed key. The value of an option is checked when it is set from any source except `code` (the program itself, e.g. `--out.img` sets option `image` with a value already checked as part of `out`): a declared default is checked. The consumer of an option whose schema has `required` properties gets it with `get_option(..., complete: true)`: the value is then checked with them.

The schema is the single description of the keys and types of a structured value: the code that uses the value does not check them again (only what a schema cannot express, e.g. a duration in text, a JMESPath expression, a combination of options). Each object of a schema that validates values states `additionalProperties`: `false` for a closed set of keys, `true` (with a comment that tells why) when other keys are accepted on purpose, e.g. given to a library or an API (`spec/schema_additional_properties_spec.rb`). A base extended with `allOf` (e.g. `WebServerOptions`) is open, the object that extends it closes the whole value. The selector of variants of option `transfer` (`TransferAgentOptions`) declares the keys common to all agents (`agent`, `asynchronous`) and refuses other keys with `unevaluatedProperties: false`: the keys of the selected variant are evaluated by it, so the variants do not state `additionalProperties`. When an object has another error (no valid selector, or an error in the variant), no key of the variant is evaluated: `Validator` drops the errors of `unevaluatedProperties` of the object.

#### OAuth Implementation

**Directory**: [`lib/aspera/oauth/`](../lib/aspera/oauth/)

Modular OAuth 2.0 support, instantiated through `OAuth::Factory` (which also caches tokens):

- **Generic OAuth** ([`generic.rb`](../lib/aspera/oauth/client/generic.rb)): Standard OAuth 2.0 flows
- **JWT** ([`jwt.rb`](../lib/aspera/oauth/client/jwt.rb)): JSON Web Token authentication
- **Web** ([`web.rb`](../lib/aspera/oauth/client/web.rb)): Browser-based OAuth flows; the local callback server lives in [`lib/aspera/web_auth/`](../lib/aspera/web_auth/)
- **URL JSON** ([`url_json.rb`](../lib/aspera/oauth/client/url_json.rb)): Token from URL
- **Boot** ([`boot.rb`](../lib/aspera/oauth/client/boot.rb))

A token is cached for: the base URL of the server, the name of the creator, the `cache_ids` of the creator and of its caller (e.g. the user), the client and the scope.
Its cache id (`Factory.cache_id`), also the name of its file in the persistency folder, is a digest of all these values, without loss: two different tokens do not share an id, and its size is fixed.
The same values are saved with the token (field `cached_for`), and displayed by `config tokens list`: a secret in `cache_ids` (API key, token of a public link) is given as a digest (`Base.id_digest`), never as is.
A password is never part of it, not even as a digest: the user name identifies the token.

The renewal of a token (`Base#token`, `Base#renew_token`) is done by one thread or process at a time (`synchronize` of the cache; a lock file for a cache in files), and a token already renewed by another one is used: a refresh token can often be used only once.
A refresh token stays in the cache until it is replaced, or refused by the server: not deleted for a temporary error (e.g. HTTP 503, server not reachable), and kept if the server does not give a new one (RFC 6749 §6).

### FASP Transfer Layer

#### ASCP Installation Manager

**File**: [`lib/aspera/ascp/installation.rb`](../lib/aspera/ascp/installation.rb)

Singleton class managing `ascp` binary location and SDK resources:

- **Product Detection**: Automatically finds installed Aspera products ([`lib/aspera/products/`](../lib/aspera/products/))
- **SDK Installation**: Downloads and installs Transfer SDK
- **Path Resolution**: Locates `ascp` executable and supporting files
- **SSH Key Management**: Handles client SSH keys for authentication

Supported product detection:

- Aspera Desktop Client
- Aspera Connect
- Aspera Transfer SDK (`transferd`)
- Aspera HSTS/ATS installations

#### Processes with a management port

**File**: [`lib/aspera/ascp/managed_process.rb`](../lib/aspera/ascp/managed_process.rb)

`Ascp::ManagedProcess` runs `ascp` or `async` (an `ExecSpec`) with its management port: it gives the events to a block, sends commands, waits for the end of the program, and raises `Transfer::Error`.
It is used by the agent `direct` (which adds resume, multi-session and renewal of the token) and by `Sync::Operations`. Both also use:

- [`progress_events.rb`](../lib/aspera/ascp/progress_events.rb): `Ascp::ProgressEvents` converts the events of the management port to progress events
- [`command_file.rb`](../lib/aspera/ascp/command_file.rb): `Ascp::CommandFile` reads the command written by the user in file `send_<PID>`

#### Transfer Specification

**File**: [`lib/aspera/transfer/spec.rb`](../lib/aspera/transfer/spec.rb) (schema: [`spec.schema.yaml`](../lib/aspera/transfer/spec.schema.yaml))

Transfer specifications define all parameters for a FASP transfer:

- Source and destination paths
- Transfer direction (upload/download)
- Rate control (target rate, min rate, policy)
- Encryption settings
- Resume policies
- Authentication credentials
- Protocol options (UDP/TCP ports, SSH options)

#### Async Sync

**Directory**: [`lib/aspera/sync/`](../lib/aspera/sync/) — `async` (Aspera Sync) arguments, configuration schemas and database access, used by `SyncActions`.

`Sync::Operations.start` runs `async` with `Ascp::ManagedProcess` (`conf` format), without transfer agent. Its `agent_options` have the names of the parameters of the agent `direct`: those that have no effect on `async` are ignored, an unknown one is refused.

### Remote Systems Layer

The CLI communicates with various IBM Aspera components:

#### Web Applications (HTTPS)

- **Aspera on Cloud (AoC)**: Cloud-based file sharing and collaboration
- **Aspera Transfer Service (ATS)**: Managed transfer service
- **Faspex 5**: Secure package exchange
- **Shares**: File sharing and synchronization
- **Console**: Central management console
- **Orchestrator**: Workflow automation
- **faspio Gateway**: FASP acceleration of TCP traffic
- **Aspera License Entitlement Engine (ALEE)**: Entitlement and metering
- **HTTP Gateway**: Transfers over HTTPS and WebSocket, the gateway transfers with FASP to the transfer server (agent `httpgw`)

Communication via:

- REST APIs over HTTPS
- OAuth 2.0 authentication
- JSON request/response payloads

#### Transfer Servers (FASP Protocol)

- **IBM Cloud Object Storage (COS)**: S3-compatible object storage with FASP
- **Aspera Transfer Server (ATS)**: Dedicated transfer endpoints
- **HSTS Node**: High-Speed Transfer Server with Node API

Communication via:

- FASP protocol (TCP/UDP) for data transfer
- Node API (HTTPS) for control operations, and transfers started on the server (agent `node`)
- SSH for authentication and session management (and `ascmd` file operations on HSTS, plugin `server`)

#### Third-Party Integrations

- **gRPC**: Transfer Daemon communication
- **JSON-RPC**: Desktop client communication ([`lib/aspera/json_rpc/`](../lib/aspera/json_rpc/))
- **MCP**: Model Context Protocol for AI assistant integration
- **External Tools**: Integration with system utilities (e.g. ffmpeg, ImageMagick, LibreOffice for previews). See "Files that are not trusted" for the files given to those of plugin `preview`.

#### Files that are not trusted

Plugin `preview` converts files that anybody can upload. No tool chooses how to read them:

- `Preview::ImageFormats`: formats of ImageMagick, found in the content. The format is always given explicitly, with a security policy of the plugin (`magick/policy.xml`, same list of formats): only formats that read no other file. Used by the generator and by the server (`ImageConverter`).
- `Preview::VectorFormats`: formats that are like programs (SVG, PostScript, EPS). `VectorConverter` converts them to PNG in `Preview::Sandbox`, for the generator only; the PNG is not trusted, and is converted as another image.
- `Preview::Sandbox`: runs one program on the files of one folder, isolated by the operating system (`bwrap` on Linux, `sandbox-exec` on macOS): no network, no other local file than those of the installed programs, limits. It is checked once per process (`available?`): when it does not work, nothing is executed, there is neither fallback nor option. It does not depend on the formats: other tools (e.g. LibreOffice, `ffmpeg`, `pdftoppm`) can be executed with it.

## Data Flow

### Typical Command Execution Flow

1. **Command Parsing**:

   ```text
   User Input &rarr; bin/ascli &rarr; Runner &rarr; Parser (options + positional args)
   ```

2. **Plugin Selection**:

   ```text
   Command &rarr; Plugin Factory &rarr; Specific Plugin (e.g., aoc, faspex5)
   ```

3. **Command Dispatch**:

   ```text
   Plugin#execute_action &rarr; dispatch_from_registry &rarr; action (method or Proc)
   ```

4. **API Communication**:

   ```text
   Action &rarr; REST Client &rarr; Remote API &rarr; JSON Response
   ```

5. **Transfer Initiation**:

   ```text
   Action &rarr; Transfer Agent &rarr; Agent Selection &rarr; ascp/trSDK/Connect/...
   ```

6. **Transfer Execution**:

   ```text
   Transfer Agent &rarr; FASP Protocol &rarr; Remote Server &rarr; Progress Updates
   ```

7. **Result Formatting**:

   ```text
   Result object &rarr; Formatter &rarr; Output (table/json/yaml/csv/...)
   ```

## Key Design Patterns

### Plugin Architecture

Each Aspera product is implemented as a plugin inheriting from `Plugins::Base`:

- Consistent command structure across products
- Standard CRUD operations
- Extensible for product-specific features

### Factory Pattern

Used for creating instances based on configuration:

- **Agent Factory**: Selects appropriate transfer agent
- **OAuth Factory**: Creates authentication handlers
- **Plugin Factory**: Instantiates product plugins
- **Secret Store Factory**: Selects the secret storage backend

### Singleton Pattern

Used for global configuration and state (`include Singleton`; `grep -rl 'include Singleton' lib` lists them all):

- **Installation** (`Ascp::Installation`), **Ascp::DataRepository**: ASCP binary location and data
- **Rest::Parameters**, **Rest::Pacer**, **Rest::ErrorAnalyzer**: HTTP client settings, pacing, error handlers of product APIs
- **Log**, **Environment**, **TempFileManager**: logging, local system, temporary files
- **Secret::Hider**: hiding of secrets in logs and output
- **Cli::Security**, **Cli::ExtendedValue**: security level, extended values
- **BundleRegistry**, **Cli::Plugins::Factory**, **Agent::Factory**, **OAuth::Factory**: bundles, plugins, transfer agents, OAuth tokens
- **Schema::Registry**, **Schema::Validator**: schemas of options and of API objects
- **Products::Connect**, **Plugins::Preview::FileTypes**: product and file type data

### Strategy Pattern

Transfer agents implement a common interface with different strategies:

- Direct execution via `ascp`
- Browser-based via Connect
- API-based via Node
- Gateway-based via HTTPGW

### Command DSL Pattern

Each plugin declares its command tree at class level (see [Command DSL](#command-dsl)); the base class dispatcher (`dispatch_from_registry`) traverses the registry and calls the appropriate action on the plugin instance.

### Mixin / Module Pattern

Large classes are decomposed into focused mixins included by the host class:

- `Config` plugin includes `PresetActions`, `VaultActions`, `PluginActions` (which includes `MarketActions`), `CatalogActions`, `CompletionActions`; the commands of a module are declared by a class method of its `ClassMethods` (e.g. `vault_commands`), called in the body of `Config` where they appear in the help; bundle `xfer` mounts `SyncActions`, `AscpLogsActions`, `AscpActions`, `TransferActions` on it
- Each mixin owns a single responsibility and depends on `options`, `context`, and other accessors provided by the host
- A mixin that declares commands adds class-level DSL methods with `extend` in its `included` hook (e.g. `SyncActions::ClassMethods#sync_admin_commands`), called inside `commands_under` like the other DSL methods

## Configuration Management

### Configuration File

**Location**: `~/.aspera/ascli/config.yaml`

Stores:

- Preset configurations for different environments
- Default options and parameters
- Authentication credentials (or references to the vault)
- Transfer agent preferences

### Preset System

Presets allow saving commonly used option combinations ([`preset_manager.rb`](../lib/aspera/cli/preset_manager.rb), [`preset_actions.rb`](../lib/aspera/cli/preset_actions.rb)):

```yaml
presets:
  my_aoc:
    url: https://mycompany.ibmaspera.com
    username: user@example.com
    password: "@vault:aoc_password"
```

- `config preset set` accepts dot-notation keys (deep-merged). The value is converted by `Parser.smart_convert`, as the one of a dotted option: with a hint, the JSON types expected (`Option::Value#key_types`, from the schema of the option; else `Parser.types_by_name`, which keeps the digits of a secret), and never an error: the schema validation reports a value of a wrong type
- Keys starting with `_` (e.g. `_comment`) are ignored
- **Option changes and migrations**: when an option syntax changes and an automatic conversion is possible (e.g. deprecated option format), `PresetManager#validate_config_presets!` inspects the presets, converts them to the new syntax, creates a backup copy of the original file (`<config_file>.pre<VERSION>.bak`), and immediately saves the rewritten configuration file to disk.

### Secret Management

**Directory**: [`lib/aspera/secret/`](../lib/aspera/secret/), module `Secret`: hiding of secrets in output (`Hider`), strength of secrets (`Strength`), stores of secrets (`Store`), secret references (`Reference`, `Resolver`).

**Stores** ([`secret/store/`](../lib/aspera/secret/store/)): subclasses of `Secret::Store::Base`, created by `Secret::Store::Factory.create` from parameters: `type`, and the keyword arguments of `new` of the class of type (`PARAMETERS`, converted by `arguments`). Each store is used in two ways: management by label (`get`, `set`, `delete`, `all`), and read by reference (`check_reference`, `read_reference`: by default, the path is the label and the field is `password`).

- **file**: `EncryptedHash`, `file` and `password`; the file is read when used, and again when it, or the file of the password, is modified
- **system**: `MacosSystem`, macOS Keychain
- **secret_service**: `SecretService`, Linux Secret Service (GNOME Keyring, KWallet...), with `secret-tool`; the password is sent on stdin
- **credential_manager**: `CredentialManager`, Windows Credential Manager: generic credentials `<name>:<label>`, password in UTF-16 (like `cmdkey`), `url` in an attribute; the Win32 functions of `advapi32.dll` are called by `CredentialApi`, with `fiddle` (default gem before Ruby 4.0, then bundled gem)
- **vault**: `HashicorpVault`, authentication by `token` or `approle`, own `Vault::Client`; labels in mount `secret`, references in any KV v2 mount (version), limited by `allowed_prefixes`; `error_reason` gives the reason of errors of gem `vault`; redirects are followed on the same server only, and the token of the user (`VAULT_TOKEN`, `~/.vault-token`) is never used
- **1password**: `OnePasswordApi` or `OnePasswordCli`, selected by `source`
- **keeper**: `Keeper`, Keeper Secrets Manager, with optional gem `keeper_secrets_manager`: `config` of the client device, `folder_uid` to create records
- **aws**: `Aws`, AWS Secrets Manager, read only, with optional gem `aws-sdk-secretsmanager` and its credential chain; the path is the name or ARN, names with `/` are listed as folders
- **azure**: `Azure`, Azure Key Vault with its REST API, read only; `auth`: `client_credentials`, `managed_identity` or `cli` (`az`); token kept in memory until shortly before its expiry, sent only to the server of `url`; login server and scope from the domain of `url`
- **cyberark**: `CyberarkCcp` or `CyberarkConjur`, selected by `source`, read only; common part `CyberarkBase`, with its own HTTP requests, whose bodies are not in logs
- **keepass**: `Keepass`, KeePass database (`.kdbx`), read only, with `keepassxc-cli`: the whole database is read with command `export` (XML) when used, and again when a file is modified, so labels are never arguments of the tool; the password is sent on stdin; the output is not logged
- **command**: `Command`, tool of another vault: `get` (program and arguments, `{path}`, `{field}`), `format` of its output, `timeout`; read only. Executed without shell, in its own process group; values that would be an option of the tool, control characters, and, for a batch file on Windows, characters interpreted by `cmd.exe` are refused. The security level is not checked by the library: an application that takes its configuration from others shall refuse this type
- Stores that read secrets with `Rest::Client` use `QuietClient` (`1password`, `azure`): the bodies of responses are not in logs, as the value of a secret is in a key (`value`) that `Secret::Hider` does not know
- Rules common to several types are written once, and `spec/secret/store/common_rules_spec.rb` checks them for each type concerned:
  - `ReadOnly`: a type that cannot create nor delete secrets: `read_only?` is `true`, and constant `READ_ONLY` is the error. `config preset set` then keeps a secret in the preset, with a warning
  - `TextSecrets`: a type where a secret is a text (`aws`, `azure`, `cyberark` `conjur`): a JSON object has fields, another text is the field `password`. The class only defines `read_secret`, which raises `Unreadable` when only this secret cannot be read (no permission, binary value): `all` then skips it with a warning
  - `Base#server_url`: URL of a server: `https`, or `http` to this computer only
  - `Base#check_path`: no segment that is empty, `.` or `..`, `Base#folder_entries` and `sort_entries`: listing of folders, `Base#readable_fields`: fields that a reference can read, as `String`
- A type that sends requests without `Rest::Client` (`vault`, `aws`) calls `Rest::Parameters#egress_cb` itself: `spec/egress_exits_spec.rb` lists these exits
- A type that executes a program uses `Environment.secure_execute` with `log_output: false`, and `hide_args` for a secret given as argument: neither is in logs
- Types added by the application: `Factory.register_type` (a subclass of `Store::Base` with `PARAMETERS`)

**Secret references** ([`secret/reference.rb`](../lib/aspera/secret/reference.rb), [`secret/resolver.rb`](../lib/aspera/secret/resolver.rb)): library for applications that store a reference instead of a secret (e.g. Orchestrator), and `@vault:` of `ascli`.

- `Secret.parse_reference`: `secret://<store>/<path>[?<options>][#<field>]` into a `Reference`
- `Secret::Resolver`: named stores from a configuration (`Hash`: `cache_ttl`, `stores`): type and names of parameters checked by `new` (`Store::Factory.check`), store created when first used (`Store::Factory.create`), so that a store not used is not an error (e.g. its secret is not available); `store` (by name), `resolve` (value, TTL cache), `metadata` (version, time, no value), `fields` (field names of a secret, no value: `read_fields` of the store), `list` (secrets and folders that references can read, without reading them: `list_folder` of the store, labels by default, folders of a KV v2 mount for `vault`, limited by `allowed_prefixes`), `invalidate`; errors give the reference and the reason, never a value; values are declared to `Secret::Hider`
- Bootstrap secrets of stores (`password` of `file`, `token` and `approle.secret_id` of `vault`): `Secret::Bootstrap`, the value or `@file:<path>` (syntax of extended values, only `@file:`), the file read again when modified; `file` converts `password` in `arguments`, `vault` in its constructor

**Vault of `ascli`** ([`vault_manager.rb`](../lib/aspera/cli/vault_manager.rb), [`vault_actions.rb`](../lib/aspera/cli/vault_actions.rb)): `VaultManager` in `Context#vault`, created by `Bootstrapper`, used by `@vault:`, `config vault` (`VaultActions`) and presets (`PresetActions`):

- One `Secret::Resolver` from option `vault`, created when first used (kept once created, not when absent: the global preset is loaded after the handler is registered): `stores` and `cache_ttl`, and `default`, the name of the default store (none if not set)
  - Deprecated form: the parameters of one store, converted by `VaultManager.convert_option` (`convert:` of the option, applied to each value before merge of sources) to a store named after its type (`file` by default), which is the default store, with a warning
  - Defaults of `ascli` for all stores (`store_parameters`): type `file`: `name` (same as `file`), `vault.bin`, relative path in the configuration folder; types `system` (keychain), `secret_service` and `credential_manager` (group of secrets): name `ascli`; relative `file` and `key_file` of type `keepass` in the configuration folder; type `azure`: the login server of the Azure cloud is declared with `Security#service_url`, else `Security#check_egress` refuses to send it `client_secret` at levels `medium` and `high`
  - Secret of the default store, if not in its parameters (`password` of `file` and `keepass`, `token` of `vault` without `approle`, and of `1password` `api`, `config` of `keeper`, `client_secret` of `azure` `client_credentials`, `api_key` of `cyberark` `conjur`, `key_passphrase` of `cyberark` `ccp` with `cert`): the value of option `vault_password`
- `store`: the default store (`nil` if none)
- `value`: `@vault:<label>.<field>` from the default store, `@vault://<store>/<path>[?<options>][#<field>]` from any store
- `metadata`: `config vault check`, version and time of a reference, without value
- Values `@file:<path>` of options `vault` and `vault_password` are read by `Secret::Bootstrap`, not by `ExtendedValue`: checked as extended value `@file:` (`Security#check_extended_value`, `Security#readable_path`) before the resolver is created
- Stores of `VaultManager::EXECUTE_TYPES` (`command`) execute a program: refused at levels `medium` and `high` before the resolver is created (`Security#check_level`), also when option `vault` comes from the configuration

## Error Handling

### Error Hierarchy

```text
StandardError
├── Aspera::Error (lib/aspera/assert.rb)
│   ├── Aspera::ParameterError
│   ├── Aspera::InternalError
│   ├── Aspera::AssertError
│   ├── Aspera::EntityNotFound (resource not found — lib/aspera/assert.rb)
│   ├── Aspera::EnvironmentError (component of the local system missing — lib/aspera/assert.rb)
│   ├── Aspera::AuthenticationError (credentials refused — lib/aspera/assert.rb)
│   ├── Aspera::BundleRegistry::Unavailable (bundle unavailable — lib/aspera/bundle_registry.rb)
│   ├── Aspera::Secret::Error (secret references and stores — lib/aspera/secret/reference.rb)
│   │   ├── Aspera::Secret::NotFound (no secret, or several, for the label)
│   │   └── Aspera::Secret::AuthenticationError (credentials of the store refused)
│   └── Aspera::Ssh::Error
├── Aspera::Cli::Error (CLI base — lib/aspera/cli/error.rb)
│   ├── BadArgument
│   │   └── UnknownOptions (long options of the command line that no option source can declare)
│   ├── MissingArgument
│   ├── NoSuchElement
│   ├── BadIdentifier
│   ├── PollConditionNotMet (condition of option `poll` not met after the last run)
│   └── SchemaRequest (control flow: `help` given as option or argument value — lib/aspera/cli/error.rb)
├── Aspera::Cli::HelpRequest (control flow: --help reached in dispatch)
├── Aspera::Rest::CallError (HTTP call errors — lib/aspera/rest/call_error.rb)
├── Aspera::Plugins::Server::AsCmd::Error (ascmd errors — lib/aspera/plugins/server/ascmd.rb)
│   ├── NotFound
│   └── AccessDenied
└── Aspera::Transfer::Error (transfer failures — lib/aspera/transfer/error.rb)
```

### Error of a Failed Check

The class of the error depends on who is at fault, not on where the check is (argument of a method or state inside it).
`Aspera.assert*` raise `AssertError` by default, another class is given with `type:`.

| Cause                                                                                                         | Class                                                         | Runner: label, exit code                            |
|---------------------------------------------------------------------------------------------------------------|---------------------------------------------------------------|-----------------------------------------------------|
| Bug of `ascli`: invariant, argument passed by another method of `ascli`, unexpected data from a remote API    | `AssertError` (default), `InternalError`                      | `Other(<class>)`, 1, location and backtrace (debug) |
| Value given by the user, in code of the CLI                                                                   | `Cli::BadArgument`, `Cli::BadIdentifier` (entity not found)   | `Argument`, 2; `Identifier`, 4                      |
| Value given by the user, in code used without the CLI (no reference to `cli/`)                                | `ParameterError`, `EntityNotFound` (none, or several, found)  | `Argument`, 2; `Identifier`, 4                      |
| Configuration file, or resource given by the user (e.g. no certificate at a URL), in code of the CLI          | `Cli::Error`                                                  | `Tool`, 1                                           |
| Credentials refused: login of a server, password of a file                                                    | `AuthenticationError`, `Secret::AuthenticationError`          | `Authentication`, 3                                 |
| Secret reference or store (option `vault`)                                                                    | `Secret::Error`, `Secret::NotFound` (none, or several, found) | `Vault`, 1; `Identifier`, 4                         |
| Component of the local system missing or unsuitable: SDK, tool, font, encoder, graphical environment, systemd | `EnvironmentError`                                            | `Environment`, 1                                    |
| Failure of a remote service or command: neither a bug nor of the user                                         | `Error` (`Aspera::Error` itself), `Ssh::Error`                | `Error`, 1; `SSH`, 1                                |
| Wrong argument from the code of a plugin (`plugin.folder`) to the API of `ascli`, e.g. `Cli::Result`          | `ArgumentError`, `TypeError`                                  | `Other(<class>)`, 1, location in the plugin (debug) |

Only a bug is reported with its location in the code: `AssertError`, `InternalError`, and an error not raised on purpose by the gem, e.g. `NoMethodError`, or `RuntimeError` of a bare `raise '<message>'`.
Any other `Aspera::Error` is reported without location, with the label of its class (`Runner#other_error_info`), after the categories added by bundles (`ExitCode.add_error`).

The resolver of secret references (`Secret::Resolver`) adds the reference to the message of an error of a store, and keeps its class if it is a `Secret::Error` (e.g. `NotFound`), else raises a `Secret::Error`: applications that use the library rescue `Secret::Error`.

Values of options are checked by the option (`allowed:`, `schema:`), e.g. the elements of `Option::Type::STRING_ARRAY` are `String`: no check is needed where they are used.

### Error Analysis

**File**: [`lib/aspera/rest/error_analyzer.rb`](../lib/aspera/rest/error_analyzer.rb)

Analyzes API errors and provides:

- Human-readable error messages
- Suggested remediation steps
- Context-specific guidance

The runner gives each category of error a label and an exit code (`Cli::ExitCode`). An error class of the code used by a bundle (e.g. `Aspera::Transfer::Error` of the domain library) gets its category from the bundle (`ExitCode.add_error`, bundle `xfer`). The hints (`Cli::Hints`) of a product are added by its bundle (`Hints.add`) when its code is loaded.

## Logging and Debugging

### Log Levels

- `trace2`: Finest-grained tracing (most verbose)
- `trace1`: Fine-grained tracing
- `debug`: Detailed debugging information
- `info`: General informational messages
- `warn`: Warning messages
- `error`: Error messages
- `fatal`: Fatal errors
- `unknown`: Unknown severity

### Debug Features

- HTTP request/response logging
- Transfer specification display
- API call tracing
- Progress monitoring
- Secrets are masked in logs ([`secret/hider.rb`](../lib/aspera/secret/hider.rb))

## Testing Architecture

### Test Structure

**Directory**: [`spec/`](../spec/)

- Unit tests, fully self-contained, e.g.:
  - `base_dsl_spec.rb` — `Base` DSL dispatcher
  - `command/registry_spec.rb` — `Command::Registry` validation rules
  - `plugin_registry_spec.rb` — `validate!(plugin_class:)` consistency of every plugin registry (every leaf has an action or a matching `action_*` method, and every action accepts `**`)
  - `parser_spec.rb`, `sync_log_parser_spec.rb`, `option/declarator_spec.rb`, `preset_actions_spec.rb`, `vault_manager_spec.rb`, `runner_spec.rb`, `mcp/tool_spec.rb`, `formatter_spec.rb`, `http_spec.rb`
  - `transfer_result_spec.rb`; in `lib/aspera/plugins/xfer/spec/`: `async_transfer_store_spec.rb`, `transfer_agent_async_spec.rb`, `transfer_agent_options_spec.rb`, `transfer_agent_start_spec.rb`, `transfer_credentials_spec.rb`
  - `secret/store_spec.rb`, `secret/store/*_spec.rb` (one per type), `secret/reference_spec.rb`, `secret/reference_vault_spec.rb` (fake Vault server), `secret/reference_encrypted_file_spec.rb`, `secret/strength_spec.rb`
  - `rest/client_spec.rb`, `rest/session_settings_spec.rb`, `persistency_memory_spec.rb`, `oauth_cache_memory_spec.rb`, `core_ext_spec.rb`, `secret/hider_spec.rb`, `proxy_auto_config_spec.rb`, `schema_reader_spec.rb`, `string_ext_spec.rb`, `uri_reader_spec.rb`, `temp_file_manager_spec.rb`, `assert_spec.rb`, `environment_spec.rb`, `version_spec.rb`, …
  - `embedding_spec.rb` — the library in the process of an application with Rails, without the CLI: `fixtures/embedding/host.rb` is run in its own process (core classes unchanged, logger, token cache, TLS settings of two clients in two threads)
- Specs of a bundle are in `lib/aspera/plugins/<name>/spec/` (see [Plugin bundles](#plugin-bundles)), e.g. `agent_transfer_status_spec.rb` in `node/spec/` and `desktop/spec/`
- Live tests requiring a server, tagged `:live` (e.g. `lib/aspera/plugins/server/spec/ascmd_ssh_live_spec.rb`)
- Examples run in random order (`spec/spec_helper.rb`), so that an example that depends on the state left by another one (singletons, class attributes) is detected: `--seed <SEED>` runs the order of a failed run again, and `--bisect` finds the other example. An example that changes a state of the process restores it; the security level, the secrets declared and the forced Unicode support are reset after each example.
- Files are read as UTF-8 explicitly where their content matters: the specs pass without a locale (`LANG` not set).

### CI/CD Integration

GitHub Actions workflows (`.github/workflows/`):

- `test.yml`: RuboCop (whole repository); unit tests (`rspec spec/`, no live tests) on a matrix of Ruby versions on Linux (and JRuby, slow: only on `main` and for a release, not in pull requests), and on Windows with the Ruby of `.ruby-version`; compatibility of the public market of plugins (if configured); smoke tests with a transfer server (not for the release workflow)
- `doc.yml`: the generated documentation committed (manual, plugin API, agent skill) is the one generated from its sources (`rake --build-all doc:md doc:plugin_api doc:skill`, then no difference)
- Security scanning (CodeQL)
- Release, deploy, certificate renewal

## Extension Points

### Adding a New Plugin

1. Create a bundle `lib/aspera/plugins/<name>/` with a manifest `plugin.yaml` (`commands: true`) and `commands.rb` defining `Aspera::Plugins::<Name>::Commands` (see [Plugin bundles](#plugin-bundles)); or a single file `<name>.rb` in a plugin lookup folder
2. Inherit from `Plugins::Base`, and `include` the module `BasicAuth` or `Oauth` for the options and methods of basic or OAuth authentication
3. Declare options with `option(...)` and commands with `command(...)` / `commands_under` / `crud_commands` at class level
4. Implement `action_<path>` methods for leaf commands without an inline `action:`

The plugin factory discovers the plugin from the manifest or the file name, without registration; `Command::Registry#validate!` checks the tree at first execution.

### Adding a New Transfer Agent

1. Create a bundle `lib/aspera/plugins/<name>/` (e.g. [`direct`](../lib/aspera/plugins/direct/) or [`httpgw`](../lib/aspera/plugins/httpgw/)) with `plugin.yaml` that has `depends: - xfer`, and the file of the agent (e.g. `agent.rb`)
2. Declare the agent in the manifest, under `extensions: agent:`: `name` (value of `--transfer`), `short` (one letter, unique), `file`, `class`, `options_schema` (schema of the agent parameters, e.g. `schemas/agent_options.yaml`); see [Extension points, mounts and services](#extension-points-mounts-and-services)
3. Inherit the class from `Aspera::Agent::Base` (`lib/aspera/agent/base.rb`) and implement the required methods (`Aspera.require_method!`):
   - `start_transfer`
   - `wait_for_transfers_completion`: returns the status of each session, `:success` or an exception (which may also be raised); `wait_for_completion` gives a failure as `Transfer::Result::Error`, it does not raise it.
     An agent that requests the status of the transfer calls `poll_until_done` with a block that gives an `Agent::Status` (or `track` with each status received): progress events and errors are the same for all agents. `Agent::Status#to_async` is the result of `transfer_status`
4. Optionally:
   - `shutdown`, `last_job_id`, `async_params`, `in_process?`, `local_files?`
   - class methods `transfer_status` and `transfer_cancel` (re-query or stop a transfer started asynchronously)
   - class methods `required_security_level(options)` (`:medium` for an agent that runs on the local host, so that it is refused at level `high`) and `transfer_spec_url(options)` (server that receives the transfer spec, checked by `Plugins::Xfer::Commands::TransferCredentials.check_agent_url`)

The constructor receives the base options of `Agent::Base#initialize` (`progress`, `config_dir`, `check_ignore_cb`, `trusted_certs`, `preset_lookup`, `url_provider`) plus the parameters of the schema.
`Agent::Factory` finds the agent from the manifest, nothing is registered in code; the option `transfer` accepts the new agent, and the schema of its parameters is added to the schema of that option.

### Adding a New Output Format

1. Add the format to `DISPLAY_FORMATS` in [`formatter.rb`](../lib/aspera/cli/formatter.rb) (allowed values of option `format`)
2. Implement the rendering: `Formatter#display_results` calls `format(formatter)` of the [`Result`](../lib/aspera/cli/result.rb) subclass (`SingleObject`, `ObjectList`, `ValueList`, `Text`, ...), which selects how its data is rendered: a `Result` does no input nor output itself, it calls `Formatter#display_table` (`table` and `csv`), `#display_structured` (formats in `STRUCTURED_FORMATS`), `#display_image` or `#display_message`

The first steps are the same on the command line and in the MCP server: `Formatter#prepare` hides the secrets (always for MCP), then applies `--out.query`; then `select` and `fields` are applied (`#filter_on_fields`, `#display_table`).

Option `out` is dispatched to the individual options (`format`, `fields`, `select` and deprecated ones), which hold the state: an option of type `Hash` has one source for all its keys, an individual option has its own, so a key of `out` is set with the source that gives it (`Option::Value#last_given`)

## Plugin bundles

Each Aspera product is a **bundle**: one folder `lib/aspera/plugins/<name>/` with a manifest and all its capabilities (commands, API client, transfer agent, local runtime, schemas), its specs and its integration tests.
The **framework** finds, validates and loads bundles, and offers the hooks they use (extension points, mounts, services): it knows nothing of Aspera products.

### Layers

| Layer | Paths under `lib/aspera/` | May reference |
| --- | --- | --- |
| Framework | All the others: `cli/` (built-in plugins `config` and `mcp`, base classes `base`, `basic_auth`, `oauth`, `factory` in `cli/plugins/`), `rest/`, `oauth/`, `secret/`, `schema/`, `web_auth/`, `json_rpc/`, `units/`, `*.rb` | Framework |
| Domain library | `agent/` (`base.rb`, `factory.rb`), `ascp/`, `products/` and `products.rb`, `sync/`, `transfer/` | Framework except `cli/`, domain |
| Bundle | `plugins/<name>/` | Framework, domain, the bundles listed in its `depends` |

- A reference is a `require` or `require_relative` path, or a constant. Comments are not references.
- The rules are checked by `spec/layer_boundary_spec.rb`, with no list of known violations.
- Library rule: the files used without the CLI never reference `cli/`: framework files outside `cli/`, and files of bundles other than `commands.rb`, `commands/`, their mounted modules and services. The only exception is `cli/info` (identity of the gem: name of the command and URLs, constants only), used by the web login that gives a code for `ascli` on another host (`web_auth/`) and by the SAML login of Shares.
- The domain library is the Aspera transfer library, without CLI: transfer spec, `ascp`, `async`, base class and factory of agents, locations of installed Aspera products (`products/`: where `ascp` and the logs are, used by `Ascp::Installation`).
  The runtime of a product used only by its bundle (e.g. the `transferd` daemon and its system service) is in the bundle.

### Layout of a bundle

```text
lib/aspera/plugins/<name>/
  plugin.yaml      manifest: data only
  commands.rb      Aspera::Plugins::<Name>::Commands < Cli::Plugins::Base (and `include` of BasicAuth or Oauth)
  api.rb           Aspera::Plugins::<Name>::Api: client of the product API
  agent.rb         Aspera::Plugins::<Name>::Agent < Aspera::Agent::Base
  product.rb       Aspera::Plugins::<Name>::Product: local runtime of the product
  <other>.rb       other classes, e.g. emulator.rb: Aspera::Plugins::Node::Emulator
  schemas/         OpenAPI of the product, agent_options.yaml, options.yaml
  spec/            specs, fixtures, tests.yml: not in the gem
```

- **Role files**: `commands`, `api`, `agent`, `product`, each present only if the bundle has the role. A large one becomes a folder of the same name next to it (`commands.rb` and `commands/*.rb`), never in the same change as a move.
- **CLI**: the files used without the CLI (`api`, `agent`, `product`, other library classes) never require `cli/`; `commands.rb`, mounted modules and services may.
- **Path ↔ constant**: `plugins/<name>/<file>.rb` defines `Aspera::Plugins::<Name>::<Const>`, where `<Name>` is `<name>.snake_to_capital` and `<file>` without `_` is `<Const>` in lower case (`api.rb`: `Api`, `ascmd.rb`: `AsCmd`). Other constants of the file are inside `Aspera::Plugins::<Name>`.
- **Names**: role files take the role name; other classes keep their name, without the name of the bundle when it starts with it (`NodeEmulator` → `Emulator`). OAuth token creators keep their name: the grant id comes from it (`SharesWeb` → `shares_web`).
- **Constant lookup**: inside `module Aspera; module Plugins; module <Name>`, `Transfer` resolves to the bundle `Aspera::Plugins::Xfer` once it is loaded, and `Agent`, `Api` to the classes of the bundle. Bundle code writes framework and domain constants qualified: `Aspera::Transfer::Spec`, `Aspera::Agent::Base`, `Aspera::Rest::Client`, and `::Transferd::Api` for the gRPC classes (`Cli::` is safe).
- **Single file**: a file `<name>.rb` of a plugin folder (class `Aspera::Cli::Plugins::<Name>`) stays the simple form of a plugin: a bundle with commands only, without manifest.

### Manifest

`plugin.yaml` is data only, validated by the schema `lib/aspera/plugin.schema.yaml` (`additionalProperties: false` at each level), and read by `Aspera::BundleRegistry` (`lib/aspera/bundle_registry.rb`: framework outside `cli/`, so that the domain can use it). Class and module names are relative to `Aspera::Plugins::<Name>`, file names to the folder of the bundle.

| Field | Default | Content |
| --- | --- | --- |
| `name` | (mandatory) | Name of the plugin, same as the folder: `[a-z][a-z0-9_]*` |
| `title` | (mandatory) | Name of the product, for listings and the MCP instructions |
| `mcp` | none | Section of the instructions of the MCP server about the plugin (e.g. development guides); `%{<point>}` is the list of the names (field `name`) of the entries of the extension point `<point>`, with the title of their bundle |
| `depends` | `[]` | Bundles referenced by this one (layer rule). One missing or unavailable: this bundle is unavailable |
| `gems` | `[]` | Optional gems required by the code of the bundle: checked when the code is loaded, not when listed |
| `commands` | `false` | `true`: `commands.rb` defines `Commands`, the top level command `<name>` |
| `schemas` | `[]` | Schemas added to `Schema::Registry`: `key` (unique), `file`, `owned` (default `false`: schema of a vendor API, not used to validate values), `source` (`url` and `version` of a downloaded schema, used by `rake tools:openapi`) |
| `extension_points` | `[]` | Points that other bundles extend: `name`, `schema` (file: schema of one entry) |
| `extensions` | `{}` | Entries for the points of other bundles, by point name: data validated by the schema of the point, with `file` and `class` of the code |
| `mounts` | `[]` | Modules added to the command tree of another plugin: `target` (plugin name), `file`, `module` |
| `services` | `[]` | Objects shared through the context: `name`, `file`, `class` |

Full example, bundle `transferd`:

```yaml
name: transferd
title: IBM Aspera Transfer Daemon
depends:
  - xfer
gems:
  - grpc
commands: true
schemas:
  - key: transferd
    file: schemas/transferd-config.schema.json
    owned: true
    source:
      url: https://raw.githubusercontent.com/laurent-martin/aspera-api-examples/refs/heads/main/openapi/transferd-config.schema.json
  - key: transferd_opts
    file: schemas/options.yaml
    owned: true
extensions:
  agent:
    - name: transferd
      short: t
      file: agent.rb
      class: Agent
      options_schema: schemas/agent_options.yaml
mounts:
  - target: config
    file: config_commands.rb
    module: ConfigCommands
```

Minimal example, bundle `console`:

```yaml
name: console
title: IBM Aspera Console
commands: true
schemas:
  - key: console
    file: schemas/IBM Aspera Console-enhanced.yaml
    source:
      url: https://raw.githubusercontent.com/laurent-martin/aspera-api-examples/refs/heads/main/openapi/IBM%20Aspera%20Console-enhanced.yaml
```

The bundle `xfer` (the CLI part of the domain) declares the other fields:

```yaml
name: xfer
title: Aspera transfer agents, ascp and async
schemas:
  - key: transfer_opts
    file: schemas/options.yaml
    owned: true
extension_points:
  - name: agent
    schema: schemas/agent_extension.schema.yaml
services:
  - name: transfer
    file: transfer_agent.rb
    class: TransferAgent
mounts:
  - target: config
    file: sync_actions.rb
    module: SyncActions
  - target: config
    file: ascp_logs_actions.rb
    module: AscpLogsActions
  - target: config
    file: ascp_actions.rb
    module: AscpActions
  - target: config
    file: transfer_actions.rb
    module: TransferActions
  - target: config
    file: config_commands.rb
    module: ConfigCommands
```

### Discovery and loading

Sources of plugins, first one wins for a given name:

| Source | Security level | Content |
| --- | --- | --- |
| Folders of option `plugin.folder` (default: `plugins` of the configuration folder) | `low` | Single files and bundles |
| `lib/aspera/plugins/` of the gem | all | Built-in bundles |
| `lib/aspera/cli/plugins/` of the gem | all | `config`, `mcp` (base classes are not plugins) |

- In a folder, `<name>.rb` is a single-file plugin and `<name>/plugin.yaml` a bundle; with both for the same name, the bundle is used and a warning is logged.
- Listing reads the manifests only: it never runs code of a bundle. Code is loaded on first use of a capability: the `Commands` class when the plugin runs (and by `config plugins list` for its columns `detect` and `wizard`, only for a plugin whose status is `available`), an agent when selected, a service on its first use, a mounted module when the target plugin class is loaded.
- Unavailable bundle (invalid manifest, dependency missing or unavailable, duplicate schema key, service or extension point name, extension of a point that no dependency declares or invalid for the schema of the point): listed with the reason, the other plugins work. For a duplicate name, the first plugin keeps it (sources in order of priority, names sorted in a source, whatever the order of the scans). A missing gem of `gems` does not make it unavailable for the registry: loading its code fails with a message `gem install <gem>`. The CLI leaves such a plugin out of the lists that load every class (help, completion, wizard), and `ascli <name>` gives the reason. Introspection: `config plugins list` lists every plugin with commands and every unavailable one, column `status` is `available` or the reason (empty `detect` and `wizard`: the class is not loaded); `config plugins show <name>` gives title, source (`gem` or folder), form, path, security level of the source, status, commands, agents, schemas, mounts, services, extension points, `depends`, `gems` and `missing_gems` (`Factory#describe`, data only).
- Security: the level of the source applies to every capability of the bundle (commands, agents, services, mounts), checked when the code is loaded (`Security#check_level`), as `Factory#plugin_class` does today. A source not allowed at the current level is not scanned. Commands mounted by a bundle of a `low` source are `low`.
- Plugin name: from the manifest (bundle) or the file name (single file), given to the class by the registry; never derived from the class name (the class of a bundle is `Commands`).

### Extension points, mounts and services

- **Extension point `agent`**, declared by bundle `xfer`: an entry has `name` (value of `--transfer`), `short` (one letter, unique), `file`, `class`, `options_schema`. Bundles `direct`, `desktop`, `connect`, `httpgw`, `node`, `transferd` provide one each. `Agent::Factory::ALL` (same shape: `long`, `short`, computed on access) is built from the entries; an entry whose name is provided by an earlier entry, or whose letter is taken, is left out with a warning; the agent of an unavailable bundle of the same name gives the reason. `Factory#create` loads the file of the entry with the checks of `load_entry`. The schema of an entry is `schemas/agent_extension.schema.yaml` of bundle `xfer`. `TransferAgentOptions` (schema of option `transfer`, in `schemas/options.yaml` of bundle `xfer`, key `transfer_opts`) has the marker `x-cli-variants` (`unique: short`): when `Schema::Registry` reads the file, it adds a component `<Name>AgentOptions` (read from `options_schema`), its `$ref` in `oneOf` and its `discriminator` mapping for each entry, except an entry whose letter is taken by an earlier one (as in `Agent::Factory::ALL`); an entry replaces the variant of the same name. The document is read again when the entries change (bundles of a plugin folder added after it was read), and `Schema::Validator` compiles it again. The file has no `oneOf` nor `discriminator.mapping` of its own: they are created when the schema is read. Its own `properties` (`agent`, `asynchronous`) and `unevaluatedProperties: false` make a key that is not a parameter of the selected agent refused: the file `options_schema` of an agent does not state `additionalProperties` at its root (see `Schema::Validator`). A bundle that extends a point depends on the bundle that declares it.
- **Mounts**: bundle `xfer` adds the command trees `ascp`, `agents`, `sync` (and the deprecated `transfer`) to plugin `config`, with the modules of its manifest, included by the body of `Config` (where its trees were, `sync` with `before: :gem`), in the order of the manifest: the command tree and the options of `config` do not change. The runner includes again the mounts on `config` once the plugin folders are added. A mount adds commands to another plugin; the `mount:` attribute of the command DSL (see [Mounting another plugin's commands](#mounting-another-plugins-commands)) exposes commands of another plugin class under a node: both can be used together (bundle `transferd` mounts the deprecated `config transferd`, a node with `mount:` on its commands).
- **Framework API**: `BundleRegistry#extensions(:<point>)`, `#mounts(:<target>)` and `#service(:<name>)` give the entries of the available bundles as data (by name of bundle, then in the order of the manifest); `#load_entry` loads the code of an entry, with the checks of `load_constant`. The fields of an extension entry other than `file` and `class` are validated by the schema of the point (bundles of the gem: by a spec). `Base.include_mounts` includes the mounted modules, each once: the `included` hook of a module declares its commands and options in the target class (`base.class_exec { commands_under … }`). `Factory#plugin_class` calls it after loading the class, so mounted commands come after the commands of the class body; a class body calls it to place them, and `command <id>, before: <id>` places a command before a command of the same parent; `option <name>, before: <name>` places an option before an option of the class, also when that option is declared later, or is itself placed before another one (chains, any order of declaration; an option whose anchor is unknown, or in a cycle, goes at the end with one warning in the log, so that a wrong anchor of a module does not break its target) (bundle `xfer` places the options `sdk_url`, `locations_url`, `sdk_folder` before `smtp` of `config`). A module of a source refused at the current level is not loaded; one of a bundle with a missing gem is skipped with a warning; commands and options declared by a module get the level of its source.
- **Other hooks of the framework**, used by the code of bundles when it is loaded: `Rest::ErrorAnalyzer#add_handler` (errors of a product API: the block returns the error found, `messages`, `code` and `details`, or `nil`; the client of the API names the handlers of its product, `Rest::Client.new(errors:)`, e.g. `Node::Api::ERROR_HANDLERS` for all clients of the Node API, or a protocol over HTTP for its calls, `call(errors:)`, e.g. JSON-RPC: they are tried first, then the generic shapes of `aspera_errors.rb`, and the first handler that finds an error gives it; the handlers of a product are not tried for other APIs), `Cli::Hints.add` (hints of errors), `Cli::ProcessSettings.add` (state of a class of the bundle that its options write, set back after each command of `mcp server`, see [Security Levels and MCP Mode](#security-levels-and-mcp-mode)), `Cli::ExitCode.add_error` (label and exit code of an error class of the domain library; `error_category` gives the most specific class, whatever the order of addition); `Schema::Registry::RESERVED` lists the keys of the domain schemas (`spec`, `args`, `conf`, `async_tables`, `ascp_log`) as plain data: a bundle cannot claim them even if the file of the domain is not loaded yet, and `Schema::Registry.register` of a key provided by a bundle is an error naming both; the help of a command with `transfer_paths` gets its argument from the service `transfer` (`paths_argument`); the instructions of the MCP server list the plugins with the titles of their bundles, then add the section `mcp` of each manifest.
- **Services**: `Context#service(:transfer)` creates the `TransferAgent` of bundle `xfer` once, on first use, with the context (`Context#transfer` gives it). Plugins of bundles use it through the helper module `Aspera::Plugins::Xfer::Helper` (method `transfer`) and declare `depends: - xfer`. `Plugins::Base#transfer` remains for single-file plugins: it asks the service by name, without reference to the bundle.

### Moved names

- Names used by external plugins: `cli/plugins/base`, `basic_auth`, `oauth` keep their path and name, but `BasicAuth` and `Oauth` are modules (`include`), not base classes. The declarations of the command line are `Cli::Command`, `Cli::Option` (`Option::Type`, `Option::Declarator`, `Option::Value`, `Option::Registry`, `Option::Source`), `Cli::Argument`, and the tokens are `CommandLine::Option` and `CommandLine::Argument`.
- Naming rule of bundle code: `Aspera::Plugins::<Name>::{Commands, Api, Agent, Product}`. Never define a top level `Aspera::Node`, `Aspera::Process`, `Aspera::SSH`, `Aspera::Ascmd`, `Aspera::Directory`, `Aspera::Utils`: Orchestrator defines some of them in the same process. Write `::Process` qualified.
- A moved file leaves nothing at its old path: no shim file, no constant alias. The gem is used through `ascli`: code that uses the library directly changes to the new paths and names (listed in the CHANGELOG).

### Using bundles without the CLI

A program that embeds the library (e.g. an add-on of Orchestrator) uses the files of a bundle that never reference `cli/`: `api.rb`, `agent.rb`, `product.rb` and the other library classes.

- **Entry files**: `require 'aspera/plugins/<name>/api'` (or `agent`, ...) loads the file of a built-in bundle, and `Aspera::Agent::Factory.instance.create(<name>, <options>)` creates an agent by its name: the factory reads the manifests and loads the file of the agent by its absolute path, not through `$LOAD_PATH`, with no CLI object (see the agent library contract).
- **Logger**: the library logs through `Aspera::Log.log`. A host application gives its own logger with `Log.instance.logger = <logger>` (e.g. `Rails.logger`), before the first use. That logger is not modified: the library writes to it through an adapter, which hides the secrets in the lines, and has its own level (`Log.instance.level=`), never lower than the one of the application. Trace levels are disabled by default, and sent as `DEBUG` when enabled. The classes `::Logger` and `Syslog::Logger` are not modified: the trace levels (`Log::SEVERITIES`) are added only to the loggers of the library (`Log::TraceLevels`).
- **Packages of Faspex 5**: `Aspera::Plugins::Faspex5::Packages.new(<API>)` ([`packages.rb`](../lib/aspera/plugins/faspex5/packages.rb)) has the logic of the commands `faspex5 packages`, without option, display nor transfer: `create`, `upload_spec`, `download_spec` (the caller executes the transfer), `send_from_shared_folder`, `missing_files` (Faspex accepts files of a shared folder that do not exist), `list`, `delete`. `status` reads once the situation for an event (`uploaded`, `completed`, `downloaded`, `downloaded_by_all`), for a program that has its own scheduler: `waiting`, `reached`, `in_error` (a failure only if it lasts) or `failed`. `wait` reads it until the event happens. The commands of `ascli` use this class.
- **Core classes**: `Hash` and `String` are not modified. The additional methods (`deep_merge`, `symbolize_keys`, `capital_to_snake`...) are refinements: a file that calls them has `using Aspera::HashExt` or `using Aspera::StringExt` ([`core_ext_spec.rb`](../spec/core_ext_spec.rb) checks it).
- **HTTP settings of a client**: `Rest::Client.new(session: {tls: {insecure:, trusted_certs:}, proxy: {url:, username:, password:}, read_timeout:...})` ([`rest/session_settings.rb`](../lib/aspera/rest/session_settings.rb)), also a parameter of the `Api` of `aoc`, `faspex5` and `node`. They apply to this client, to its login, and to the nodes that it finds, and not to the other clients of the process. `insecure` is only for the server of the URL of the client: the certificate of any other server is validated.
- **Token cache**: OAuth tokens are kept in memory (`PersistencyMemory`), shared by the clients of the process with the same URL, user and credential. `OAuth::Factory.instance.persist_mgr = PersistencyFolder.new(<FOLDER>)` keeps them in files: `ascli` does it, unless `cache_tokens=no`.
- **Threads**: a client (`Rest::Client`, `Api`) keeps its connection open, and is used by one thread at a time: create one client for each thread. Clients of several threads share the token cache.
- **Process-global settings**: `Log` (logger, level), the singletons (`Agent::Factory`, `Schema::Registry`, `Ascp::Installation`, `Ascp::DataRepository`) and the settings of REST calls (`Rest::Parameters.instance`: user agent, retries, `session_cb`) are shared by every user of the library in the process. A host application sets them once, and a bundle does not change them when loaded.

### Development files

- Specs of a bundle are in `plugins/<name>/spec/` (with their fixtures), run by `bundle exec rspec` and `rake spec` (pattern `lib/aspera/plugins/*/spec/**/*_spec.rb` added to `spec/**/*_spec.rb`).
- Integration tests of a bundle are in `plugins/<name>/spec/tests.yml`, loaded by `build/lib/test_env.rb` with `tests/tests.yml`: `rake test:list` and `rake test:run` see them.
- `aspera-cli.gemspec` excludes `lib/aspera/plugins/*/spec/**` from the gem.

### Markets

**Files**: [`lib/aspera/market.rb`](../lib/aspera/market.rb), [`lib/aspera/market/`](../lib/aspera/market/), [`market_actions.rb`](../lib/aspera/cli/market_actions.rb)

A market is a list of bundles outside the gem (GitHub repository, folder, or archive), declared in key `market` of option `plugin`, with an index `market.yaml`.
A bundle of a market is not loaded from the market: it is installed in a plugin folder, then found and loaded as any bundle of that folder.

- Module `Market` is a library (data only, no code of a market is loaded): `Source` (reads the index and the bundles of a market, by kind of URL), `Folder` (generation and validation of the index), `Installer` (copy of a bundle and its dependencies in a plugin folder, with a receipt), `Lock` (versions installed), `Pack` (archive for a host without access to the markets).
- `PluginEnvironment` (`Context#plugin_environment`): plugin folders and markets of option `plugin`, periodic check of updates, suggestion of a plugin of a market. Used by `Runner` and by the commands. `UpdateChecker` (`Context#update_checker`): period of the checks, version of the gem.
- `MarketActions`, mixin of `Config`: commands `config plugins market`, `config plugins family`, and `install`, `update`, `uninstall`, `outdated`, `verify`, `export`, `import` of `config plugins`. Those that write or install code require security level `low`.

### Bundles

![Plugin bundles: dependencies](plugin-dependencies.svg)

The diagram is generated from the manifests: after a change of a field `depends`, or of a bundle, run `rake doc:plugin_dependencies` (requires Graphviz `dot`), then `rake doc:diagrams` for its images.
A spec fails when the diagram does not match the manifests.

| Bundle | Commands | Agent | Other content | `depends` |
| --- | --- | --- | --- | --- |
| `xfer` | under `config`: `ascp`, `agents`, `sync` | extension point `agent` | service `transfer` | |
| `direct` | | `a` | | `xfer` |
| `desktop` | | `d` | | `xfer` |
| `connect` | | `c` | | `xfer` |
| `httpgw` | yes | `h` | API | `xfer` |
| `transferd` | yes | `t` | API (gRPC), daemon, system service | `xfer` |
| `node` | yes | `n` | API, Node API emulator | `xfer` (the emulator gets the agent `transferd` from the factory when it starts) |
| `cos` | yes | | API | `node` |
| `shares` | yes | | OAuth SAML flow | `node` |
| `ats` | yes | | API | `node`, `alee` |
| `preview` | yes | | preview generator | `direct`, `node`, `xfer` |
| `aoc` | yes | | API, GraphQL queries | `node`, `ats`, `xfer`, `faspex4` |
| `faspex5` | yes | | API, OAuth public link flow, Faspex 4 postprocessing servlet | `xfer`, `faspex4` |
| `faspex4` | | | Faspex 4 gateway (servlet, options) | |
| `orchestrator` | yes | | workflow checker, options schemas | `xfer` |
| `server` | yes | | `ascmd` | `xfer` |
| `console` | yes | | API schema | |
| `faspio` | yes | | API schema | |
| `alee` | yes | | Commands, API | |

The bundles `aoc` and `faspex5` do not depend on each other: the Faspex 4 gateway ([`gw_servlet.rb`](../lib/aspera/plugins/faspex4/gw_servlet.rb), `Aspera::Plugins::Faspex4::GWServlet`, bundle `faspex4`, no commands) is started by the command `gateway` of each one, which gives it the function that creates the package with its own API. Its options (`Faspex4GatewayOptions`, key `faspex4_opts`) are in the bundle `faspex4`, those of the post-processing server (`Faspex4PostProcOptions`, key `faspex5_opts`) in the bundle `faspex5`: both refer to `WebServerOptions` of the framework (`opts:#/components/schemas/WebServerOptions`).

## Performance Considerations

### Transfer Optimization

- **Multi-session**: Parallel transfer sessions for large files
- **Adaptive Rate**: Dynamic bandwidth adjustment
- **Resume**: Sparse checksum-based resume
- **Compression**: Optional in-flight compression

### Start Time

Each command is a new process, so the time to load the code counts for every command.

- A library that most commands do not use, or that is slow to load, is loaded where it is used, with `require` in the method (e.g. `net/ssh`, `webrick`, `xmlsimple`, `csv`, `erb`, `terminal-table`, `json_schemer`), not at the top of the file.
  `spec/startup_spec.rb` checks it. A file loaded on use has its libraries at the top (e.g. `web_server_simple.rb`).
- A class of such a library is not used at class level, nor in a `rescue` clause evaluated when it may not be loaded (`Runner#run` loads only `net/ssh/errors`).
- Code executed for each option or each plugin does not access files: `BundleRegistry` keeps its results until the plugins or the sources change.

### API Optimization

- **Pagination**: Efficient handling of large result sets
- **Token Caching**: OAuth tokens cached on disk
- **Connection Pooling**: Reuse HTTP connections
- **Batch Operations**: Bulk create/delete operations

## Security Architecture

### Authentication Methods

1. **OAuth 2.0**: Token-based authentication
2. **JWT**: JSON Web Tokens
3. **Basic Auth**: Username/password
4. **SSH Keys**: Public key authentication
5. **Access Keys**: Node API access keys

### Security Levels and MCP Mode

Commands sent by an MCP client (`mcp server`) are untrusted input: they run in the server process, as the server user.
`Security` ([`security.rb`](../lib/aspera/cli/security.rb)) is locked by `mcp server` (default level `high`), and the client cannot change it.
**MCP mode shall not allow the execution of custom code, nor writing where the client chooses.**
A feature that does one of the following is available only at level `low`:

- Executes code or a command: ERB (`notify.template`), JavaScript (`http.proxy.pac`), a command (`ui.command`), a downloaded executable (`sdk.url`), scripts (`faspex5 postprocessing`)
- Loads code: Ruby plugins (folder `plugins` of the configuration folder, `plugin.folder`), and what selects where they are loaded from (`home`)
- Writes a file chosen by the client: `out.file`, `pid_file`; downloaded files go only in `writable_paths`

How it is enforced, in one place for each kind of feature:

| Kind | Declaration | Enforced in |
| --- | --- | --- |
| Option | `security: :low` of `option` / `Parser#declare` (`Option#security`, `Option::Value#security`) | `Option::Value#assign_value`: command line, presets and interactive input; not default, code and environment of the process |
| Sub-option of an option with a schema | `x-security: low` on the property in the schema (e.g. `ui.command`, `out.file`) | `Option::Value#check_sub_options_security`, also for `--out.file=...` (dot notation) |
| Maximum of a number or duration (levels `medium` and `high`) | `x-security-max: <NUMBER>` (seconds for a duration) on the property in the schema (e.g. `http.retry_max`): what makes a command wait, as `mcp server` executes one at a time | `Option::Value#check_sub_options_security` and `Security#check_maximum`. Delay asked by a server (`Retry-After`): `Security#retry_delay_allowed?`, called by `Rest::Client` with callback `Rest::Parameters#retry_delay_cb` |
| Command | `security: :low` of `command` (`Command#security`) | `Plugins::Base#dispatch_from_registry`; refused commands are not listed by `config commands` |
| Plugin folder | `security:` of `Factory#add_lookup_folder` | `Factory#add_plugins_from_lookup_folders` and `Factory#plugin_class`: a file written after start is not loaded |
| Extended value | `Security::EXTENDED_VALUE_LEVELS` | `Security#check_extended_value` |
| Store of secrets that executes a program | `VaultManager::EXECUTE_TYPES` | `VaultManager#check_execute_types`: option `vault` refused if one of its stores has such a type, wherever it comes from |
| Written file | `Security#writable_path` | `config download`, `TransferAgent#start`: destination folder and `destination` of pairs (receive), sources removed or moved once sent (send, `SOURCE_CHANGES`). A command that receives files in its own temporary folder (`preview`), not chosen by the client, runs in `Security#with_own_folder` |
| File sent by a local agent (level `medium`) | `Security#readable_path` | `TransferAgent#check_local_sources`: sources of the user, and the links found in a folder source when `ascp` follows them (`symlink_policy`) |
| Local parameters of a sync (level `medium`) | `x-security` (level `low` only) and `x-local-path` (`read`, `write`, `sync`; with `x-local-path-unless` when the value is a path or not after another key, e.g. the `value` of a filter) in the schemas of `sync_info`, also in the elements of a list; a key not in the schema is level `low` only | `SyncActions#check_sync_local_access`, with `Sync::Operations.local_parameters` |
| Secret of the configuration (levels `medium` and `high`) | Name of the option (`Secret::Hider#secret?`), and `sent_to:` of `option` / `Parser#declare` (`Option::Value#sent_to`): options with the URLs that receive it, default `url` | `Parser#check_credential_host` and `Security#check_credential_host`; secret keys of a `Hash` option with key `url`: `Security#check_credentials_in` |
| Secret in a `Hash` option (levels `medium` and `high`) | Name of the key, at any depth; keys that receive it: `x-sent-to` of its object in the schema (e.g. `server` of `smtp`, `[]`: none), else `url`, with those of the enclosing objects; and `sent_to:` of the option (e.g. `cos` `service_credentials` to `identity`) | `Parser#check_credentials_in` and `Security#check_credentials_in`; a spec requires `x-sent-to` or `url` for each object of an option schema with a secret |
| Secrets of a transfer spec (levels `medium` and `high`) | Parameters listed in `Plugins::Xfer::Commands::TransferCredentials` (bundle `xfer`) | `TransferAgent#start`: `check_transfer_host` (`remote_host` and proxies of option `ts`), `check_agent_url` (agent of option `transfer`), and, for `sync`, `TransferAgent#check_sync_credentials` |
| Secret in a request (levels `medium` and `high`) | Values of the configuration with the names of their keys (`Security#add_configured`); hosts: URLs of the configuration, URLs that are the default of an option, and `Security#service_url` | `Security#check_egress`, called by `Rest::Client#call`, and by `OAuth::Jwt` for the key that signs, with callback `Rest::Parameters#egress_cb` (the library does not depend on the CLI) |
| Secret sent by another protocol (levels `medium` and `high`) | As above; without URL, only the host is compared | `Security#check_egress`: `Ssh#capture`, `Httpgw::Api#upload` and `Transferd::Agent#start_transfer` (callback), `Mailer`, `Cli::Http` (proxy), `TransferCredentials.check_egress` (remote host and proxies of a transfer) |
| Configuration shown to the client (levels `medium` and `high`) | Names whose value is shown: `PresetActions::SHOWN_KEYS` (and comments), `VaultActions::SHOWN_FIELDS`; the other texts and numbers are hidden | `Security#shown_configuration`: `config preset show`, `get`, `overview`, `lookup`, `config vault show`, `list` |
| Preset | The same options and sub-options, and `Security#check_stored_value` | `PresetActions#check_preset_entry`: a preset is evaluated later, maybe at level `low` |

The level is also the way to extend: a new option, sub-option or command that executes, downloads, or loads code, or writes a file chosen by the user, shall declare `security: :low` (or `x-security: low`).
A file written by a command shall go through `Security#writable_path`.
A plugin that sends a secret to a URL that is neither in an option nor the default of an option (URL fixed in the code, or given by a server) shall declare it with `Security#service_url`, else the request is refused.
The check where secrets leave does not replace the checks of options and arguments: it does not know that a token was obtained with a secret (e.g. `cos --endpoint=<URL>`, OAuth of `smtp`) or given by the application, nor a secret stored under a name that does not denote one, nor the connections opened by a plugin itself.
Code that opens a connection calls `Security#check_egress` before it sends anything, or `Rest::Parameters#egress_cb` outside of the CLI: `egress_exits_spec.rb` lists these places, and fails for one without check or documented exception. It also lists the places that start `ascp` or `async`.
A transfer agent whose server is not as is in its parameters (e.g. local application) has a method `api_url`: `TransferAgent` declares it with `Security#service_url`.
A secret option sent to another URL than option `url` shall declare it with `sent_to:` (`false` when sent to a fixed host or used locally).
In the schema of a `Hash` option, an object with a secret key and no key `url` shall declare `x-sent-to`: its keys that receive the secret (`[]` when used locally).
A name or identifier that becomes a local file name (from a server, or an argument) shall go through `Environment.plain_filename`, a path through `Environment.inside_folder?` or `Security#readable_path`/`writable_path`.
Specs: `security_spec.rb`, `credential_host_spec.rb`, `credential_egress_spec.rb`, `egress_exits_spec.rb`, `plugin_security_spec.rb`, `preset_actions_spec.rb`.

The commands of all the clients run in one process: the options of a command apply to this command only.
`Mcp::Tool.execute` runs the command in `Cli::ProcessSettings.preserve` ([`process_settings.rb`](../lib/aspera/cli/process_settings.rb)), which sets back the settings of the process that options write (singletons `Log`, `Secret::Hider`, `Rest::Parameters`, `OAuth::Factory`, `Environment`, `TempFileManager`, `ExtendedValue`, SSL options, `Rainbow`, `$stdout`), also if the command fails.
It keeps what must stay: extended values disabled by the server, the locked security level, temporary files created.
The secret values declared by a command (`Secret::Hider#declared_values`) are hidden in its response, before they are set back, and stay hidden in the logs of the process; those declared by the server (e.g. its configuration) are hidden in all responses. Code that keeps a secret between commands declares it again when it is used (e.g. token from the cache).
An option with an `on_set` callback that writes such a state adds its setting to the list (a bundle, with `ProcessSettings.add` when its code is loaded, e.g. `Node::Api`), and a row to `spec/process_settings_rows.rb`: `process_settings_spec.rb` fails for an option with an `on_set` callback that is not classified there.
A command has its own standard streams (`Mcp::Tool::Streams`): what it prints (`$stdout`) is added to its response and displayed on the standard error, and its standard input is empty.
With transport `stdio`, those of the process are the stream of the protocol: `Mcp::StdioTransport` keeps them for its messages, and gives the standard error, and no input, to the programs started by a command and to the constants `STDOUT` and `STDIN`.
An error that is not a `StandardError` (e.g. `LoadError`, `NotImplementedError`) ends the command, not the server; `Runner#unused_errors` gives the arguments that the command did not use.
Commands run one at a time, with a reentrant lock (`EXECUTE_LOCK` of `Mcp::Tool`, taken by `execute`, released also on failure and on the throw for `@secret:`): the settings are shared, so a command that runs at the same time as another sees its settings, and the restore of one would set back the change of the other (threads of transport `http`).
A command that waits for the user to enter a secret (`@secret:`, up to `WebSecret::TTL`) keeps the others waiting: the page of the secret is not served by a command (`HttpServlet#dispatch`, or the local server of `WebSecret`, in their own threads).

### Credential Storage

- Encrypted configuration file
- System keychain integration
- Environment variables
- Vault integration (HashiCorp Vault, OpenBao, AWS Secrets Manager, Azure Key Vault, CyberArk, 1Password, Keeper, KeePass)

### Secure Communication

- TLS/SSL for HTTPS
- SSH for FASP control channel
- Encrypted FASP data transfer
- Certificate validation

## Deployment Models

### Installation Methods

1. **Ruby Gem**: `gem install aspera-cli`
2. **Single Executable**: Standalone binary
3. **Windows portable package**: ZIP archive with Ruby, gems and Transfer SDK (extract and run, no installation)
4. **Windows installer**
5. **Container**: Docker image
6. **Package Managers**: Chocolatey

### Runtime Requirements

- Ruby, see `RUBY_MINIMUM_VERSION` in [`lib/aspera/cli/info.rb`](../lib/aspera/cli/info.rb)
- FASP client (ascp or Transfer SDK)
- Network connectivity
- Sufficient disk space for transfers

## References

- [Main Documentation](README.md)
- [Contributing Guide](../CONTRIBUTING.md)
- [API Documentation](https://www.rubydoc.info/gems/aspera-cli)
- [IBM Aspera Documentation](https://www.ibm.com/docs/en/aspera)
