# Contributing

By participating, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md).

## Reporting Issues

If you encounter a bug, please report it via [GitHub Issues](https://github.com/IBM/aspera-cli/issues), using the bug report form.

**Do not report a security vulnerability in a public issue**: see [SECURITY.md](SECURITY.md).

Before submitting a new report:

- **Search existing issues** to determine if the problem has already been documented or resolved.

To help us diagnose and resolve the issue efficiently, please include the following in your report:

- The `ascli` version you are using:

  ```shell
  ascli -v
  ```

- **Update confirmation**: Verify that you are running the latest version.

- **Your Ruby environment details**:

  ```shell
  ruby -v
  ```

## Making Contributions

We welcome contributions to improve the `aspera-cli` project!

### Getting Started

Clone the repository to initialize the development environment:

```shell
git clone https://github.com/IBM/aspera-cli.git
cd aspera-cli
bundle install
bundle exec rake -T
```

For detailed testing instructions, please refer to [Test Environment](#test-environment).

### How to Contribute

To submit a contribution, follow these steps:

1. **Fork** the repository on GitHub.

2. **Create a feature branch** specifically for your changes.

3. **Implement** your feature or bug fix.
   See [Development Cycle for a New CLI Command](#development-cycle-for-a-new-cli-command) for the complete checklist.

4. **Submit a pull request** with a detailed description of your work, and complete the checklist of the pull request template.

> [!TIP]
> Keep pull requests focused; include only changes relevant to the specific feature or fix.

### Code Review

A pull request is merged after the approval of a maintainer (see [GOVERNANCE.md](GOVERNANCE.md)): branch `main` requires one approving review.

The reviewer checks that:

- The automated checks pass: unit tests and RuboCop (`.github/workflows/test.yml`), generated documentation up to date (`.github/workflows/doc.yml`), spell check (`.github/workflows/spell.yml`), CodeQL (`.github/workflows/codeql-analysis.yml`), gem vulnerabilities (`.github/workflows/audit.yml`, when `Gemfile` or the gemspec changes).
- The change does what the description says, and only that.
- New or changed behavior has tests in `tests/tests.yml` or `spec/`, including a failure case for invalid input.
- Inputs from users, files, and servers are validated, and the change keeps the restrictions of the [security levels](docs/README.md#security-level).
- No secret is in the change (code, tests, documentation): placeholders such as `<PASSWORD>` are used instead.
- Secrets are not shown in logs or output.
- The documentation (`docs/README.erb.md`) and `CHANGELOG.md` are updated.
- New dependencies are needed, maintained, and have a compatible license.
- The code follows the style of the project.

The reviewer asks for changes in comments of the pull request.
A pull request with an open question about security is not merged.

The maintainer may commit minor changes directly on `main` (see [Branching Strategy](#branching-strategy)): the same checks apply.

### Development Cycle for a New CLI Command

When adding or modifying a CLI command, complete **every step** in the following order.
Each step is self-contained so that an automated agent can apply them independently.

#### 1 — Implement

- Add the command logic in the relevant plugin file under `lib/aspera/cli/plugins/`.
- If the command belongs to a mixin (e.g. `AscpActions`, `PresetActions`), add the method in the corresponding file under `lib/aspera/cli/`.
- Declare the new command with `command(...)` at class level and implement the corresponding `handle_<path>` method.
- For agent-related schemas, declare parameters in `lib/aspera/cli/options.schema.yaml` under `components/schemas/`.
- Commands of an MCP client are untrusted (see [Security Levels and MCP Mode](docs/ARCHITECTURE.md#security-levels-and-mcp-mode)).
  If a new option, sub-option or command executes code or a command, downloads and runs code, loads a plugin, or writes a file whose path the user gives, make it available only at level `low`: `security: :low` on `option` or `command`, or `x-security: low` on a key of a schema.
  Write such a file with `Security.instance.writable_path`.
  A command that runs a local program, or deletes local files, is not available at level `high` (`security: :medium` or `:low`).
  A number or duration of an option that makes a command wait has a maximum for a client: `x-security-max` on the key of the schema.
  A secret key in the schema of a `Hash` option goes to the host of key `url`, else declare `x-sent-to` (keys of the host, `[]` if used locally).
  Add a spec that checks the refusal at level `high`.

#### 2 — Add tests in `tests/tests.yml`

Every new command needs at least one entry in `tests/tests.yml`.
Follow the naming convention `<plugin>_<sub>_<action>` (e.g. `conf_agents_list`).

- Add a **happy-path** test (no extra tags).
- Add a **failure test** for invalid input with tags `must_fail` and `no_doc`, and set `expect:` to a substring of the expected error message.
- Tests that should not appear in generated documentation get the `no_doc` tag.
- Insert the new entries near related tests (same plugin/sub-command group).

Minimal example:

```yaml
conf_agents_list:
  args:
    - config
    - agents
    - list
conf_agents_show_bad:
  tags:
    - must_fail
    - no_doc
  expect: "unknown value"
  args:
    - config
    - agents
    - show
    - bad-agent
```

Run only the new tests to validate quickly:

```shell
bundle exec rake test:run'[conf_agents_list conf_agents_show_bad]'
```

#### 3 — Update `docs/README.erb.md`

`docs/README.erb.md` is the source for the generated documentation (`docs/README.md` and the PDF manual).
**Never edit `docs/README.md` directly.**
The section of a plugin that is a bundle is in `lib/aspera/plugins/<name>/manual.erb.md`, included by `docs/README.erb.md`.

- Find the section closest to the new command (search for the parent command or a sibling).
- Add a short prose paragraph and one or more fenced `shell` blocks showing usage.
- Use ERB variables: `<%=cmd%>` for the tool name, `<%=tool%>` for the display name, `<%=ph :name%>` for placeholders.
- For parameter tables generated from JSON schema, use `<%=schema_to_table(Aspera::Schema::Registry::MY_SCHEMA_KEY)%>`.

Regenerate and verify:

```shell
bundle exec rake doc:prep
```

#### 4 — Update `CHANGELOG.md`

Add one bullet under `### New Features` (or `### Issues Fixed` / `### Breaking Changes`) in the current `.pre` section at the top of `CHANGELOG.md`.

Style rules:

- Entries are grouped by plugin: one first-level bullet per plugin, `` `ascli` `` (cross-cutting changes) first, then `` `config` ``, `` `mcp` ``, then the other plugins in alphabetical order.
- The entry is a second-level bullet under its plugin, prefixed with the command path inside the plugin, if any.
- Command path and argument names in backticks.
- One sentence per bullet; end without a period.

Example:

```markdown
* `config`:
  * `agents`: New commands `list`, `show <name>` and `parameters <name>` to discover available transfer agents, their short identifier and their configurable parameters
```

#### 5 — Static analysis

```shell
bundle exec rake tools:rubocop   # Ruby style guide
bundle exec rake tools:reek      # code smell detection
bundle exec rake tools:spell     # spelling (cspell)
bundle exec rake tools:codeql    # security (CodeQL, as GitHub code scanning)
```

In GitHub Actions, `tools:rubocop` (job `lint` of `.github/workflows/test.yml`, on changes of Ruby files), `tools:spell` (`.github/workflows/spell.yml`, on every push to `main` and every pull request) and CodeQL (`.github/workflows/codeql-analysis.yml`) run automatically.
Workflow `.github/workflows/audit.yml` checks the gems of `Gemfile` and of the gemspec, for all platforms, against the Ruby advisory database with `bundler-audit`: on changes of these files, and every Monday for new advisories.
`tools:reek` is not run in CI.

`tools:codeql` requires the `codeql` CLI (macOS: `brew install --cask codeql`), it downloads the query packs on first use.
It analyzes the tracked files, with their changes, for the languages of `.github/workflows/codeql-analysis.yml`, and fails if CodeQL reports any result.

Polynomial ReDoS in regular expressions is the most frequent finding.
Optional `pre-commit` hook `build/hooks/pre-commit-codeql` runs `tools:codeql` when the staged Ruby changes add a regular expression (regex literal, `%r`, `Regexp`, `=~`, `match`, `scan`, `gsub`, `sub`, `split`...).
It runs next to the other `pre-commit` hooks, register it once in the local git configuration:

```shell
git config --local hook.codeql.event pre-commit
git config --local hook.codeql.command 'sh build/hooks/pre-commit-codeql'
```

Environment variable `CODEQL_HOOK=always` forces the analysis, and `CODEQL_HOOK=skip` disables it.

Optional `pre-commit` hook `build/hooks/pre-commit-spell` runs `cspell` on the staged files only, with the same version (`cspell@10`) and configuration as the GitHub workflow `spell.yml`, so that a spelling error is found before the push.
It requires `npx` (Node.js).
Register it once in the local git configuration:

```shell
git config --local hook.spell.event pre-commit
git config --local hook.spell.command 'sh build/hooks/pre-commit-spell'
```

Environment variable `SPELL_HOOK=skip` disables it.

`cspell` (configuration: `.cspell.json`) does not check code in backticks, quoted strings without space (values, identifiers), command line options, and `%w[]`/`%i[]` arrays.
An unknown word that is a general term goes to a dictionary of folder `.cspell/`: `aspera.dict` (Aspera products and this project), `ruby.dict` (Ruby and gems), `tools.dict` (other tools and technical terms).
For test data, prefer names made of words (e.g. `test-file`, `bad-agent`): they need no exception.
A word specific to one file (column names, abbreviations, names imposed by a server) is an exception in that file:
on a single line, a trailing comment of `cspell` disables the check of that line (as in `lib/aspera/cli/plugins/base.rb`);
on several lines, an ignore comment of `cspell` at the top of the file lists the words (as in `lib/aspera/cli/plugins/node.rb`).

Fix any new offense introduced by your changes before committing.
Pre-existing offenses listed in `.rubocop_todo.yml` can be left as-is.

#### 6 — Full test suite

```shell
bundle exec rake test:run
```

All tests must pass (status `passed`) before opening a pull request.

## Architecture

The `aspera-cli` architecture is designed to be modular and extensible.

![Architecture](docs/architecture.svg)

### Structure Highlights

- **Entry Point**:

  `lib/aspera/cli/runner.rb` contains the core CLI startup logic.

- **Plugins**:

  Located in `lib/aspera/cli/plugins`, these extend CLI functionality and encapsulate specific features.

- **Transfer Agents**:

  Located in `lib/aspera/agent`, these components manage data transfer operations.

Detailed class diagrams are available in [docs/uml.png](docs/uml.png).

### Public plugin API

Plugins outside the gem (bundles of a plugin folder) use only the public plugin API: the elements of `lib/aspera/plugin_api.yaml`, whose documentation has the YARD tag `@api public`.
Their developer documentation `docs/PLUGIN_API.md` is generated from `docs/PLUGIN_API.erb.md`, this file and the documentation of the code: `bundle exec rake doc:plugin_api`.
The rest of the code is internal: it can change in any release.
A bundle declares the versions of the API that it works with, in field `engine` of its manifest (e.g. `~> 1.0`): `Cli::Info::PLUGIN_API_VERSION` (`MAJOR.MINOR`), apart from the gem version.

When an element of the public API changes, `spec/plugin_api_spec.rb` fails and tells the kind of change:

| Change | Version of the API |
| --- | --- |
| New element (tag `@api public` and entry in `plugin_api.yaml`), new optional parameter | `MINOR + 1` |
| Element removed, renamed, or parameter changed or added as mandatory | `MAJOR + 1`, unless the old form is kept |

- Prefer keeping the old form: a deprecated element stays until the next `MAJOR`, with a warning (`Cli::Deprecation`).
- Change `PLUGIN_API_VERSION` in `lib/aspera/cli/info.rb`, then write the parameters and the version of the code in the file: `PLUGIN_API_UPDATE=1 bundle exec rspec spec/plugin_api_spec.rb`.
- A public class or module (tag on the class): all its public methods are elements.
- `spec/plugin_api_contract_spec.rb` runs a bundle outside the gem (`spec/fixtures/plugin_api/api_contract`) that uses the API as an external plugin does: extend it for a new element.
- Specs of a bundle outside the gem: folder `spec/` of the bundle, written with the test kit `Cli::TestKit` (`require 'aspera/cli/test_kit'`: commands run in the process of the spec, HTTP requests answered by the spec).
  `bundle exec rake test:plugins[<FOLDER>]` runs those of the bundles of a plugin folder with the code of this repository, e.g. those of the contract bundle (`spec/fixtures/plugin_api`, run by `spec/test_kit_spec.rb`, not with the specs of the gem: `.rspec`).

## Ruby Environment

`aspera-cli` is built with Ruby.
You can manage your Ruby installation using your preferred tool (e.g., `rbenv`, `rvm`, or a system package manager).

To start with a clean state, remove all installed gems and `Gemfile.lock`, then install the gems again:

```shell
bundle exec rake tools:clean_gems
bundle install
```

> [!WARNING]
> This removes all the gems of the current Ruby, including those used by other projects.

If `rake` does not start because `Gemfile.lock` does not match the installed gems (e.g. `You have already activated ...`), first delete `Gemfile.lock`, and run `bundle install` if gems are missing.

> [!TIP]
> This is particularly useful when testing across different Ruby versions or preparing for a new release.

## Toolchain

The build system is powered by Ruby's `rake`.

### Environment Configuration

The following environment variables and macros control specific build behaviors:

| Environment variable       | Contents         | Description                                                              |
|----------------------------|------------------|--------------------------------------------------------------------------|
| `ASPERA_CLI_TEST_CONF_URL` | URL              | URL for the configuration file containing secrets for tests.             |
| `LOG_SECRETS`              | `yes`/`no`       | Toggles the logging of secrets in `rake` tasks.                          |
| `LOG_LEVEL`                | `debug`, ...     | Sets the logging verbosity for `rake` tasks.                             |
| `ENABLE_COVERAGE`          | set/unset        | Enables test coverage analysis when defined.                             |
| `SIGNING_KEY`              | File path or PEM | Path to the signing key file, or PEM content (starts with `-----BEGIN`). |
| `DRY_RUN`                  | `1`              | Simulates execution without performing actual operations (`git`, `gh`).  |
| `DEBUG`                    | `1`              | Shows stack trace on errors during documentation generation.             |

These values can be set as standard environment variables or passed directly to the `rake` command.

> [!NOTE]
> `ASPERA_CLI_TEST_CONF_URL` is typically defined in your shell profile for development, while others are usually for ad-hoc command-line use.

To run the CLI directly from your source directory, add the following to your shell profile (adjust the path as necessary):

```shell
dev_ascli=$HOME/github/aspera-cli
export PATH=$dev_ascli/bin:$PATH
export RUBYLIB=$dev_ascli/lib:$RUBYLIB
```

### Documentation

The PDF manual is generated from `docs/README.md` by [gfm2pdf-toolchain](https://github.com/laurent-martin/gfm2pdf-toolchain) (version 1.1 or later 1.x), with `pandoc` and LuaLaTeX.
Clone it, and set the environment variable `GFM2PDF_HOME` to its folder (only the `doc` tasks need it):

```shell
git clone https://github.com/laurent-martin/gfm2pdf-toolchain.git
export GFM2PDF_HOME=$PWD/gfm2pdf-toolchain
```

See its `README.md` for the tools it requires.

- The look of the PDF manual (cover, fonts) comes from the theme `build/doc/pdf_theme`, also used by other IBM Aspera projects (`GFM2PDF_THEME`); the `doc` tasks select it themselves.
- Options of the PDF manual: comment `<!-- gfm2pdf` in `docs/README.erb.md` (subtitle, author), and `docs/README.gfm2pdf.yaml` (page after the cover: `docs/README.preface.tex`).
- draw.io diagrams of the manual (`docs/*.drawio`): their images (SVG for GitHub, PDF for the PDF manual) are committed, export them again with `rake doc:diagrams` (requires draw.io desktop).
  The diagram of the dependencies between plugin bundles (`docs/plugin-dependencies.drawio`) is generated from their manifests by `rake doc:plugin_dependencies` (requires Graphviz `dot`): run it when a bundle or a field `depends` changes; a spec checks it.

The project utilizes the **IBM Plex font**.
Installation instructions can be found at [IBM Plex](https://www.ibm.com/plex/).

On macOS, install `lualatex` and required packages via Homebrew:

```shell
brew install texlive
```

If using an alternative installation method, ensure the following packages are present:

```shell
tlmgr update --self
tlmgr install fvextra selnolig lualatex-math
```

- Validate URLs during generation with:

  ```shell
  rake doc:check_links
  ```

- Debug the generation process: `DEBUG=1`.

- Build the documentation:

  ```shell
  rake doc:build
  ```

## Test Environment

Detailed testing information can be found in [tests/README.md](tests/README.md).

## Build

To build an unsigned gem:

```shell
bundle install
bundle exec rake unsigned
```

To exclude optional gems from the installation:

```shell
bundle config set without optional
```

### Signed gem

Generating a signed gem requires a **private key**, specified via the `SIGNING_KEY` environment variable.
The gem is signed using the public certificate in `certs` and the **private key**.

```shell
bundle exec rake SIGNING_KEY=/path/to/vault/gem-private_key.pem
```

For more details, see [certs/README.md](certs/README.md).

### gRPC stubs for Transfer SDK

To update the stubs:

```shell
bundle exec rake tools:grpc
```

This task downloads the latest `.proto` files and compiles them into the Ruby source files included in the repository.

## Container image build

Refer to the [Container build guide](./container/README.md).

## Single executable build

Refer to the [Executable build guide](build/binary/README.md).

To list related `rake` tasks:

```shell
bundle exec rake -T ^binary:
```

## Release

### Branching Strategy

This project maintains a single `main` branch.
During development, the version in `lib/aspera/cli/version.rb` includes a `.pre` suffix (e.g., `x.y.z.pre`).

The workflow `Nightly Gem` (`.github/workflows/nightly.yml`) builds the unsigned gem of `main` every day it changes, or when started manually from the GitHub Actions UI.
Its version is `x.y.z.pre.N`, where `N` is the number of commits of `main`.
It attaches the gem as `aspera-cli-nightly.gem` to the pre-release `nightly`, and moves the tag `nightly` to the commit built.

Contributions are handled as follows:

- **Direct commits** to `main`: Permitted for minor changes.

- **Feature branches**: Required for significant changes via pull requests.

### Pre-Release Checklist

Before a new release, ensure the following:

- **Start with clean gems** (see [Ruby Environment](#ruby-environment)), before the tests: `Gemfile.lock` is not in the repository, so this tests with the latest compatible versions, those that users get:

  ```shell
  bundle exec rake tools:clean_gems
  bundle install
  ```

- **Check the Transfer SDK (`transferd`)**, before the tests: all versions published by IBM are in `docs/sdk_location.yaml`, and the version installed by default (`Aspera::Cli::Info::SDK_VERSION`) is the latest:

  ```shell
  bundle exec rake tools:check_sdk
  ```

  If it is not up to date, `bundle exec rake tools:update_sdk` gets the download links and updates both. Then read the [release notes](https://developer.ibm.com/apis/catalog/aspera--aspera-transfer-sdk/Release+notes) of the new version (breaking changes), update `CHANGELOG.md`, and pass the tests with it.

- **Pass all tests**:

  ```shell
  bundle exec rake test:run
  ```

- **Verify container builds** (using the local gem):

  ```shell
  bundle exec rake container:build'[local]'
  bundle exec rake container:test
  ```

- **Check documentation links**:

  ```shell
  bundle exec rake doc:check_links
  ```

- **Review `CHANGELOG.md`**: the section of the version is the text of the GitHub release, written for users.
  - **Highlights** (minor and major versions): at the top of the section, a list `Highlights:` of the main changes, then, if any, a paragraph in bold on the breaking changes (see 4.29.0).
  - **Issues Fixed**: only bugs that users of the last release could meet. A fix of a feature new in this version is not listed: check the code of the last tag (e.g. `git grep <NAME> v<LAST_VERSION> -- lib`).
  - **Internal changes** (code layout, class renames for library use, build, tests): one short entry, or nothing when users see no change.

- **Check release procedure**:

  ```shell
  bundle exec rake release:run DRY_RUN=1
  git restore lib/aspera/cli/version.rb CHANGELOG.md docs/README.md
  ```

- **Build and test all files of the release** on GitHub, from the pushed commit to release: workflow **New Release on GitHub** with **dry_run** checked, or:

  ```shell
  gh workflow run release.yml --ref main -f dry_run=true
  ```

  It checks that the token of the release (secret `RELEASE_TOKEN`) can push, runs the release procedure in the environment of the real one, then builds and tests each file from the gem made there: PDF manual, gem, gem pack, Linux executable, Linux and Windows portable packages, Chocolatey package, container image and `server.json`.
  Nothing is published: no commit, tag, release, nor push to RubyGems, Chocolatey, Docker Hub or the MCP Registry. The files are artifacts of the run. The gem is not signed.
  All jobs must pass before the release. A commit pushed after it requires another trial, unless it changes only documentation.

### Automated Release Process

Releases are managed through the GitHub Actions UI via the **New Release on GitHub** workflow (`.github/workflows/release.yml`).

1. Navigate to **Actions** > **New Release on GitHub**
2. Select **Run workflow**
3. (Optionally) Specify:
   - **Release version**: Defaults to the current `version.rb` value (minus the `.pre` suffix).

     e.g. current `a.b.c.pre` &rarr; `a.b.c`.
   - **Next development version**: Defaults to an incremented minor version with the `.pre` suffix.

     e.g. release `a.b.c` &rarr; `a.(b+1).0.pre`.
4. Click **Run workflow**

The automated workflow performs the following:

1. Updates `version.rb` to the release version
2. Rebuilds all documentation (PDF and Markdown)
3. Commits the changes
4. Creates and pushes the release tag
5. Triggers the `deploy` workflow to publish to [rubygems.org](https://rubygems.org/gems/aspera-cli)
6. Creates the GitHub release with the PDF manual, the gem and the gem pack
7. Triggers the `packages` workflow (`.github/workflows/packages.yml`), which builds and tests the Linux single executable and the Windows portable package, and attaches them to the release.
   It can also be run manually for an existing release.
8. Increments `version.rb` to the next development version.
9. Commits and pushes the version bump to `main`.

### Manual Release Process (Alternative)

If necessary, you can mirror the automated process manually:

- Update the version in `lib/aspera/cli/version.rb` (remove `.pre` suffix)

- Build the PDF manual:

  ```shell
  bundle exec rake doc:build
  ```

- Build the signed gem:

  ```shell
  bundle exec rake SIGNING_KEY=/path/to/vault/gem-private_key.pem
  ```

- Tag the release and push to GitHub:

  ```shell
  bundle exec rake release_tag
  ```

  This triggers the `.github/workflows/deploy.yml` action to publish to RubyGems.
  It authenticates with the RubyGems API key in the repository secret `RUBYGEMS_API_KEY` (scope `push rubygem`; the workflow `yank-gem-version.yml` uses the same secret, scope `yank rubygem`).

- Update `version.rb` to the next `.pre` development version.
