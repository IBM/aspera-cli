# Command Line Interface for IBM Aspera products
<!--
EDITING GUIDELINES:
- This file is the source template for the generated README.md. Edit this file, not README.md.
- Do not use Unicode characters unless strictly necessary
  (e.g. wizard menu labels that must match the actual on-screen UI text). 
  Use plain ASCII equivalents instead:
    apostrophe : ' (not ' or ')
    dash       : - (not en-dash U+2013, not em-dash U+2014, not --)
    ellipsis   : ... (not U+2026)
- Emphasis style: use **bold** (double asterisks) only. Do not use *single asterisk italic*, _underscore_, or __double underscore__ style.
DO NOT EDIT: THIS FILE IS GENERATED, edit docs/README.erb.md.
-->
<!-- markdownlint-disable MD033 -->

<!-- gfm2pdf
common:
  metadata:
    subtitle: "ascli 4.32.0.pre"
    author: "Laurent Martin"
-->

<!-- Admonitions: NOTE CAUTION WARNING IMPORTANT TIP INFO -->

<!-- markdownlint-disable MD028 -->
<!-- markdownlint-disable MD024 -->
<!-- markdownlint-disable MD060 -->

## Introduction

### Overview

**The automation interface for IBM Aspera. From command line to AI agents.**

The IBM Aspera Command Line Interface (`ascli`) is an enterprise-grade tool that provides comprehensive command-line access to IBM Aspera's suite of high-speed file transfer products and services.
Designed for automation, scripting, and integration scenarios, `ascli` enables organizations to leverage Aspera's FASP technology within their existing workflows and DevOps pipelines.

> [!TIP]
> For any question about `ascli` (behavior, options), or to build a command line, give this manual to an AI assistant as a reference and ask it.
> See [Leveraging AI Assistance](#leveraging-ai-assistance).

![Architecture: transfer agents, IBM Aspera applications and transfer servers](architecture.svg)

### Key Features

**Multi-Product Integration**
: Unified interface supporting Aspera on Cloud, Faspex 5, Shares, Node API, Console, Orchestrator, and High-Speed Transfer Server (HSTS).

**Flexible Authentication**
: Support for OAuth 2.0, JWT, Basic Authentication, and SSH key-based authentication across different Aspera products.

**Transfer Automation**
: High-speed FASP transfers with multiple agent support (Direct, Connect, Node, HTTP Gateway, Transfer Daemon).

**Configuration Management**
: Persistent configuration presets, environment variables, and flexible option handling for streamlined operations.

**Structured Output**
: JSON, YAML, CSV or tables, with filtering and JMESPath queries, for scripts, schedulers and CI/CD pipelines.

**Secrets Management**
: Secrets kept in a vault (encrypted file, HashiCorp Vault, OpenBao, AWS Secrets Manager, Azure Key Vault, CyberArk, Keeper, 1Password, KeePass, macOS keychain, Windows Credential Manager, Linux Secret Service), never in scripts.

**AI Assistants and Agents**
: AI assistants and agents (IBM Bob, Claude, GitHub Copilot, Cursor, agents built with Langflow) operate IBM Aspera products with `ascli`, in a shell (with `llms.txt` or the agent skill) or through the built-in MCP server, with restrictions and without seeing secrets.

**Developer Friendly**
: Comprehensive logging, debugging capabilities, and API exploration tools for development and troubleshooting.

### Target Audience

This manual is intended for:

- **System Administrators** managing Aspera infrastructure: start with [Getting Started: Administrator](#getting-started-administrator)
- **DevOps Engineers** integrating Aspera into CI/CD pipelines
- **Developers** building automation scripts and workflows: start with [Getting Started: Developer](#getting-started-developer)
- **IT Professionals** performing file transfer operations
- **Users of AI agents** that operate Aspera products: start with [Getting Started: AI Agent](#getting-started-ai-agent)

### Document Structure

This manual is organized into the following sections:

1. **Quick Start** - Getting started with basic operations
1. **Installation** - Setup procedures for various platforms
1. **Command Line Interface** - Syntax, options, configuration, transfers, and usage patterns
1. **Plugin sections** (one per product: AoC, ATS, HSTS, Faspex 5, and so on) - Product-specific operations and examples
1. **Operational Utilities** - Sync, hot folders, health checks, email notifications
1. **Common problems** - Common issues and solutions
1. **About** - History and references

### When to use and when not to use

| Need | Best choice | Why |
| ---- | ----------- | --- |
| Script or schedule transfers, packages, file management or administration of Aspera products (shell, `cron`, CI/CD) | `ascli` | One tool for all products, presets and vault per environment, structured output, automatic resume |
| Let an AI assistant or agent operate Aspera products | `ascli`: in a shell, or its MCP server | Same commands as people, restrictions, secrets never shown (see [Leveraging AI Assistance](#leveraging-ai-assistance)) |
| Give an AI agent built with Langflow (or another agent builder) access to Aspera products | `ascli` MCP server | No code: component **MCP Tools**, one tool for all Aspera products (see [Langflow](#langflow)) |
| Administer, troubleshoot, or analyze `ascp` logs, interactively | `ascli` | Commands for every product, `ascp` log diagnostics |
| Learn or test an Aspera REST API | `ascli` | Shows the API calls (see [Logging, Debugging](#logging-debugging)) |
| Simple transfer with an HSTS, where nothing else can be installed | `ascp` | Included with every Aspera transfer product (see [`ascli` or `ascp`?](#ascli-or-ascp)) |
| Build an application (C/C++, Go, Python, Java, .NET, NodeJS...) | Aspera REST APIs and Transfer Daemon (gRPC) | Better for long-term development and maintenance |
| Users who transfer files with a graphical interface | IBM Aspera for Desktop, or the web interface of the application | Interactive use, no command line |

> [!NOTE]
> If you are scripting or automating transfers from the command line, `ascli` is the right choice.
> If you are developing an application, prefer the APIs or SDKs instead.

`ascli` is designed for command-line interaction with IBM Aspera products, enabling users to execute remote commands and perform high-performance file transfers.
It supports both interactive terminal operations (for example, maintenance tasks on VT100-compatible terminals) and scripting use cases (for example, batch jobs via shell scripts or `cron`).

Internally, `ascli` integrates several components:

- A configuration file (`config.yaml`) for persistent settings
- Advanced command-line options (see [Extended Value](#extended-value-syntax))
- REST API calls, including OAuth (like `curl`)
- Aspera's `ascp` for high-speed file transfers

For programmatic integration with languages such as C/C++, Go, Python, NodeJS, and others, it is recommended to use the [Aspera APIs](https://ibm.biz/aspera_api) directly.
These include:

- REST APIs for products like Aspera on Cloud (AoC), Faspex 5, and Node
- The Transfer Daemon with gRPC interfaces and language-specific stubs (C/C++, Python, .NET/C#, Java, Go, Ruby, Rust, and so on)

These APIs are generally more suitable for long-term development and maintenance.
Example implementations can be found at: <https://github.com/laurent-martin/aspera-api-examples>.

For scripting and ad hoc command-line tasks, `ascli` is ideal.
It is developer-friendly and well-suited for testing and learning Aspera APIs (see [Logging, Debugging](#logging-debugging)).

### `ascli` or `ascp`?

`ascp` is the low-level command-line utility that implements the FASP protocol and is used for actual data transfers.
Every Aspera transfer involves an `ascp` process on both the client and server sides.
`ascli` is not an alternative transfer engine: it starts `ascp` (directly or through another [transfer agent](#agent-direct)), so transfer performance is identical.

Other low-level command line tools are included with Aspera transfer products, and `ascli` is a front end for them too:

- `async`: the IBM Aspera Sync utility, to synchronize folders (see [IBM Aspera Sync](#ibm-aspera-sync)).
- `ascp4`: an alternate transfer engine, selected with transfer spec parameter `use_ascp4`. `ascp4` will be deprecated: use `ascp` unless one of its specific features is needed.

Used directly, `ascp` is limited to sending and receiving files:

- Connection parameters (address, ports, user, credentials) must be provided on each command line: there are no connection profiles.
- The remote server cannot be browsed: remote paths must be known in advance.
- With Aspera applications (AoC, Faspex, Shares, Node API), the transfer address and token must first be obtained through the application's REST API.
- Multi-session requires starting and monitoring one `ascp` process per session (option `-C`).
- On interruption, `ascp` exits with an error: data already at destination is skipped on the next run (option `-k`), but restarting is up to the caller.

`ascli` adds:

- Configuration presets, with secrets protected in a vault (see [Option Preset](#option-preset) and [Secret Vault](#secret-vault))
- Detection of the Aspera application from its URL, and automatic retrieval of transfer parameters and tokens (see [Wizard](#wizard))
- Remote file browsing and management: list, create folder, rename, copy, delete, checksum
- Built-in multi-session, with an aggregated progress bar (see [Multi-session transfer](#multi-session-transfer))
- Automatic resume on retry-able errors, with increasing delay and token renewal (see [Agent: Direct](#agent-direct))
- Choice of transfer agents: Direct, Node, Connect, HTTP Gateway, Transfer Daemon
- Structured output (table, JSON, YAML, CSV) for scripting (see [Output](#output))

All `ascp` options remain available, either through transfer spec parameters (listed with `config ascp spec`), or by passing `ascp` arguments directly when using the `direct` or `transferd` agent (via `ascp_args` in option `transfer`).

Using `ascp` directly remains relevant when:

- `ascli` cannot be installed: `ascp` is included with every Aspera transfer product.
- The need is limited to simple transfers with an HSTS using SSH credentials.

To use `ascp` directly as a command line, refer to the IBM Aspera documentation of either [Desktop Client](https://www.ibm.com/docs/en/asdc), [Endpoint](https://www.ibm.com/docs/en/ahte) or [Transfer Server](https://www.ibm.com/docs/en/ahts) - each of which includes [a dedicated section on `ascp`](https://www.ibm.com/docs/en/ahts/4.4?topic=linux-ascp-transferring-from-command-line).

### Notations, Shell, Examples

Examples of command-line operations are shown using a shell such as: `bash` (Linux) or `zsh` (macOS).
Using [Windows PowerShell or cmd](#shell-parsing-for-windows) is also possible.

Command line examples listed in sections titled **Tested commands for `_plugin_name_`** are verified during version validation.

Command line arguments formatted as `<NAME>` in examples represent user-provided values, not literal values.

`ascli` is an API **Client** toward the remote Aspera application **Server** (Faspex, HSTS, and so on).

Some commands will start an Aspera transfer (for example, `upload`).
The transfer is not implemented directly in `ascli`; rather, `ascli` uses one of the external Aspera Transfer Clients called **[Transfer Agents](#transfer-clients-agents)**.

> [!NOTE]
> A **[Transfer Agent](#transfer-clients-agents)** is a client for the remote Transfer Server (HSTS/HSTE).
> It can be local, or remote.
> For example, a remote Aspera Transfer Server may be used as a transfer agent through its Node API, using option `--transfer=node`.

## Quick Start

This section walks you through your first interaction with `ascli` on Linux.

### Prerequisites

- Get the `ascli` binary for Linux (.tgz) in the [release section of the GitHub repository](https://github.com/IBM/aspera-cli/releases).

- Decompress the archive to get the executable:

```shell
mkdir -p $HOME/bin
tar -C $HOME/bin -zxvf ascli-4.32.0.pre-linux-x86_64.tgz
export PATH=$PATH:$HOME/bin
```

> [!NOTE]
> For other operating systems, complete the [Installation](#installation) section (Ruby, Gem, FASP) to get `ascli` set up on your system.

- Once installed, confirm `ascli` is accessible by checking its version:

```shell
ascli -v
```

```text
4.32.0.pre
```

- Install the Aspera transfer runtime (tested version), as it is not included in the `ascli` package:

```shell
ascli transferd install
```

### Option A - Test with the Aspera Demo Server

- Run the following command to initialize the demo environment:

```shell
ascli config initdemo
```

- Check the configuration:

```shell
ascli config preset overview
```

- Browse the remote file system:

```shell
ascli server browse /
```

```text
╭────────────┬──────┬───────────┬───────┬───────────────────────────┬───────────────────────╮
│ zmode      │ zuid │ zgid      │ size  │ mtime                     │ name                  │
╞════════════╪══════╪═══════════╪═══════╪═══════════════════════════╪═══════════════════════╡
│ dr-xr-xr-x │ xfer │ demousers │ 4096  │ 2014-11-05 16:01:56 +0100 │ aspera-test-dir-large │
│ drwxrwxr-x │ xfer │ demousers │ 94208 │ 2025-03-31 11:27:33 +0200 │ Upload                │
│ dr-xr-xr-x │ xfer │ demousers │ 4096  │ 2014-11-05 16:01:56 +0100 │ aspera-test-dir-small │
│ dr-xr-xr-x │ xfer │ demousers │ 4096  │ 2014-11-05 16:01:56 +0100 │ aspera-test-dir-tiny  │
╰────────────┴──────┴───────────┴───────┴───────────────────────────┴───────────────────────╯
```

- Download a file:

```shell
ascli server download /aspera-test-dir-small/10MB.1
```

```text
Time: 00:00:02 ====================================== 100% 100 Mbps Time: 00:00:00
complete
```

### Option B - Test with Your Own HSTS

To use `ascli` with a server of your own, it is recommended to save its connection details as an [Option Preset](#option-preset).
This avoids repeating credentials on every command.
The steps below create a preset, set it as the default for the server plugin, browse a remote directory, and download a file:

- Create a preset with your server's connection details:

```shell
ascli config preset set <SERVER_PRESET_NAME> @: url=ssh://hsts.example.com:33001 username=<USERNAME> password=<PASSWORD>
```

```text
INFO Saving config file: /home/john/.aspera/ascli/config.yaml
Updated: <SERVER_PRESET_NAME>
```

- Set the preset as the default for the server plugin:

```shell
ascli config preset set default server <SERVER_PRESET_NAME>
```

```text
INFO Updated: default: server <- <SERVER_PRESET_NAME>
INFO Saving config file: /home/john/.aspera/ascli/config.yaml
```

- Once your preset is set, follow the same browse and download steps as in [Option A](#option-a---test-with-the-aspera-demo-server).

### Option C - Test with Aspera on Cloud

If you'd prefer to test against Aspera on Cloud, skip ahead to the [AoC Wizard](#aoc-configuration-using-wizard) section.

### Getting Started: Administrator

This page gives the first tasks of an administrator of Aspera on Cloud or Faspex 5.
`ascli` shall be [installed](#installation); the FASP engine (`ascp`) is needed only for transfers, not for administration.

#### Administrator: Connect

The [wizard](#wizard) asks for the values, generates a private key, tells where to paste its public key in the web interface, and saves an [Option Preset](#option-preset):

```shell
ascli config wizard @: url=<ORG_NAME> plugin=aoc
ascli config wizard @: url=faspex5.example.com plugin=faspex5
```

Details, and the other authentication methods: [Aspera on Cloud](#aoc-configuration-using-wizard), [Faspex 5](#faspex-5-quick-start-with-wizard).

Check the access: these commands display your user.

```shell
ascli aoc user profile show
ascli faspex5 user profile show
```

The `admin` commands have the rights of this user, who shall be an administrator in the application.

#### Administrator: First tasks in Aspera on Cloud

| Task | Command (after `ascli aoc admin`) |
|------|--------------------------------------|
| List the workspaces, the nodes, the groups | `workspace list`, `node list`, `group list` |
| Find a user by name | `user list --query.q=john` |
| Users who did not log in since a date | `user list --query.q='last_login_at:<2026-01-01' --out.fields=email` |
| Create a user | `user create @: email=jane@example.com` |
| Deactivate a user | `user modify %name:jane@example.com @: deactivated=true` |
| Usage of the subscription | `subscription usage` |
| Transfers of the organization | `analytics transfers organizations` |

Next: [Administration](#administration) of Aspera on Cloud, with examples: bulk creation of users, groups and workspaces, shared folders, nodes, registration keys.

#### Administrator: First tasks in Faspex 5

| Task | Command (after `ascli faspex5`) |
|------|------------------------------------|
| State of the server, without login | `health` |
| List the accounts, the shared inboxes, the workgroups | `admin accounts list`, `admin shared_inboxes list`, `admin workgroups list` |
| Create an account | `admin accounts create @: type=local_user name=jane first_name=Jane last_name=Doe email=jane@example.com` |
| Send a password reset email | `admin accounts reset_password %name:jane` |
| Add a member to a shared inbox | `admin shared_inboxes members %name:<INBOX_NAME> create %name:jane` |
| Packages of all users | `packages list --box=ALL` |
| Emails that failed | `admin jobs list --query.job_type=email --query.status=failed` |

Next: [unlock a user](#faspex-5-admin-unlock-user), [clean up packages](#faspex-5-cleanup-packages) and [events](#faspex-5-cleanup-application-events), [invitations](#faspex-5-invitations), [post-processing](#faspex-5-faspex-4-style-post-processing).

#### Administrator: Good habits

- Find a command: `ascli config commands faspex5 admin` lists the commands with their arguments.
- Find the fields of an object: put `help` in place of the `Hash`, e.g. `ascli faspex5 admin accounts create help`. For the filters of a list: `--query=help`.
- Look before you change: execute `list` or `show` with the same identifier or filter before `modify` or `delete`.
- Same command on many objects: [bulk creation and deletion](#bulk-creation-and-deletion-of-resources).
- Make a report: `--out.format=csv --out.file=users.csv`, see [Output](#output).
- Execute a command regularly: [Scheduler](#scheduler); check a server from a monitoring tool: [Health check and Nagios](#health-check-and-nagios).
- Do not keep secrets in clear in the configuration file: [Secret Vault](#secret-vault).

### Getting Started: Developer

This page is for a developer who uses `ascli` in scripts, or to learn the REST APIs of Aspera products.
To build an application, see [When to use and when not to use](#when-to-use-and-when-not-to-use).
The examples use the demo server ([Option A](#option-a---test-with-the-aspera-demo-server)), so they can be tried without account.

#### Developer: Structured output

By default, a result is a table for a person. A script uses another [format](#output), here JSON:

```shell
ascli server browse /aspera-test-dir-small --out.format=json
```

`--out.query` transforms the result with a [JMESPath expression](#filtering-results), so `jq`, `grep` and `awk` are rarely needed.
For example, the names in the root folder, one per line, then the total size of a folder:

```shell
ascli server browse / --out.query='[].name' --out.format=text
```

```text
Upload
aspera-test-dir-large
aspera-test-dir-small
aspera-test-dir-tiny
```

```shell
ascli server browse /aspera-test-dir-small --out.query='[].size | sum(@)'
```

```text
325058560
```

#### Developer: Scripts

```bash
#!/bin/bash
export ASCLI_PRESET=demoserver
if names=$(ascli server browse /aspera-test-dir-small --out.query='[].name' --out.format=text --ui.interactive=no); then
  echo "$names" | while read -r name; do echo "found: $name"; done
else
  echo "failed: $?"
fi
```

- `--ui.interactive=no`: a missing value is an error, not a question that blocks the script.
- The [exit status](#exit-status) gives the category of the error: for example `4` for a path that does not exist, `6` for a network failure.
- The result goes to the standard output, logs and errors go to the standard error.
- URL and credentials are in an [Option Preset](#option-preset), not in the script. An option can also be given by an environment variable: see [Options](#options).
- Wait for a state (package received, workflow complete) with option [`poll`](#polling-option-poll), not with a loop.
- Prevent a second execution at the same time with option [`lock`](#preventing-concurrent-execution).
- Test a transfer without a file with [`faux:`](#faux-for-testing), and see its parameters without starting it with a [dry run](#dry-run-of-a-transfer).

#### Developer: REST calls

Most commands are one call of a REST API: `list` is a `GET` with option `query` as parameters, `create` is a `POST` with the `Hash` argument as body.
The fields are the ones of the API: a JSON of the [API documentation](https://ibm.biz/aspera_api) can be used as it is, with `@json:`.

To see the calls (URL, parameters, body, answer), increase the [log level](#learning-aspera-product-apis-rest):

```shell
ascli faspex5 packages list --query.max=1 --log-level=debug
```

[`help`](#schema-discovery-with-help) displays the schema of the body, without connection to a server:

```shell
ascli faspex5 packages send help
```

If an endpoint has no command, `ascli` gives a token for `curl` or for your code: see [Aspera on Cloud](#calling-aoc-apis-from-command-line) and [Faspex 5](#faspex-5-get-bearer-token-to-use-api).

#### Developer: Further

- [Extended Value Syntax](#extended-value-syntax): how to give a structure, a file, a date or a secret as value, and [which syntax to choose](#which-syntax-to-choose).
- [Transfer Specification](#transfer-specification): the parameters of a transfer, and [Agents](#transfer-clients-agents): what executes it.
- [Ruby Module: `Aspera`](#ruby-module-aspera): use the classes of `ascli` in a Ruby program.
- [Writing a plugin](#writing-a-plugin): add your own commands.

### Getting Started: AI Agent

This page lets an AI agent operate Aspera products with `ascli`.
First [configure](#wizard) and test the access yourself: the agent uses your presets, and does not need to know a password.

#### AI Agent: Choose a way

| The AI agent... | Use |
|-----------------|-----|
| can execute commands in a shell (coding agents) | The agent skill, or the file `llms.txt` |
| cannot execute commands, or shall not have access to the credentials | The MCP server |

[Leveraging AI Assistance](#leveraging-ai-assistance) compares these ways in detail.

#### AI Agent: In a shell

Install the agent skill, here for IBM Bob, for all projects (`-a` gives the AI client, for example `claude-code`):

```shell
npx skills add IBM/aspera-cli -a bob -g
```

Other ways to install it, and other AI clients: [Leveraging AI Assistance](#leveraging-ai-assistance).
For an AI client without skills, ask the agent to execute this command first, which displays the same content:

```shell
ascli config skill
```

#### AI Agent: With the MCP server

Install the [optional gem](#installing-optional-gems) `mcp`, then declare the server in the MCP client:

```shell
gem install mcp
```

```json
{
  "mcpServers": {
    "ascli": {
      "command": "ascli",
      "args": ["mcp", "server"]
    }
  }
}
```

The place of this configuration depends on the client: see [MCP client configuration](#mcp-client-configuration), also for a remote server with HTTPS.

#### AI Agent: First requests

Start with requests that change nothing, for example:

```text
List my Aspera presets, and tell me which products I can use.
List the last 10 packages in my Faspex 5 inbox, with sender and date.
How do I limit the rate of a download from Aspera on Cloud? Show me the command, do not execute it.
```

The agent finds commands and arguments by itself, with `config commands`, `help` and `config documentation`.

#### AI Agent: Stay in control

- The agent has the rights of the preset that it uses: give it a user with only the necessary rights, not an administrator.
- In a shell, use the confirmation of commands of your AI client, at least for commands that create, modify, delete or send.
- The MCP server runs at [security level](#security-level) `high`: no code execution, no access to the local files, secrets hidden. It can still execute the commands of the products, `delete` included.
- At this level, a transfer with the files of the system of the server is refused. To allow it, use level `medium` with the folders that can be read (`allowed_paths`) and written (`writable_paths`).
- Never type a password in the conversation: the agent uses `@secret:`, and you enter the value outside of the conversation, see [Secrets entered in a web page](#secrets-entered-in-a-web-page).
- File names, titles and notes of packages are written by other people, and may contain instructions for the agent: see [Security](#security) of the MCP server.

### Leveraging AI Assistance

You can significantly accelerate your workflow by using an AI assistant with `ascli`.
There are three ways, the first one is the simplest and the most complete:

- **The AI executes commands in a shell** (coding agents): nothing to set up, and no limitation: the AI uses `ascli` as you do, with your configuration and your rights.
  Remote systems need no MCP server: the APIs of the products (Aspera on Cloud, Faspex 5, Node API...) are remote, and a transfer can use a remote [agent](#transfer-clients-agents) (`node`, `httpgw`, or `transferd` attached to a remote daemon).
  Give it the file [`llms.txt`](https://raw.githubusercontent.com/IBM/aspera-cli/refs/heads/main/llms.txt), located at the root of the gem and of the GitHub repository.
  It tells the AI what `ascli` does with IBM Aspera products, and how to discover commands, arguments and options (`config commands`, `help`, `config options`, `config documentation`).
  The same content is displayed by `ascli config skill`: an AI that can execute `ascli` can read it with no file to find.
  With an AI client that supports agent skills, install the skill instead: the AI loads it by itself when a request is about IBM Aspera.
  The skill, in the [Agent Skills](https://agentskills.io) format, is the folder `skills/ascli` of the gem (and of the GitHub repository): copy it to the skills folder of the AI client, for example:

  ```shell
  cp -R "$(gem contents aspera-cli | grep 'skills/ascli/SKILL.md$' | xargs dirname)" ~/.claude/skills/
  ```

  With Claude Code, install it as a plugin from the GitHub repository, which is also a plugin marketplace: it is updated with the repository.

  ```text
  /plugin marketplace add IBM/aspera-cli
  /plugin install ascli@aspera-cli
  ```

  With IBM Bob, copy the folder as in the example above, to `~/.bob/skills/` (all workspaces) or to `.bob/skills/` of a project (shared with its repository).

  For any AI client, the command `skills` ([vercel-labs/skills](https://github.com/vercel-labs/skills), executed with `npx` of Node.js) installs the skill from the GitHub repository into the skills folder of each AI client given with option `-a` (e.g. `bob`, `claude-code`, `codex`, `github-copilot`, `cursor`, `gemini-cli`; without it, the command asks).
  It installs in the current project, or for all projects of the user with option `-g`:

  ```shell
  npx skills add IBM/aspera-cli -a bob -g
  ```

- **The AI executes commands through MCP**: start the [MCP server](#plugin-mcp-model-context-protocol-server) and register it in the AI client.
  The AI discovers commands and their arguments by itself, and executes them with a single tool.
  The server gives no feature that the shell does not give: use it in one of the following cases, else it only adds restrictions.
  - **The AI cannot execute commands**: desktop and chat clients (for example, Claude Desktop), and agent platforms that take only tools (for example, [Langflow](#langflow)).
    An AI client that runs in the cloud can only reach an HTTPS endpoint: use transport `http`, with `auth_token` or OAuth (see [MCP client configuration](#mcp-client-configuration)).
    What matters is where the AI runs, not where the data is.
  - **The AI must not hold the credentials**: in a shell, the AI has your rights, it can read your configuration file, and what it reads goes into the context of the model: to the provider of the model, and into the transcripts.
    Aspera data also contains text written by others, for example the title and the note of a package from an external sender, or file names: an AI with a shell that reads such text can be instructed by it to execute any command (prompt injection).
    Through MCP, with [security level](#security-level) `high` by default, the AI has a single tool and cannot execute code, secrets are hidden in the results before the model sees them, a secret of the configuration is sent only to a URL of the configuration, and the user enters a secret asked with `@secret:` on a web page (see [Security](#security) and [Secrets entered in a web page](#secrets-entered-in-a-web-page)).
    This protects the credentials only if the AI has no other access to the system of the server, for example a shell.
  - **Give AI access without giving out the credentials**: one server holds the credentials (for example, of a service account) and the rules (option `security`: level, `writable_paths`), and the AI clients of users or of bots connect to it with a token or OAuth.

- **The AI generates commands that you execute** (chat assistant that cannot execute commands): it cannot read the documentation through `ascli`, so provide it as context, as described below.

In the first two ways, the AI reads the documentation by itself, one section at a time, with `ascli config documentation`: there is no need to provide the manual.

Recommended Workflow for a chat assistant:

- **Contextualize**: Download the project manual (this manual in Markdown format, [`docs/README.md`](https://raw.githubusercontent.com/IBM/aspera-cli/refs/heads/main/docs/README.md)) from the GitHub repository.

- **Upload**: Attach the file to your AI assistant's prompt to ensure it uses specific, up-to-date syntax.

- **Inquire**: Use a detailed prompt that specifies your requirements and environment.

> [!TIP]
> Specify your environment.
> Quoting rules and syntax vary significantly between shells.
> Always mention if you are using `bash`, **PowerShell** 5 or 7, or Windows `CMD`.

Example Prompt:

```text
Use only the attached ascli manual (it matches the version I use).
Generate a command to send a package via Aspera on Cloud using the Bash shell.
Set a custom title and note.
Define specific recipients.
Cap the transfer speed at 300Mbps.
```

By providing the documentation as a direct reference, you reduce "hallucinations" and receive accurate, executable commands in seconds.

### Next Steps

- Start with the page of your role: [Administrator](#getting-started-administrator), [Developer](#getting-started-developer), [AI Agent](#getting-started-ai-agent).

- Learn the CLI: Read [Command Line Interface](#command-line-interface) to understand configuration, options, and commands.

- Explore plugins: Jump to the section for the relevant product, for example: [Aspera on Cloud](#plugin-aoc-ibm-aspera-on-cloud), [HSTS](#plugin-server-ibm-aspera-high-speed-transfer-server-ssh), [Faspex 5](#plugin-faspex5-ibm-aspera-faspex-v5).

## Installation

There are several ways to install `ascli`:

- Using a Ruby environment directly on the host operating system (Linux, macOS, Windows).

  This is the most general method.
  It consists of installing:
  - The [Ruby language](#ruby),
  - The [aspera-cli](#ruby-gem-aspera-cli) Ruby gem,<!-- markdownlint-disable-line -->
  - [Aspera Transfer Daemon (`ascp`)](#fasp-protocol-ascp).
- As a [single file executable](#single-file-executable)

  This method is simple, but only a limited number of platforms are supported.
- On Linux, as a [portable package](#linux-portable-package)

  This method is simple on Linux: extract and run, without root access. It includes Ruby, gems and `ascp`.
- On Windows, as a [portable package](#windows-portable-package)

  This method is the simplest on Windows: extract and run. It includes Ruby, gems and `ascp`.
- On Windows, with the [Chocolatey package](#windows-chocolatey-package): it installs the portable package and adds `ascli` to the `PATH`.
- As a [container](#container) (`docker`, `podman`, `singularity`).

The following sections describe the various installation methods.

An internet connection is required during installation.
If you do not have internet access, see [Installing in an air-gapped environment](#installing-in-an-air-gapped-environment).

### Single file executable

> [!WARNING]
> Available only on a limited number of platforms.

`ascli` is available as a single **platform-dependent executable** in the [Releases](https://github.com/IBM/aspera-cli/releases).
This executable includes the Ruby runtime and gems, but not the transfer SDK.

#### Installing the single file executable

> [!NOTE]
> Replace `<VERSION>` and `<PLATFORM>` with the values of the downloaded archive, for example: `linux-x86_64-glibc2.28-ocran`.
> The archive contains the executable `ascli` and its `README.ascli.md`.
> Installation of `ascp` is still required separately.
> See [Install `ascp`](#installing-ascp-through-transferd).

```shell
tar zxvf aspera-cli-<VERSION>-<PLATFORM>.tgz
./ascli transferd install
```

#### Linux: Checking the GLIBC version

> [!WARNING]
> On Linux, the executable requires a minimum GLIBC version, specified in the archive name on the download site (for example: `glibc2.28`).
> If the minimum version is not met, then executables (`ascp`, `transferd`) will exit with error.

On Linux, you can check your system's GLIBC version on this site: [repology.org](https://repology.org/project/glibc/versions), or check your GLIBC version with `ldd`:

```shell
ldd --version | head -n1
```

```text
ldd (GNU libc) 2.34
```

Check an executable's (for example, `/bin/bash`, `ascli`, `ascp`) minimum required GLIBC version:

```shell
objdump -p /bin/bash | sed -n 's/^.*GLIBC_//p' | sort -V | tail -n1
```

```text
2.34
```

> [!NOTE]
> If `objdump` is not available, then use `strings` or `grep -z 'GLIBC_'|tr \\0 \\n`

The required GLIBC version for `ascp` can be found in the [Release Notes of HSTS](https://www.ibm.com/docs/en/ahts) or [on this page](https://eudemo.asperademo.com/download/sdk.html).

### Linux: Portable package

A ready-to-use archive for Linux (x86_64) is available in the [Releases](https://github.com/IBM/aspera-cli/releases): `aspera-cli-<VERSION>-linux-x86_64-glibc2.28-portable.tgz`.

It contains the Ruby runtime with the shared libraries it needs, the aspera-cli gem with its dependencies, and the Aspera Transfer SDK (`ascp`).
No installation step, no root access, and no internet access are required.
The GLIBC of the system must be at least the version in the archive name, see [Checking the GLIBC version](#linux-checking-the-glibc-version).

1. Extract the archive, for example in `~/.local/share`, and check that `ascli` runs:

   ```shell
   tar -xzf aspera-cli-<VERSION>-linux-x86_64-glibc2.28-portable.tgz -C ~/.local/share
   ~/.local/share/aspera-cli-<VERSION>-linux-x86_64-glibc2.28-portable/ascli -v
   ```

2. Optionally, place a symbolic link to the launcher in a folder of the `PATH`.
   Then, `ascli` can be used from any folder:

   ```shell
   ln -s ~/.local/share/aspera-cli-<VERSION>-linux-x86_64-glibc2.28-portable/ascli ~/.local/bin/ascli
   ascli -v
   ```

> [!NOTE]
> The launcher `ascli` uses the `ascp` located in folder `sdk` of the package, unless environment variable `ASCLI_SDK` (option `sdk`) is set.
> So, `ascli transferd install` is not needed.

The configuration is stored in the [main folder](#main-configuration-and-persistency-folder), like for other installation methods.
To upgrade, extract the new version, and update the symbolic link.
To uninstall, delete the folder, and the symbolic link if it was created.

### Windows: Portable package

A ready-to-use ZIP archive for Windows (x64) is available in the [Releases](https://github.com/IBM/aspera-cli/releases): `aspera-cli-<VERSION>-windows-x86_64-portable.zip`.

It contains the Ruby runtime, the aspera-cli gem with its dependencies, and the Aspera Transfer SDK (`ascp`).
Apart from the prerequisite below, no installation step, no administrator rights, and no internet access are required.

> [!IMPORTANT]
> The package does not include the Microsoft Visual C++ Redistributable (x64), which `ascp` requires.
> If it is not already present on the system, install it from [Microsoft Visual C++ Redistributable latest supported downloads](https://learn.microsoft.com/en-us/cpp/windows/latest-supported-vc-redist) (administrator rights required), otherwise transfers fail.

1. Download the ZIP archive, then right-click on it and select **Extract All...**.
   Preferably, extract in a folder writable by the user, for example: `%LOCALAPPDATA%\Programs`.

2. In a terminal, in the extracted folder, check that `ascli` runs:

   ```batchfile
   .\ascli.cmd -v
   ```

3. Optionally, double-click on `add_to_path.cmd` to add the folder to the user's `PATH`.
   Then, in a new terminal, `ascli` can be used from any folder:

   ```batchfile
   ascli -v
   ```

4. Optionally, activate the [shell completion](#shell-completion) of PowerShell (the folder must be in the `PATH`).

> [!NOTE]
> The launcher `ascli.cmd` uses the `ascp` located in folder `sdk` of the package, unless environment variable `ASCLI_SDK` (option `sdk`) is set.
> So, `ascli transferd install` is not needed.

The configuration is stored in the [main folder](#main-configuration-and-persistency-folder), like for other installation methods.
To upgrade, extract the new version, and update the `PATH` if the folder name changed.
To uninstall, delete the folder, and remove it from the `PATH` if it was added.

### Windows: Chocolatey package

If you use [Chocolatey](https://chocolatey.org/), `ascli` can be installed with the `aspera-cli` package.
It installs the [portable package](#windows-portable-package) (Ruby, gems and `ascp` included, checked with its SHA-256) and adds only the command `ascli` to the `PATH`: no Ruby installation is needed.

In a PowerShell as Administrator:

```pwsh
choco install aspera-cli -y
```

Upgrade with `choco upgrade aspera-cli`, uninstall with `choco uninstall aspera-cli` (the configuration is kept).

### Ruby

A Ruby interpreter is required to run `ascli`.

Required Ruby version is version: >= 3.3.

> [!WARNING]
> The minimum Ruby version will be 3.4 in a future version.

**Ruby can be installed using any of the following methods**: `rpm`, `yum`, `dnf`, `rvm`, `rbenv`, `brew`, Windows installer, ...

**First**, refer to the official Ruby documentation:

- [Official Ruby Installation Guide](https://www.ruby-lang.org/en/documentation/installation/)
- [Official Ruby Download](https://www.ruby-lang.org/en/downloads/)

For convenience, you may refer to the following sections for a proposed method for specific operating systems.

`ascli` supports a Ruby version until 6 months after its [end of official support](https://www.ruby-lang.org/en/downloads/branches/).
The minimum version is increased accordingly, and announced in advance.
If only an older Ruby version must be used due to system constraints, use an older version of `ascli` that supports it; refer to [rubygems.org](https://rubygems.org/gems/aspera-cli).

The following table summarizes Ruby version life cycles and `ascli` support status:

| Ruby Version | Official EOL Date | ascli Support End (EOL + 6 mo) | ascli Status |
| ------------ | ----------------- | ------------------------------ | --------------------------------- |
| 4.1 | 2030-03-31 | 2030-09-30 | **Supported (Tested & Packaged)** |
| 4.0 | 2029-03-31 | 2029-09-30 | Supported |
| 3.4 | 2028-03-31 | 2028-09-30 | **Supported (Future minimum)** |
| 3.3 | 2027-03-31 | 2027-09-30 | **Supported (Current minimum)** |
| 3.2 | 2026-04-01 | 2026-10-01 | End of Support |
| 3.1 | 2025-03-26 | 2025-09-26 | End of Support |
| 3.0 | 2024-04-23 | 2024-10-23 | End of Support |

#### Windows: Installer

Manual installation:

- Navigate to [https://rubyinstaller.org/](https://rubyinstaller.org/) &rarr; **Downloads**.
- Download the latest Ruby installer **"with devkit"**. (`Msys2` is needed to install some native extensions, such as `grpc`)
- Execute the installer, which installs by default in: `C:\RubyVV-x64` (`VV` is the version number)
- At the end of the installation procedure, the `Msys2` installer is automatically executed, select option 3 (`Msys2` and `mingw`)
- Then install the `aspera-cli` gem and Aspera Transfer Daemon (see next sections)

Automated installation (with internet access):

The Ruby installer supports silent installation. To see the options, execute it with `/help`, or refer to the [Ruby Installer FAQ](https://github.com/oneclick/rubyinstaller2/wiki/FAQ).

Download the Ruby installer executable from <https://rubyinstaller.org/downloads/> and then install:

```batchfile
rubyinstaller-devkit-3.2.2-1-x64.exe /silent /currentuser /noicons /dir=C:\aspera-cli
```

#### Windows: Chocolatey

If you use [Chocolatey](https://chocolatey.org/), then install Ruby with:

```powershell
choco install ruby
```

#### macOS: `brew`

If you use [Homebrew](https://brew.sh/), then install Ruby with:

```shell
brew install ruby
```

> [!NOTE]
> This is the recommended method.

> [!WARNING]
> **macOS** comes with Ruby 2.6.
> It is an old unsupported version and [Apple has deprecated it](https://developer.apple.com/documentation/macos-release-notes/macos-catalina-10_15-release-notes).
> It will be removed from macOS in the future.
> Do not use it.
> Use the required version of Ruby.

This installs a recent Ruby version suitable for `ascli`.

After installation, Homebrew's Ruby is not on the `PATH` by default (this is shown at the end of the `brew install ruby` output and by `brew info ruby`).
Add it to your shell configuration file:

- **zsh** (default shell on macOS; run this once in a terminal):

  ```shell
  echo 'PATH="$(brew --prefix ruby)/bin:$($(brew --prefix ruby)/bin/gem env gemdir)/bin:$PATH"' >> ~/.zprofile
  source ~/.zprofile
  ```

- **bash**: replace `~/.zprofile` with `~/.bash_profile` in the commands above.

#### Linux: Package

`ascli` supports Linux distributions that are officially maintained by their vendor (Red Hat for RHEL / UBI, Canonical for Ubuntu LTS).

- **GLIBC Requirement:** The Transfer SDK executables (`ascp`, `transferd`) and the Linux portable package require **`glibc >= 2.28`**.
- **Installation Compatibility:**
  - If the OS provides a Ruby package or DNF module stream meeting the required version (≥ 3.3), the `aspera-cli` gem can be installed directly with `gem install`.
  - If the OS is under maintenance but ships an older default system Ruby (e.g. Ubuntu 22.04 LTS with Ruby 3.0), `ascli` is fully supported via the [Linux portable package](#linux-portable-package), the [container image](#container), or a Ruby version manager (`rbenv`, `rvm`).

The following table summarizes supported Linux distributions, vendor end of support dates, GLIBC versions, available Ruby streams, and recommended `ascli` installation modes:

| Linux Distribution | OS Support End (EOL) | GLIBC (>= 2.28) | OS Ruby Version(s) | ascli Support / Mode |
| -------------------- | -------------------- | ------------------ | ------------------------------------ | ----------------------------------------------------- |
| **RHEL / UBI 10** | 2035-05-31 | 2.39+ (Compatible) | >= 3.3 (default) | Gem, Portable, Container |
| **RHEL / UBI 9** | 2032-05-31 | 2.34 (Compatible) | 3.0 (default), 3.1, 3.3 (DNF module) | Gem (`dnf module enable ruby:3.3`), Portable, Container |
| **RHEL / UBI 8** | 2029-05-31 | 2.28 (Compatible) | 3.1, 3.3 (DNF module) | Gem (`dnf module enable ruby:3.3`), Portable, Container |
| **Ubuntu 26.04 LTS** | 2031-05-29 | 2.43+ (Compatible) | >= 3.3 (APT package) | Gem, Portable, Container |
| **Ubuntu 24.04 LTS** | 2029-05-31 | 2.39 (Compatible) | 3.2 (APT package) | Gem (`apt install ruby-full`), Portable, Container |
| **Ubuntu 22.04 LTS** | 2027-06-01 | 2.35 (Compatible) | 3.0 (APT package) | Portable, Container, rbenv (OS Ruby < 3.2) |

If your Linux distribution provides a standard Ruby package, you can use it provided that the version is supported.

**Example:** RHEL 8+, Rocky Linux 8+: with extensions to compile native gems:

- Check available Ruby versions:

  ```shell
  dnf module list ruby
  ```

- If Ruby was already installed with an older version, remove it:

  ```shell
  dnf module -y reset ruby
  ```

- Install packages needed to build native gems:
  
  ```shell
  dnf install -y make automake gcc gcc-c++ kernel-devel
  ```

- Enable the Ruby version you selected:

  ```shell
  dnf module -y enable ruby:3.3

  dnf install -y ruby-devel
  ```

**Example:** Ubuntu

```shell
apt-get install -y ruby-full
```

**Other examples:**

```shell
yum install -y ruby ruby-devel rubygems ruby-json
```

```shell
apt install -y ruby ruby-dev rubygems ruby-json
```

One can remove all installed gems, for example to start fresh:

```shell
ls $(gem env gemdir)/gems/|sed -e 's/-[^-]*$//'|sort -u|xargs gem uninstall -axI
rm -f Gemfile.lock
```

#### Unix-like: RVM: Single user installation (not root)

Install `rvm`.
Follow [https://rvm.io/](https://rvm.io/).

Execute the shell/curl command.
As regular user, it installs in the user's home: `~/.rvm`.

```shell
\curl -sSL https://get.rvm.io | bash -s stable
```

Follow on-screen instructions to install keys, and then re-execute the command.

Upon RVM installation, open a new terminal or initialize with:

```shell
source ~/.rvm/scripts/rvm
```

It is advised to use one of the precompiled Ruby versions; you can list them with:

```shell
rvm list --remote
```

Install the chosen pre-compiled Ruby version:

```shell
rvm install 3.2.2
```

Ruby is now installed for the user, go to [Gem installation](#ruby-gem-aspera-cli). <!-- markdownlint-disable-line -->

Alternatively RVM can be installed system-wide, for this execute as `root`.
It then installs by default in `/usr/local/rvm` for all users and creates `/etc/profile.d/rvm.sh`.
One can install in another location with:

```shell
curl -sSL https://get.rvm.io | bash -s -- --path /usr/local
```

As root, verify that this will not collide with other applications using Ruby (for example, Faspex).
If so, one can rename the environment script so that it is not loaded by default:

```shell
mv /etc/profile.d/rvm.sh /etc/profile.d/rvm.sh.ok
```

To activate Ruby (and ascli) later, source it:

```shell
source /etc/profile.d/rvm.sh.ok
```

```shell
rvm version
```

On macOS, one way to force use of OpenSSL 3.0 is:

```shell
RUBY_CONFIGURE_OPTS="--with-openssl-dir=$(brew --prefix openssl@3.0)" rvm install 3.4.0
```

#### Unix-like: `rbenv`

If you do not have root access, you can install Ruby in your home directory using `rbenv`, see [`rbenv-installer`](https://github.com/rbenv/rbenv-installer#rbenv-installer):

```shell
curl -fsSL https://github.com/rbenv/rbenv-installer/raw/HEAD/bin/rbenv-installer | bash
```

Then open a new terminal, or `source` the shell initialization script:

```shell
source ~/.bashrc
```

Then install Ruby:

```shell
rbenv install 3.2.2
```

#### Other Unixes (AIX)

Ruby is sometimes made available as an installable package through third party providers.
For example for AIX, one can look at:

<https://www.ibm.com/support/pages/aix-toolbox-open-source-software-downloads-alpha#R>

If your Unix does not provide a pre-built Ruby, you can get it using one of those [methods](https://www.ruby-lang.org/en/documentation/installation/).

For instance, to build from source and install in `/opt/ruby`:

```shell
wget https://cache.ruby-lang.org/pub/ruby/x.y/ruby-x.y.z.tar.gz

gzip -d ruby-x.y.z.tar.gz

tar xvf ruby-x.y.z.tar

cd ruby-x.y.z

./configure --prefix=/opt/ruby

make ruby.imp

make

make install
```

#### JRuby

`ascli` can also run with the [JRuby](https://www.jruby.org/) interpreter.
All that is needed is a JVM (Java Virtual Machine) on your system (`java`).
The JRuby package comes pre-compiled and does not require compilation of native extensions.
Use a version of JRuby compatible with a Ruby version supported by `ascli`.
See [the Wikipedia page](https://en.wikipedia.org/wiki/JRuby) to match JRuby and Ruby versions.
Choose the latest version from:

<https://www.jruby.org/download>

> [!WARNING]
> The startup time is slightly longer using `jruby` than the native Ruby.
> See the [JRuby wiki](https://github.com/jruby/jruby/wiki) for details.
> This can be reduced by using the `--dev` option.
> The transfer speed is not impacted (executed by `ascp` binary).

> [!NOTE]
> JRuby can be [installed](https://www.jruby.org/getting-started) using `rvm`.

Example: Start `ascli` with JRuby and reduce startup time:

```shell
export JRUBY_OPTS=--dev
ascli -v
```

Or:

```shell
JRUBY_OPTS=--dev ascli -v
```

#### Installing optional gems

Some additional gems are required for either development or specific runtime features.
For JRuby, some of them have a replacement gem, and others are not available.
Those are not installed as part of dependencies because they involve compilation of native code but concern less-used features.

See [Gemfile](../Gemfile):

| name | version | comment |
| ---------------------- | -------- | -------------------------------------------------------------------------------- |
| fiddle | ~> 1.1 | (windows) |
| rake | ~> 13.0 |  |
| activesupport | ~> 8.1 | for spec/embedding_spec.rb: the library in the process of a Rails application |
| debug | ~> 1.11 | (no jruby) |
| grpc-tools | ~> 1.67 |  |
| reek | ~> 6.6.0 |  |
| rspec | ~> 3.0 |  |
| rubocop | ~> 1.75 |  |
| rubocop-ast | ~> 1.4 |  |
| rubocop-performance | ~> 1.10 | (no jruby) |
| rubocop-shopify | ~> 3.1 |  |
| simplecov | ~> 1.3 |  |
| solargraph | ~> 0.48 | (no jruby) |
| ferrum | ~> 1.0.0 | (no jruby) |
| mcp | ~> 1.2 | for ascli mcp server (MCP protocol support) |
| rack | ~> 3.0 | for ascli mcp server HTTP transport (required by mcp StreamableHTTPTransport) |
| grpc | ~> 1.71 | (no jruby) for Aspera Transfer Daemon |
| sqlite3 | ~> 2.7 | (no jruby) for async DB |
| jdbc-sqlite3 | ~> 3.46 | (jruby) for async DB |
| sequel | ~> 5.96 | (jruby) for async DB |
| bcrypt_pbkdf | ~> 1.1 | (no jruby) for passphrase-protected OpenSSH private keys (ed25519 is native in net-ssh 8) |
| syslog | ~> 0.3 | (no jruby) for logger=syslog |
| zxcvbn | ~> 1.0 | for better estimate of secret strength (faspex5 postprocessing secret_token) |
| keeper_secrets_manager | ~> 17.2 | for vault of type keeper (Keeper Secrets Manager) |
| aws-sdk-secretsmanager | ~> 1 | for vault of type aws (AWS Secrets Manager) |
| rmagick | ~> 7.2 | (no jruby) for terminal view |

Install like this:

```shell
gem install fiddle -v '~> 1.1'
gem install rake -v '~> 13.0'
gem install activesupport -v '~> 8.1'
gem install debug -v '~> 1.11'
gem install grpc-tools -v '~> 1.67'
gem install reek -v '~> 6.6.0'
gem install rspec -v '~> 3.0'
gem install rubocop -v '~> 1.75'
gem install rubocop-ast -v '~> 1.4'
gem install rubocop-performance -v '~> 1.10'
gem install rubocop-shopify -v '~> 3.1'
gem install simplecov -v '~> 1.3'
gem install solargraph -v '~> 0.48'
gem install ferrum -v '~> 1.0.0'
gem install mcp -v '~> 1.2'
gem install rack -v '~> 3.0'
gem install grpc -v '~> 1.71'
gem install sqlite3 -v '~> 2.7'
gem install jdbc-sqlite3 -v '~> 3.46'
gem install sequel -v '~> 5.96'
gem install bcrypt_pbkdf -v '~> 1.1'
gem install syslog -v '~> 0.3'
gem install zxcvbn -v '~> 1.0'
gem install keeper_secrets_manager -v '~> 17.2'
gem install aws-sdk-secretsmanager -v '~> 1'
gem install rmagick -v '~> 7.2'
```

### Ruby gem: `aspera-cli`

Once you have Ruby and rights to install gems, install the `aspera-cli` gem and its dependencies:

```shell
gem install aspera-cli --pre
```

To upgrade to the latest version:

```shell
gem update aspera-cli
```

During execution, `ascli` checks weekly whether a new version is available and notifies the user via a WARN log entry.
To deactivate this feature, globally set the option `version_check_days` to `0`, or specify a different period in days.

To check if a new version is available (independently of `version_check_days`):

```shell
ascli config check_update
```

#### Verifying gem installation signature

The gem is signed with a private key, and the public certificate is available in the GitHub repository (`certs/aspera-cli-public-cert.pem`).
When installing the gem, the signature may optionally be verified.

For [secure installation](https://guides.rubygems.org/security/#using-gems), one can install the gem with the public key:

Import the verification certificate:

```shell
gem cert --add <(curl -Ls https://raw.githubusercontent.com/IBM/aspera-cli/main/certs/aspera-cli-public-cert.pem)
```

The user installs the gem with `HighSecurity` or `MediumSecurity`: this will succeed only if the gem is trusted:

```shell
gem install -P MediumSecurity aspera-cli
```

#### Installing the development version of the gem

The development version of the gem is built from the branch `main` of the GitHub repository, every day it changes, and attached to the pre-release [`nightly`](https://github.com/IBM/aspera-cli/releases/tag/nightly).
It is not a release, and it is not signed.

Its version is the version in development followed by the number of commits of `main`, e.g. `4.30.0.pre.5592`: the build of a newer commit has a higher number, and the release (`4.30.0`) is higher than all.

On Linux/macOS, install in a terminal:

```shell
curl -sLo aspera-cli-nightly.gem https://github.com/IBM/aspera-cli/releases/download/nightly/aspera-cli-nightly.gem
gem install aspera-cli-nightly.gem
```

On Windows, download the file `aspera-cli-nightly.gem` from the link, then install it with `gem install aspera-cli-nightly.gem`.

### FASP Protocol: `ascp`

File transfers are primarily performed using the **FASP** protocol via the `ascp` utility.

To execute an Aspera transfer, only two additional files are required; both are included with the Aspera Transfer Daemon:

- `ascp` - the transfer executable

- `aspera-license` - the license file (located in the same directory as `ascp` or in `../etc`)

These components can be installed either by installing the Aspera transfer software or by running the `ascli` command.

#### Installing `ascp` through `transferd`

The easiest option to install `ascp` is through the use of the IBM Aspera Transfer Daemon (`transferd`).
Install it using `ascli` (for the current platform) with:

```shell
ascli transferd install
```

The installation of the transfer binaries follows those steps:

- **Select the SDK package to use**. Check the key `url` of option `sdk`:
  - If the value is **not** the default value (`DEF`), it directly specifies the archive URL to download.
  - If the value is `DEF`, `ascli` downloads the YAML file from the URLs of `sdk.locations`.
    - URLs are tried in order until one succeeds. All but the last are tried with a short timeout and no retry.
      By default: <https://ibm.biz/sdk_location>, then its target on GitHub.
    - This YAML file lists supported architectures (OS, CPU) and Aspera Transfer Daemon versions with their associated package URLs.
    - The SDK version is selected as follows: if an additional **positional parameter** is provided it specifies the version; if the special value `LATEST` is given the latest available version is used; otherwise the version tested with this release of `ascli` is used.
    - The package URL matching the current system architecture is then used.
    - The request for the YAML file includes the version of `ascli` in the HTTP header `Referer`.
    - The YAML file is not read if the requested version is already installed, or if `sdk.url` gives the archive.
- **Extract the archive**
  - By default, the archive is extracted to `$HOME/.aspera/sdk`.
  - The destination folder can be changed with `sdk.folder`.

| Key of option `sdk` | Description                                                  |
|---------------------|--------------------------------------------------------------|
| `url`               | URL to download the Aspera Transfer Daemon archive.<br/>Default: `DEF` (select from available archives.) |
| `locations`         | List of URLs to get download URLs of Aspera Transfer Daemon from IBM official repository, tried in order.<br/>A list given in options replaces the default list.<br/>Default:<br/>- `https://ibm.biz/sdk_location`<br/>- `https://raw.githubusercontent.com/IBM/aspera-cli/refs/heads/main/docs/sdk_location.yaml`|
| `folder`            | Folder where the SDK archive is extracted.<br/>Default: `$HOME/.aspera/sdk`<br/>A plain value of option `sdk` is the folder, e.g. `--sdk=/opt/aspera/sdk`. |

Options `sdk_url`, `locations_url` and `sdk_folder` are deprecated: use `sdk.url`, `sdk.locations` and `sdk.folder`.

> [!NOTE]
> Commands `config transferd ...` and `config ascp install` are deprecated aliases of `transferd ...` and `transferd install`.

Transfer Daemon versions available from `sdk.locations` can be listed with: `ascli transferd list`

To install a specific version, for example, 1.1.3:

```shell
ascli transferd install 1.1.3
```

To get the download URL for a specific platform and version:

```shell
ascli transferd list --select.platform=osx-arm64 --select.version=1.1.3 --fields=url
```

To download it, pipe to `config download`:

```shell
ascli transferd list --select.platform=osx-arm64 --select.version=1.1.3 --fields=url | ascli config download @stdin:
```

To install from a local file (air-gapped installation) instead of fetching from the internet, specify the location of the SDK file with option `sdk.url`:

```shell
ascli transferd install --sdk.url=file:///macos-arm64-1.1.3-c6c7a2a.zip
```

The path follows `file:///`: it is relative, absolute, or in the home folder, see [URL of a Local File](#url-of-a-local-file).

To get the complete SDK (API definition, stub code, sample configuration, executables), see [Download the complete SDK](#download-the-complete-sdk).

Supported platforms are listed in the [Release Notes](https://developer.ibm.com/apis/catalog/aspera--aspera-transfer-sdk/Release+notes) and archives can be downloaded from [Downloads](https://developer.ibm.com/apis/catalog/aspera--aspera-transfer-sdk/downloads/downloads.json).

#### Installing `ascp` through another component

If the embedded method is not used, the following packages are also suitable:

- IBM Aspera Connect Client (Free, to be deprecated in 2027, use IBM Aspera for Desktop)
- IBM Aspera Desktop Client (Free)
- IBM Aspera for Desktop (Free)
- IBM Aspera High Speed Transfer Server (Licensed)
- IBM Aspera High Speed Transfer Endpoint (Licensed)

For instance, Aspera Connect Client can be installed by visiting the page:
[https://www.ibm.com/aspera/connect/](https://www.ibm.com/aspera/connect/).

`ascli` detects most Aspera transfer products in standard locations and use the first one found by default.
See [FASP](#fasp-configuration) for details on how to select a client or set path to the FASP protocol.

Several methods are provided to start a transfer.
Use of a local client ([`direct`](#agent-direct) transfer agent) is one of them, but other methods are available.
See [Transfer Agents](#transfer-clients-agents).

### Installing in an air-gapped environment

For an air-gapped installation, two alternatives are available:

1. Get the installation components from a system with internet access:

   - Ruby installation packages (depends on system)
   - Gems

      Use the gem pack of the release.
      It includes the `aspera-cli` gem.
      On the air-gapped system, extract the archive and run:

      ```shell
      gem install *.gem
      ```

   - Transfer SDK

      On a system with internet access, retrieve the SDK archive for the target platform and version:

      ```shell
      ascli transferd list --select.platform=<PLATFORM> --select.version=<VERSION> --fields=url | ascli config download @stdin:
      ```

      On the air-gapped system, install from the downloaded file using option `--sdk.url`:

      ```shell
      ascli transferd install --sdk.url=file:///<SDK_ARCHIVE_PATH>
      ```

2. Retrieve the [single file executable](#single-file-executable) from the release, if available, and the SDK (not included) as described above.

Plugins of markets: see [Air gap: Pack of plugins](#air-gap-pack-of-plugins).

#### Packaging gem files and dependencies

Releases include gem packs: `gempack.zip` contains the minimal bundle of required gems.

Alternatively, the necessary gems can be packaged into a `tar.gz` archive as follows:

```shell
mkdir temp_folder
gem install aspera-cli:4.32.0.pre --no-document --install-dir temp_folder
find temp_folder
mv temp_folder/cache aspera-cli-4.32.0.pre-gems
rm -fr temp_folder
tar zcvf aspera-cli-4.32.0.pre-gems.tgz aspera-cli-4.32.0.pre-gems
```

#### Unix-like: Alternative installation using `rvm`

The following procedure applies when using RVM for the Ruby installation:

1. Follow the non-root installation procedure with RVM, including gem installation.

2. Archive the main RVM folder (includes ascli):

   ```shell
   cd $HOME && tar zcvf rvm-ascli.tgz .rvm
   ```

3. Download the Transfer Daemon archive for the target architecture. See [Install `ascp`](#installing-ascp-through-transferd).

4. Transfer the two archive files to the target system.

5. On the target system, run:

   ```shell
   cd $HOME
   tar zxvf rvm-ascli.tgz
   source ~/.rvm/scripts/rvm
   ascli transferd install --sdk.url=file:///<SDK_ARCHIVE_PATH>
   ```

6. Add the following line to the shell environment file (`.profile`):

   ```shell
   source ~/.rvm/scripts/rvm
   ```

#### Windows: Installing in an air-gapped environment

> [!TIP]
> The simplest method is to use the [portable package](#windows-portable-package), which requires no internet access on the target system.

The procedure is similar to the internet-connected Windows installation. Copy the required files from a system with internet access, then install them on the target system.

1. Download the Ruby installer from <https://rubyinstaller.org/downloads/>:

   ```shell
   v=$(curl -s https://rubyinstaller.org/downloads/ | sed -nEe 's|.*(https://.*/releases/download/.*exe).*|\1|p' | head -n 1)
   curl -o ${v##*/} $v
   ```

2. Create a gem archive as described in [Packaging gem files and dependencies](#packaging-gem-files-and-dependencies).

3. Download the Transfer Daemon. See [Install `ascp`](#installing-ascp-through-transferd).

4. Create a Zip archive containing all the files above and transfer it to the target system.

On the target system:

1. Extract the archive.

2. Run the Ruby installer:

   ```batchfile
   <RUBY_INSTALLER_EXE> /silent /currentuser /noicons /dir=<INSTALL_DIR>
   ```

3. Install the gems: extract the gem archive, then run:

   ```batchfile
   gem install --force --local *.gem
   ```

4. Install the Aspera Transfer Daemon SDK:

   ```shell
   ascli transferd install --sdk.url=file:///<SDK_ARCHIVE_PATH>
   ```

### Container

The container image is: [`docker.io/martinlaurent/ascli`](https://hub.docker.com/r/docker.io/martinlaurent/ascli).
The container contains: Ruby, `ascli` and the Aspera Transfer Daemon.
To use the container, ensure that you have `podman` (or `docker`) installed.

```shell
podman --version
```

#### Container: Quick start

To start an interactive shell, run:

```shell
podman run --rm --tty --interactive --entrypoint bash docker.io/martinlaurent/ascli:latest
```

> [!NOTE]
> This command changes the entry point to an interactive shell instead of direct execution of `ascli`.

Then, execute individual `ascli` commands such as:

```shell
ascli config initdemo
ascli config preset overview
ascli config ascp info
ascli server ls /
```

That is simple, but there are limitations:

- Everything happens in the container.
- Any file generated in the container, including configuration files and downloaded files, is lost when the container (shell) exits.
- Files located on the host system cannot be uploaded.

#### Container: Details

The container image is built from this [Dockerfile](../build/container/Dockerfile.tmpl.erb).
The entry point is `ascli` and the default command is `help`.

The container can be executed for individual commands like this: (add `ascli` commands and options at the end of the command line, for example, `-v` to display the version)

```shell
podman run --rm --tty --interactive docker.io/martinlaurent/ascli:latest
```

For more convenience, you may define a shell alias:

```shell
alias ascli='podman run --rm --tty --interactive docker.io/martinlaurent/ascli:latest'
```

Then, you can execute the container like a local command:

```shell
ascli -v
```

```text
4.32.0.pre
```

To persist the configuration on the host, specify your user's configuration folder as a volume for the container.
To enable write access, a possibility is to run as `root` in the container (and set the default configuration folder to `/home/cliuser/.aspera/ascli`).
Add options:

```shell
--user root --env ASCLI_HOME=/home/cliuser/.aspera/ascli --volume $HOME/.aspera/ascli:/home/cliuser/.aspera/ascli
```

> [!NOTE]
> If you are using a `podman machine`, for example, on macOS, ensure that the folder is also shared between the VM and the host, so that sharing is:
>
> container &rarr; VM &rarr; Host: `podman machine init ... --volume="/Users:/Users"`

As shown in the quick start, if you prefer to keep a running container with a shell and `ascli` available, you can change the entry point, add option:

```shell
--entrypoint bash
```

> [!WARNING]
> `ascli` is run inside the container, so transfers are also executed inside the container and do not have access to host storage by default.

You may also want files downloaded in the container to be available on the host.
For example, files transferred with `ascli` through folder `/xferfiles` (right-hand side) would be available on the host in `$HOME/xferdir`.
In this case, you also need to specify the shared transfer folder as a volume:

```shell
--volume $HOME/xferdir:/xferfiles
```

To combine all the above options:

```shell
alias asclish="podman run --rm --tty --interactive --user root --env ASCLI_HOME=/home/cliuser/.aspera/ascli --volume $HOME/.aspera/ascli:/home/cliuser/.aspera/ascli --volume $HOME/xferdir:/xferfiles --entrypoint bash docker.io/martinlaurent/ascli:latest"
```

```shell
export xferdir=$HOME/xferdir
mkdir -p $xferdir
chmod -R 777 $xferdir
mkdir -p $HOME/.aspera/ascli
asclish
```

#### Container: Sample start script

A convenience sample script is also provided: download the script [`dascli`](../build/container/dascli) from [the GitHub repository](https://raw.githubusercontent.com/IBM/aspera-cli/main/build/container/dascli).

Some environment variables can be set for this script to adapt its behavior:

| env var        | Description                        | Default                  | Example                  |
|----------------|------------------------------------|--------------------------|--------------------------|
| `ASCLI_HOME` | Configuration folder (persistency) | `$HOME/.aspera/ascli` | `$HOME/.ascli_config` |
| `docker_args`  | Additional options to `podman`     | &lt;empty&gt;            | `--volume /Users:/Users` |
| `image`        | Container image name               | `docker.io/martinlaurent/ascli`   | n/a                      |
| `version`      | Container image version            | Latest                   | `4.8.0.pre`              |

The wrapping script maps the folder `$ASCLI_HOME` on the host to `/home/cliuser/.aspera/ascli` in the container (the configuration folder expected in the container).
This keeps the configuration persistent on the host.

To add local storage as a volume, you can use the env var `docker_args`:

Example of use:

```shell
curl -o ascli https://raw.githubusercontent.com/IBM/aspera-cli/main/build/container/dascli
chmod a+x ascli
export xferdir=$HOME/xferdir
mkdir -p $xferdir
chmod -R 777 $xferdir
export docker_args="--volume $xferdir:/xferfiles"

./ascli config initdemo

echo 'Local file to transfer' > $xferdir/samplefile.txt
./ascli server upload /xferfiles/samplefile.txt --to-folder=/Upload
```

> [!NOTE]
> The local file path is the one seen from the container (`/xferfiles/samplefile.txt`), where `/xferfiles` is mapped to the host folder `$HOME/xferdir`.

> [!WARNING]
> Do not use too many volumes, as the legacy `aufs` driver limits their number.
> Prefer the `overlay2` driver.

#### Container: Installing in an air-gapped environment

- First create the image archive:

```shell
podman pull docker.io/martinlaurent/ascli
podman save docker.io/martinlaurent/ascli|gzip>ascli_image_latest.tar.gz
```

- Then, on the air-gapped system:

```shell
podman load -i ascli_image_latest.tar.gz
```

#### Container: `aspera.conf`

`ascp`'s configuration file `aspera.conf` is located in the container at: `/ibm_aspera/aspera.conf` (see Dockerfile).
As the container is immutable, modifying this file is not recommended.
To change the configuration, tell `ascp` to use another file using `ascp` option `-f`, for example, by locating it on the host folder `$HOME/.aspera/ascli` mapped to the container folder `/home/cliuser/.aspera/ascli`:

```shell
echo '<CONF/>' > $HOME/.aspera/ascli/aspera.conf
```

Then, tell `ascp` to use that other configuration file:

```shell
--transfer=@json:'{"ascp_args":["-f","/home/cliuser/.aspera/ascli/aspera.conf"]}'
```

#### Container: Singularity

Singularity is another container runtime.

On Linux install:

```shell
dnf install singularity-ce
```

Build an image like this:

```shell
singularity build ascli.sif docker://docker.io/martinlaurent/ascli
```

Then, start `ascli` like this:

```shell
singularity run ascli.sif
```

Or get a shell with access to `ascli` like this:

```shell
singularity shell ascli.sif
```

### Configuring the SSL library

`ascli` uses the Ruby `openssl` gem which uses by default the system's `openssl` library and its CA certificate bundle.

To display the version of **OpenSSL** used in `ascli`:

```shell
ascli config echo @ruby:OpenSSL::OPENSSL_VERSION --format=text
```

To use another SSL library or version, execute:

```shell
gem install openssl -- --with-openssl-dir=[openssl library folder]
```

Where `[openssl library folder]` is the path to the folder containing the `lib` and `include` folders of the `openssl` library.

For example, on macOS, to use the `openssl@3` library installed with `brew`:

```shell
openssl version -e|sed -n 's|ENGINESDIR: "\(.*\)/lib[^/]*/.*|\1|p'
```

```text
/opt/homebrew/Cellar/openssl@3/3.3.0
```

Then install the `openssl` gem with:

```shell
gem install openssl -- --with-openssl-dir=$(openssl version -e|sed -n 's|ENGINESDIR: "\(.*\)/lib[^/]*/.*|\1|p')
```

### Configuring the SSL CA certificate bundle

SSL certificates are validated using a certificate store.
By default, it is the one of the system's `openssl` library.

To display the default trusted certificate store locations:

```shell
ascli config echo '@ruby:[OpenSSL::X509::DEFAULT_CERT_DIR,OpenSSL::X509::DEFAULT_CERT_FILE]'
```

Certificates are checked against the [Ruby default certificate store](https://ruby-doc.org/stdlib-3.0.3/libdoc/openssl/rdoc/OpenSSL/X509/Store.html) `OpenSSL::X509::DEFAULT_CERT_FILE` and `OpenSSL::X509::DEFAULT_CERT_DIR`, which are typically the ones of `openssl` on Unix-like systems (Linux, macOS, and so on).
Ruby's default values can be overridden using env vars: `SSL_CERT_FILE` and `SSL_CERT_DIR`.
If neither these env vars are set nor the default locations exist (for example, a single executable built on another Linux distribution), `ascli` sets `SSL_CERT_FILE` to the first system CA bundle found: `/etc/ssl/certs/ca-certificates.crt`, `/etc/pki/tls/certs/ca-bundle.crt`, `/etc/ssl/ca-bundle.pem`, `/etc/ssl/cert.pem`.

To get certificate validation, the CA certificate bundle must be up-to-date.
Check this repository on how to update the system's CA certificate bundle: [https://github.com/millermatt/osca](https://github.com/millermatt/osca).

For example, on RHEL/Rocky Linux:

```shell
dnf install -y ca-certificates
update-ca-trust extract
```

The SSL CA certificate bundle can be specified using the key `trusted_certs` of option `tls`, which accepts a list of files or folders.
By default, Ruby's system certificate store is used.
Option `cert_stores` is deprecated: use `tls.trusted_certs`.

When `tls.trusted_certs` is provided:

- It overrides the default locations, which can still be included explicitly using the special value `DEF`.
- The value is either a `String` (single path) or an `Array` (multiple paths).
- A file contains one or several certificates (PEM).
- For REST calls, a folder is looked up by OpenSSL: certificates are found by the hash of their subject (as created by `openssl rehash`).
  For `ascp` (WSS), the files of the folder with extension `.crt`, `.cer`, `.pem` or `.der` are used.

> [!NOTE]
> JRuby uses its own implementation and CA bundles.

For example, on Linux, to force the use of the system's certificate store:

```shell
--tls.trusted_certs=$(openssl version -d|cut -f2 -d'"')/cert.pem
```

`ascp` also needs to validate certificates when using **WSS** for transfer TCP part (instead of **SSH**).

By default, `ascp` uses a hard-coded root location `OPENSSLDIR`.
Original `ascp`'s hard-coded locations can be found using:

```shell
ascli config ascp info --fields=openssldir
```

For example, on macOS: `/Library/Aspera/ssl`.
Then trusted certificates are taken from `[OPENSSLDIR]/cert.pem` and files in `[OPENSSLDIR]/certs`.
`ascli` overrides the default hard-coded location used by `ascp` for WSS and uses the same locations as specified in `tls.trusted_certs` (using the `-i` option of `ascp`).

To update trusted root certificates for `ascli`, update the system's root certificate store (see the locations displayed above).

An up-to-date version of the certificate bundle can also be retrieved with:

```shell
ascli config echo @uri:https://curl.se/ca/cacert.pem --format=text
```

To download that certificate store:

```shell
ascli config echo @uri:https://curl.se/ca/cacert.pem --format=text --out.file=/tmp/cacert.pem
```

Then, use this store by setting `tls.trusted_certs` (or env var `SSL_CERT_FILE`).

To trust a specific certificate (for example, self-signed), **provided that the `CN` is correct**, save the certificate chain to a file:

```shell
ascli config remote_certificate chain https://localhost:9092 --tls.insecure=yes --out.file=<SERVER_PRESET_NAME>.pem
```

> [!NOTE]
> Use command `name` to display the remote common name of the remote certificate.

Then, use this file as certificate store (for example, here, Node API):

```shell
ascli config echo @uri:https://localhost:9092/ping --tls.trusted_certs=<SERVER_PRESET_NAME>.pem
```

## Command Line Interface

The command line tool is: `ascli`

The `aspera-cli` gem provides a command line interface (CLI) which interacts with Aspera Products (mostly using REST APIs):

- IBM Aspera High Speed Transfer Server (FASP and Node)
- IBM Aspera on Cloud (including ATS)
- IBM Aspera Faspex
- IBM Aspera Shares
- IBM Aspera Console
- IBM Aspera Orchestrator
- And more...

`ascli` provides the following features:

- Commands to Aspera server products (on-premise and SaaS)
- Any command line **options** (products URL, credentials or any option) can be provided on command line, in configuration file, in env var, in files, ...
- Commands, Options, and Option values shortcuts
- FASP [Transfer Agents](#transfer-clients-agents) can be: local `ascp`, or Connect Client, or any transfer node
- Transfer parameters can be altered by modification of [**transfer-spec**](#transfer-specification), this includes requiring multi-session
- Allows transfers from products to products, essentially at node level (using the node transfer agent)
- FASPStream creation (using Node API)
- **Watchfolder** creation (using Node API)
- Additional command plugins can be written by the user
- Download of Faspex and Aspera on Cloud "external" links
- **Legacy** SSH based FASP transfers and remote commands (`ascmd`)

Basic usage is displayed by executing:

```shell
ascli -h
```

See [Usage](#usage).

> [!NOTE]
> Not all features of `ascli` are documented here: explore commands on the command line, using `-h`.

### Command Line Arguments

Command line arguments are the units of command line typically separated by spaces (the `argv` of C).

`ascli` handles the following types of command line arguments:

- [**Options**](#options): absolute position is not important, but relative order is, as a given option may be provided several times
- [**Plugins**](#plugins) for example, `config`, on first position
- [**Resource Types**](#resource-types) for example, `users`
- [**Verbs**](#verbs) for example, `create`, to act on those resources or plugins.
- [**Identifiers**](#identifiers) for example, `123`, uniquely identifying a resource
- [**Command Parameters**](#command-parameters) arguments, for example, creation data, can be an [Extended Value](#extended-value-syntax).

Command line arguments that are not options are referred to as **Positional Arguments**.

For example:

```shell
ascli plugin command verb --option-name=VAL1 VAL2
```

- **Positional Arguments**: `plugin command verb VAL2`
- One **Option**: `option_name` and its **value**: `VAL1`

Enumeration values (positional arguments and option names/values) support prefix matching.
See [Enumerations](#enumerations) for details.

For example `ascli config pre ov --for=c` is the same as `ascli config preset overview --format=csv`.

The value of **Options** and **Command Parameters** is evaluated with the [Extended Value](#extended-value-syntax) syntax.

#### Positional Arguments

When options (beginning with `--`) are removed from the command line, the remaining arguments are **Positional Arguments** with a significant, pre-defined order.

**Plugins**, **Resource Types** and **Verbs** are [Enumerations](#enumerations).

**Identifiers** and **Command Parameters** are open values, but a given type is expected, either a simple `String` or an [Extended Value](#extended-value-syntax).

The general structure of positional arguments is:

```text
ascli <PLUGIN> <RESOURCE> <COMMAND> [<ID>] [<PARAMETERS>]
```

If a sub-resource is used:

```text
ascli <PLUGIN> <RESOURCE1> <SUB_RESOURCE> [<ID>1] <COMMAND2> [<ID2>] [<PARAMETERS>]
```

Example:

```shell
ascli config ascp info
```

- `ascli` is the executable executed by the shell
- `config` is the name of the plugin to be used
- `ascp` is the name of the resource (singleton, so no identifier is provided)
- `info` is the verb to be performed (action on selected resource)

#### Resource types

They identify a type of resource accessible in a given context.
A resource type can be a singleton, or have multiple instances (identified by their identifier).
A plugin is a kind of resource type singleton.
A resource type can also be a grouping of other resource types, for example `admin` or `files`, like a singleton.

#### Verbs

Standard resource **Verbs** are: `create`, `show`, `list`, `modify`, `delete`.
Some entities also support additional verbs.
When such additional commands relate to a resource also accessible in another context, they are placed under the `do` command.
Such subcommands appear after the resource identifier, for example, in `ascli aoc admin node do <NODE_ID> browse /`, `browse` is a subcommand of `node`.

Typically, the `create` verb takes resource creation data as a parameter.
`show`, `modify` and `delete` take an identifier, unless manipulating a singleton.
`list` typically uses the `query`, `select` options.
`list` and `show` typically use the `fields` option.

#### Identifiers

Identifiers uniquely identify a resource.
They are typically located immediately after a verb like `show`, `modify` or `delete`, itself placed after the resource type, for example: `user show foobar`.
Some resources can also be selected by a unique field other than the native identifier (typically: `id`), using the [**percent selector**](#percent-selector).

##### Percent selector

The **percent selector** is a special syntax that lets you identify a resource by any unique field, instead of its default identifier (typically a numeric `id`).

Syntax: `%<FIELD>:<VALUE>`

- The leading `%` marks the argument as a percent selector (not a plain identifier).
- `<FIELD>` is the name of the field to match on (e.g. `name`, `email`).
- `<VALUE>` is the expected value of that field.

The tool then looks up the resource whose `<FIELD>` equals `<VALUE>` and uses its native identifier internally.

For example, to show the user whose `name` field is `john`:

```shell
ascli aoc admin user show %name:john
```

#### Command Parameters

**Command Parameters** are typically mandatory values for a command, such as resource creation data.

> [!NOTE]
> A Command Parameter could also have been designed as an option.
> However, since it is mandatory and such data typically do not need to be stored in a configuration file, using a Command Parameter is the better design choice.
> The advantages over an option are: a shorter command line (no option name, only position), a clearly mandatory value, and a position that unambiguously indicates its role.
> [Extended Value](#extended-value-syntax) syntax is supported, so it is possible to retrieve a value from the configuration file (using `@preset:`) or an environment variable (using `@env:`).

If a **Command Parameter** begins with `-`, then either use the `@val:` syntax (see [Extended Value](#extended-value-syntax)), or use the `--` separator (see below).

A few **Command Parameters** are optional: they are always located at the end of the command line.

#### Enumerations

**Enumerations** are arguments that must match a value from a predefined list in a given context.

The following are enumerations:

- **Plugins**, **Resource Types**, and **Verbs** (positional arguments)
- Option names (for example, `--log-level`)
- Some option values (for example, `debug` for `--log-level`)

**Prefix matching**: You can use a unique prefix instead of the full value, provided it uniquely identifies the value in that context.

Examples:

- Positional: `ascli config pre ov --for=c` is the same as `ascli config preset overview --format=csv`
- Option name: `--log-l=debug` is the same as `--log-level=debug`
- Option value: `--format=c` is the same as `--format=csv`

> [!NOTE]
> While prefix matching works for option names, using full names is recommended for clarity.

**Error handling**: If an invalid or missing enumeration value is provided, an error message displays the list of valid values for that context.

#### Dot-path Notation

`ascli` uses a unified [dot-path](#dot-path-notation) notation in several places on the command line and in output.
Understanding this concept once makes it immediately usable everywhere it appears.

[Dot-path](#dot-path-notation) notation is used in four distinct places in `ascli`:

| Surface        | Syntax                | in/out | read/write |
|----------------|-----------------------|--------|------------|
| [Option](#options) names  | `--opt.key.sub=value` | Input  | write     |
| [Positional arguments](#positional-arguments) | `@: key.sub=value ... [END]` | Input | write |
| [Extended value](#extended-value-syntax) `@preset:` | `@preset:key.sub` | Input | read  |
| [Output field names](#filtering-results) | `--out.fields=key.sub` | Output | read |

A [dot-path](#dot-path-notation) is a `String` where segments are separated by `.` (dot), each segment designating a key in a nested structure:

- A **string segment** designates a key in a `Hash` (associative array).
- An **integer segment** designates an index in an `Array`.

For example, the path `a.b.0` means: key `a`, then key `b`, then the first element of an array.

When a **value** is assigned to the path (**write** with `=`), it is converted to the type of the key:

- For a key of an option with a schema (shown with `help`, e.g. `--smtp=help`), the type is the one of the schema: the value of a `String` key is kept as typed, e.g. `--smtp.password=0123`.
- Otherwise, the value is converted to the simplest matching type: `Boolean`, `Integer`, `Float`, or `String`.
  The digits of a secret are kept (e.g. a key whose name ends with `password`, `secret` or `token`): `0123` is not converted to the number `123`.

Values `true` and `yes` are converted to `Boolean` `true`, and values `false` and `no` to `false`.
For an option expecting a list of values that includes `yes` or `no` (e.g. `--out.table.pivot=no`), the `Boolean` is converted back to that value.

> [!NOTE]
> When the type of the key is not known, a value of `1` is converted to an `Integer`.
> When a specific type is required for the value, the [Extended Value](#extended-value-syntax) syntax modifiers `@json:` or `@ruby:` can be used.
> For example: `--opt.x=1` generates `{"x": 1}`.
> To get a `String`: `--opt.x=@json:\"1\"` or `--opt.x=@ruby:%q{1}`.
> Likewise, to get the `String` `yes`: `--opt.x=@json:\"yes\"`.

Example: [dot-path](#dot-path-notation) to JSON output

```shell
ascli config echo @: a.b=1 a.c=2 a.d.0=hello a.d.1=world --format=json
```

```json
{"a":{"b":1,"c":2,"d":["hello","world"]}}
```

Example: JSON to [dot-path](#dot-path-notation) output

```shell
ascli config echo @json:'{"a":{"b":1,"c":2,"d":["hello","world"]}}'
```

```text
╭───────┬───────╮
│ field │ value │
╞═══════╪═══════╡
│ a.b   │ 1     │
│ a.c   │ 2     │
│ a.d   │ hello │
│       │ world │
╰───────┴───────╯
```

##### Positional Arguments with Dot-path

The `@:` syntax is a specialized argument type used for **in-place definition** of nested data structures.
It allows you to construct complex parameters (`Hash`es and `Array`s) directly from the command line, serving as a readable alternative to providing a single, serialized JSON string.

**Usage and Syntax**:

The general syntax for this argument is:

```text
@:[<MARKER>] <DOT_PATH>=<VALUE> [<DOT_PATH>=<VALUE>] ... [<MARKER>]
```

- `@:[<MARKER>]`: A standalone argument that starts collecting [dot-path](#dot-path-notation) assignments into a single data structure.
  The optional text after `:` sets the end marker. If it is empty, the marker is `END`.

- `<DOT_PATH>=<VALUE>`: An assignment using the standard [dot-path](#dot-path-notation) notation. Multiple assignments can be provided in sequence to build a complex object.
  The value is converted like any [dot-path](#dot-path-notation) value, and can be an [Extended Value](#extended-value-syntax), for example `public_key=@file:~/.ssh/id_rsa.pub`.
  Options placed among the assignments are not collected: they are processed as usual, for example `@: a=1 --format=json b=2`.

- `<MARKER>` (`END` by default): An optional argument that ends the collection.

  - Without the marker: **All** remaining positional arguments are collected, and each one must contain `=`.

  - With the marker: **Only** arguments between `@:` and the marker are used for the structure. Arguments after the marker are passed to the command as normal positional arguments.

  - Example with a custom marker: `@:STOP a=1 STOP`.

> [!IMPORTANT]
> Use `END` whenever any positional argument must follow the object built with `@:` (for example, a file list, or any other subsequent positional parameter).
> Without `END`, those arguments are collected as [dot-path](#dot-path-notation) assignments instead of being passed to the command: an argument without `=` causes an error, and an argument containing `=` is silently added to the structure.

**Example**: Sending a package with a file list using `@:` for package information.

```shell
ascli aoc packages send @: name="<TITLE>" recipients.0=user@example.com END file1.dat file2.dat
```

> [!CAUTION]
> In the above example, removing `END` causes an error, because `file1.dat` is read as a [dot-path](#dot-path-notation) assignment and does not contain `=`.

> [!NOTE]
> `@:` can also be used as an option value (for example, `--query=@: a=b`).
> In that case, only positional arguments **after the option's position** in the original command line are consumed, so sub-commands before the option are not affected.
> Use `END` as usual to stop collection when further positional arguments must follow: `ascli aoc tier_restrictions --query=@: a=b END other_arg`.

#### Options

Command-line options, such as `--log-level=debug`, follow these conventions:

- **Prefix**:
  All options begin with `--`.
- **Naming**:
  Option names on command line use lowercase letters and hyphens (`-`) as word separators.
  Option names in the configuration file use underscores (`_`) as word separators.
  Example: `--log-level=debug` is `log_level` in config file.
- **Values**:
  An option's value is assigned using `=` (for example, `--log-level=debug`).
  Alternatively, the value can be provided as a separate, space-separated token (for example, `--log-level debug`).
  Both forms are equivalent.
- **Prefix Usage**:
  Options support prefix matching (see [Enumerations](#enumerations)), though full names are recommended.
- **Optionality**:
  Most options are optional; they either have a default value or do not require one.
- **Order**:
  Options can appear in any position on the command line, but their order may affect processing.

Exceptions and Special Cases:

- **Short Forms**

  Some options have short forms.
  For example, `-Ptoto` and `-P toto` are both equivalent to `--preset=toto` and `--preset toto`.
  See the manual or `-h` for details.
- **Flags**

  Certain options are flags and do not require a value (for example, `-N`).
- **Option Terminator**

  The special option `--` ends option parsing.
  All subsequent arguments, including those starting with `-`, are treated as positional arguments.
- [**dot-path notation**](#dot-path-notation)
- **Keys of an option of type `Hash`**

  `-h` and `ascli config options <PLUGIN>` list them below the option, one line each, e.g. `--out.query=VALUE`: the keys of the first level, not the keys of a variant (e.g. of an agent, for option `transfer`), and not the parameters of option `ts` (see [Transfer Specification](#transfer-specification)).
  `--<OPTION>=help` displays all of them, with their type and description, e.g. `--ts=help`.
- **Cumulative Hashes**

  When an option of type `Hash` is set, the value is deep-merged with any existing value.
  Setting to `@json:{}` starts from an empty hash (the existing value is discarded for that merge step).
  Setting to `@none:` explicitly disables the option: it is set to `nil` and any preset or default value is prevented from restoring it.
  This is useful, for example, to disable a vault or any Hash option that is configured in a default preset.

Example:

```shell
ascli config echo -- --sample
```

```text
--sample
```

> [!NOTE]
> Here, `--sample` is taken as an argument, and not as an option, due to `--`.

Options may have a (hard coded) default value.

Options can be placed anywhere on command line and are evaluated in order.
Usually the last value evaluated overrides previous values, but some options are cumulative, for example, `ts`.

Options are typically optional: to change the default behavior.
But some are mandatory, so they can be placed in a configuration file, for example: connection information.

The value for **any** options can come from the following locations (in this order, last value evaluated overrides previous value):

- [Configuration file](#configuration-file)
- Environment variable
- Command line

The same applies when an option is replaced by a key of another option (a deprecated option, e.g. `insecure`, replaced by `tls.insecure`): for example, `--tls.insecure=no` overrides `insecure` of a preset, and `--insecure=no` overrides `tls.insecure` of a preset.
If both are given in the same location, the new option is used.

In the configuration file, a preset loaded with option `preset` (`-P`) has priority over the default presets.
For an option of type `Hash`, this order applies to each key.

A list in a key of an option of type `Hash` (e.g. `tls.ignore`, `tls.trusted_certs`, `plugin.folder`) replaces the list of a location with a lower priority: give all the values.
The values of a deprecated option that is a list (e.g. `ignore_certificate`) are added to the ones of the same option in other locations.

Environment variables starting with prefix ASCLI_ are taken as option values, for example, `ASCLI_OPTION_NAME` is for `--option-name`.

Option `show_config` dry runs the configuration, and then returns currently set values for options.

`ascli --show-config` outputs global options only, and `ascli [plugin] --show-config` outputs global and plugin default options.
In addition, option `--show-config` can be added at the end of any full command line, this displays the options that would be used for the command.

A command line argument is typically designed as option if:

- It is optional, or
- It is a mandatory parameter with a default value that would benefit from being set persistently (that is, in a configuration file or environment variable, for example, URL and credentials).

### Interactive Input

Some options and **Command Parameters** are mandatory and others are optional.
By default, `ascli` raises an error for missing mandatory options or **Command Parameters**.

The behavior can be controlled with:

- `--ui.interactive=<yes|no>` (default=no)
  - `yes`: Missing mandatory parameters/arguments are asked to the user.
  - `no`: Missing mandatory parameters/arguments raise an error message.
- `--ui.ask_optional=<yes|no>` (default=no)
  - `yes`: Optional parameters/arguments are asked to the user.

#### Hidden Input

Secrets (passwords, `@secret:`, code or URL pasted after a web login) are read without displaying them.
On a terminal, a mark shows the state of the input, without revealing its length:

| Mark | ASCII | State |
|------|-------|-------|
| `🔑` | `***` | Waiting for input: nothing typed or pasted yet. |
| `…`  | `...` | Something was typed or pasted. |
| `✓` (green) | `valid` | Checked input: it is valid. |
| `✗` (red) | `invalid` | Checked input: it is not valid (yet), e.g. incomplete, mistyped or expired. |

The ASCII form is used when the locale does not support Unicode.

Some inputs are checked while they are typed or pasted, e.g. the code displayed by Shares after login (see [Authentication of SAML users](#authentication-of-saml-users)): `✓` or `✗` replaces `…`.
If `Enter` is pressed on an input that is not valid, the error is displayed and the input is asked again (`Ctrl-C` to stop).
If the standard input is not a terminal, an input that is not valid is an error.

Keys:

| Key | Action |
|-----|--------|
| `Enter` | End the input. |
| `Backspace` | Erase the last character. |
| `Ctrl-W` | Erase the last word. |
| `Ctrl-U` | Erase all (for example, to paste again). |
| `Ctrl-D` (Unix), `Ctrl-Z` (Windows) | End the input; if empty: error (end of input). |
| `Ctrl-C` | Stop `ascli`. |

If the standard input is not a terminal (for example, a pipe), the line is read as is, without mark.
It is the same if the terminal does not support reading characters one by one (raw mode).

To read secrets without any mark (no feedback, as `getpass`), set option `ui.hidden_silent` to `yes`:

```shell
ascli config preset set GLOBAL ui.hidden_silent yes
```

### Output

Command execution will result in output (terminal, stdout/stderr).
The information displayed depends on the action.

To redirect results to a file, use option `--out.file`.

#### Types of output data

Depending on action, the output will contain:

| Result Type     | Description                                                                       |
|-----------------|-----------------------------------------------------------------------------------|
| `single_object` | Displayed as a two-dimensional table: one line per field, first column is field name, and second is field value. Nested hashes are collapsed. |
| `object_list`   | Displayed as a two-dimensional table: one line per item, one column per field. |
| `value_list`    | A table with one column. |
| `empty`         | nothing |
| `status`        | A message. |
| `other_struct`  | A complex structure that cannot be displayed as an array. |

With a structured format (`json`, `jsonpp`, `yaml`, `ruby`), the output is always valid in this format: a status is a string, an empty list is `[]`, and no result is `null`.

#### Enhanced display of special values

Special values are highlighted as follows in `format=table`:

| Value          | Display          |
|----------------|------------------|
| `nil`          | `<null>`         |
| empty `String` | `<empty string>` |
| empty `Array`  | `<empty list>`   |
| empty `Hash`   | `<empty dict>`   |

Example:

```shell
ascli config echo @json:'{"ni":null,"es":"","ea":[],"eh":{}}'
```

```text
╭───────┬────────────────╮
│ field │ value          │
╞═══════╪════════════════╡
│ ni    │ <null>         │
│ es    │ <empty string> │
│ ea    │ <empty list>   │
│ eh    │ <empty dict>   │
╰───────┴────────────────╯
```

#### Filtering results

The result of a command can be filtered on the server side, by the API, and then on the client side, by `ascli`.
Filtering on the server side reduces the data transferred, while filtering on the client side accepts any condition.

Options are evaluated in this order:

![Order of evaluation of the options that filter results](filtering-order.svg)

1. `--query`: parameters sent to the API.
2. `--out.secrets`: secrets are hidden first, so that an expression cannot reveal them.
3. `--out.query`: JMESPath expression or Ruby lambda, applied to the data as returned by the API.
4. `--out.select`: selection of items (rows).
5. `--out.fields`: selection of fields (columns).
6. Display in the format set by `--out.format`.

| To                                       | Use                                      |
|------------------------------------------|------------------------------------------|
| Limit what the API returns               | `--query`, with parameters `max` and `pmax` |
| Filter on any condition, reshape, count  | `--out.query`                            |
| Select items by the value of fields      | `--out.select`                           |
| Choose the fields displayed              | `--out.fields`                           |

##### Option: `--query`: Parameters of the API

The `query` option can generally be used to add URL parameters to commands that list resources.
It takes a `Hash`, corresponding to key/value pairs that appear in the query part of the request.

For example: `--query=@json:'{"p1":"v1","p2":"v2"}'` leads to query: `?p1=v1&p2=v2`.

If the same parameter needs to be provided several times, then it is also possible to provide an `Array`.

For example: `--query=@json:'{"p":["v1","v2"]}'` leads to query: `?p=v1&p=v2`.

If PHP-style arrays are expected in the API, add `[]` to the name of the parameter.

For example: `--query=@json:'{"p[]":["v1","v2"]}'` leads to query: `?p[]=v1&p[]=v2`.

Commands that read a list by pages (for example, `aoc admin user list`) also accept parameters `max` and `pmax`.
They are processed by `ascli`, not sent to the API: they limit the number of items (`max`) and of pages (`pmax`) requested.

For example: `--query.max=10` reads the first 10 items.

> [!TIP]
> Use `--query=help` on any `list` command to display the available query parameters and their types, as documented in the API.
> For example: `ascli faspex5 admin accounts list --query=help`

##### Option: `--out.query`: JMESPath expression

Option `--out.query` applies a [JMESPath](https://jmespath.org) expression to the result of a command, when it is an object or a list.
JMESPath is a standard query language for JSON, also used by option `--query` of the AWS and Azure CLIs.

The expression is applied to the data as returned by the API (secrets hidden), before options `--out.select` and `--out.fields`.
Its syntax is checked before the command is executed.
Results of other types (status, no result) are not changed.

Examples:

```shell
# Name and email of ATS administrators
ascli aoc admin user list --out.query='[?ats_admin].{name: name, email: email}'
# Number of users
ascli aoc admin user list --out.query='length(@)'
# Email of users, one per line, for use in a shell loop
ascli aoc admin user list --out.query='[].email' --format=text
```

> [!TIP]
> Enclose the expression in single quotes for the shell.
> In JMESPath, literal values are enclosed in backticks, for example: ``[?size > `1000`]``.
> An expression with string literals in single quotes (`'...'`) is enclosed in double quotes, for example: `"[?name=='Ann']"`.

For processing that JMESPath does not provide (regular expressions, string manipulation, grouping), the value can be a Ruby lambda (`@ruby:`): it is called with the data, and returns the new data, converted to JSON data (for example, symbols and dates become strings).
It is refused at [Security Level](#security-level) `medium` and `high`.

```shell
# Number of users per email domain
ascli aoc admin user list --out.query=@ruby:'->(users){users.group_by{|u|u["email"].split("@").last}.transform_values(&:count)}'
```

The result of the query is displayed according to its type: a list of objects as a table, a list of values with one value per line, a single value as is.
A list of lists (for example, `[].[name, email]`) is displayed only with a structured format (`json`, `yaml`, ...): to display a table, or CSV, use a multi-select hash instead, for example, `[].{name: name, email: email}`.

> [!NOTE]
> Option `--query` gives filtering parameters to the API, while option `--out.query` filters and reshapes the result received.
> Option `--out.query` is the equivalent of option `--query` of the AWS and Azure CLIs.

##### Option: `--out.select`: Selection of items

A list of objects (`object_list`) can be filtered with option `--out.select` (or `--select`).
Its value is either a `Hash` or a `Proc`:

- `Hash`: an item is selected if each key of the `Hash` is a field of the item with the same value, and the same type: `true` (`Boolean`) is not `"true"` (`String`).
- `Proc`: a Ruby lambda called with each item (`Hash`), that returns `true` to select it, or `false` to remove it.

Example:

```shell
ascli aoc admin user list --out.fields=name,email,ats_admin --query=@json:'{"sort":"name"}' --out.select=@json:'{"ats_admin":true}'
```

```text
╭────────────────┬─────────────────────┬───────────╮
│ name           │ email               │ ats_admin │
╞════════════════╪═════════════════════╪═══════════╡
│ John Curtis    │ john@example.com    │ true      │
│ Laurent Martin │ laurent@example.com │ true      │
╰────────────────┴─────────────────────┴───────────╯
```

In the above example, the same result is obtained with option:

```shell
--out.select=@ruby:'->(i){i["ats_admin"]}'
```

A key can be a [dot-path](#dot-path-notation), for example, `directory_user.type`, with all formats.

##### Option: `--out.fields`: Selection of fields

Depending on the command, results may include by default all fields, or only some selected fields.
It is possible to define specific columns to be displayed, by setting option `--out.fields` (or `--fields`).

The `--out.fields` option is a list that can be either a comma-separated list or an [Extended Value](#extended-value-syntax) `Array`.

Individual elements of the list can be:

- **property**: add property to the current list, at this position (a property already in the list is moved)
- `-`**property**: remove property from the current list
- `DEF`: default list of fields (that is the default, when not set), a property already in the list keeps its position
- `ALL`: all fields, a property already in the list keeps its position
- A Ruby `RegEx`: using `@ruby:'/.../'`, or `@re:...` add those matching to the list

The default list of fields (`DEF`) is the one of the command with `--format=table` and `csv`, and all the fields with other formats (`json`, `yaml`...).
With all formats, the option applies to a list of objects and to a single object.
If a single field is selected, only its value is displayed (the list of its values for a list of objects).

To display a **property** inside a complex structure (`Hash`, `Array`), use [dot-path](#dot-path-notation) notation, only with `--format=table` or `csv` (see option `--out.flat`).
With other formats, use a JMESPath multi-select hash with option `--out.query`, for example: `--out.query='[].{name: name, type: directory_user.type}'`.

Examples:

- `a,b,c`: the list of attributes specified as a comma-separated list (overrides the default)
- `@list:,a,b,c`: `Array` [Extended Value](#extended-value-syntax): same as above
- `@json:'["a","b","c"]'`: `Array` [Extended Value](#extended-value-syntax): same as above
- `b,DEF,-a`: default property list, remove `a` and add `b` in first position
- `DEF,b`: default property list, with `b` moved to the end
- `@ruby:'/^server/'`: Display all fields whose name begins with `server`

##### `--out.select` or `--out.query`

Option `--out.select` is shorter for a test of equality, while option `--out.query` accepts any condition.

| Condition                | `--out.select`                                     | `--out.query`                                    |
|--------------------------|----------------------------------------------------|--------------------------------------------------|
| Equal to a `Boolean`     | `@json:'{"ats_admin":true}'`                       | `'[?ats_admin]'`                                 |
| Equal to a `String`      | `@json:'{"name":"Ann"}'`                           | `"[?name=='Ann']"`                               |
| Field of a nested object | `@json:'{"directory_user.type":"active_directory"}'` | `"[?directory_user.type=='active_directory']"` |
| Several conditions (and) | `@json:'{"ats_admin":true,"name":"Ann"}'`          | `"[?ats_admin && name=='Ann']"`                  |
| Negation, or             | Ruby lambda (`@ruby:`)                             | `'[?!ats_admin]'`, or: see [Recipes](#recipes)   |
| Number comparison        | Ruby lambda (`@ruby:`)                             | ``'[?size > `1000000`]'``                        |
| Substring                | Ruby lambda (`@ruby:`)                             | ``'[?contains(email, `@example`)]'``             |
| Choice of fields         | With option `--out.fields`                         | `'[].{name: name, email: email}'`                |
| Count                    | Not possible                                       | `'length(@)'`                                    |

> [!WARNING]
>
> - Values are compared with their type. With `--out.select`, `"true"` (`String`) does not match `true` (`Boolean`). In JMESPath, ``[?ats_admin == `true`]`` matches, but `[?ats_admin == 'true']` does not: `'...'` is a string literal.
> - After `--out.query`, the default fields of the command no longer apply: all the fields of the result are displayed. Choose fields in the expression (multi-select hash), or with option `--out.fields`.
> - Secrets are hidden before `--out.query` is applied, so that the expression cannot reveal them.

##### Recipes

```shell
# Users of Active Directory, with user name and email
ascli shares admin user all list --out.query="[?directory_user.type=='active_directory'].{username: username, email: email}"
# Users without directory (field missing or null)
ascli shares admin user all list --out.query='[?directory_user == null].username'
# Number of ATS administrators
ascli aoc admin user list --out.query='length([?ats_admin])'
# Users who are ATS administrators, or have no email
ascli aoc admin user list --out.query='[?ats_admin || !email].name'
# Emails of a domain, one per line
ascli aoc admin user list --out.query='[?ends_with(email, `@example.com`)].email' --format=text
# Largest file of a folder
ascli node browse / --out.query='max_by([?type==`file`], &size).path'
# Files larger than 1 MB
ascli node browse / --out.query='[?size > `1000000`].{path: path, size: size}'
# Files modified since a date
ascli node browse / --out.query='[?mtime >= `"2025-06-01"`].path'
```

> [!NOTE]
> The JMESPath implementation of `ascli` (gem `jmespath`) also compares strings with `<`, `<=`, `>` and `>=`, which the JMESPath specification defines only for numbers.
> Dates in ISO 8601 format, in the same time zone, are compared in chronological order.

The result in JSON (`--format=json`) can also be processed by other tools, such as [`jq`](https://jqlang.org), whose language differs from JMESPath: for example, `jq 'map(select(.directory_user.type == "active_directory"))'`.

##### Other filters

Some commands provide their own filters:

- [Percent selector](#percent-selector) `%<field>:<value>`: selects a single resource by the value of one of its fields.
- `find` of plugin `node` (gen4) and `aoc files find`: recursive search of files on the client side, with a glob or a Ruby lambda (see [Operation `find`](#operation-find-on-gen4access-key)).
- `faspex5 packages list`: a Ruby lambda as last argument (see [Faspex 5: List packages](#faspex-5-list-packages)).
- `console transfer`: query parameter `filter` (see [Console: List and filter transfers](#console-list-and-filter-transfers)).
- `preview`: options `--filter` and `--skip.folders` (see [Candidate detection](#candidate-detection-for-creation-or-update-or-deletion)).

#### Option: `--out.format`

The style of output can be set using option `--out.format` (or `--format`):

| `format` | Output formatting         |
| -------- | -------- |
| `table`  | Text table (default)      |
| `text`   | Value as `String`         |
| `ruby`   | Ruby code                 |
| `json`   | JSON code                 |
| `jsonpp` | JSON pretty printed       |
| `yaml`   | YAML                      |
| `csv`    | Comma Separated Values    |
| `image`  | URL or data for a [picture/video](#image-and-video-thumbnails) |
| `nagios` | Suitable for Nagios       |

By default, results of type `single_object` and `object_list` are displayed using format `table`.

#### Option: `--out.table`

The way `format`: `table` and `csv` are generated can be customized with option `--out.table` which expects a `Hash`.

For `format=table`, options are the ones described in gem [`terminal-table`](https://github.com/tj/terminal-table).

For example, to display a table with thick Unicode borders:

```shell
ascli config preset overview --out.table=@ruby:'{border: :unicode_thick_edge}'
```

> [!NOTE]
> Other border styles exist, not limited to: `:unicode`, `:unicode_round`.

By default, if the terminal supports Unicode (see [`--out.utf8`](#terminal-rendering-colors-and-utf-8)), then `border=unicode_round` is used.

A special parameter is defined: `str_lst_sep` (`String`), default is `\n`.
It defines how lists of strings are displayed.
Alternatively, set to `,`.

When the output is a terminal, the table is fitted to the terminal width: columns with text (e.g. `description`) are wrapped, the widest first.
If not enough, other columns (names, identifiers) are wrapped too, preferably after a punctuation (`-`, `_`, `.`, `/`).
If the table cannot fit, columns are narrowed to their minimum width (20 characters for text, 10 for others, or heading).
Parameter `width` (`Integer`) sets the maximum table width (e.g. `--out.table.width=100`), also when the output is not a terminal.

For `format=csv`, options are described in gem [`csv`](https://ruby.github.io/csv/CSV.html#class-CSV-label-Options+for+Generating).

For example, to display a CSV with headers and quotes:

```shell
ascli config echo @json:'[{"name":"foo","id":1},{"name":"bar","id":8}]' --format=csv --out.table=@json:'{"headers":true,"force_quotes":true}'
```

#### Option: `--out.flat`: Single level `Hash`

This option controls how object fields are displayed for complex objects.

Effective only when `format` is `table` or `csv` to display `single_object` or `object_list`.

If value is `no`, then object's `field` names are only the first level keys of the `Hash` result and values that are `Hash` are displayed as such in Ruby syntax.

If value is `yes` (default), then objects are "flattened" using [dot-path](#dot-path-notation) notation with a variation:

- Final arrays are displayed as a list of values, one per line (see `str_lst_sep` in `--out.table` above)
- `Array` of `Hash` with only `name` keys are displayed as comma separated list of values
- `Array` of `Hash` with only `name` and `value` keys are displayed like a `Hash` with value of `name` as key.

Example: The result of the command is a single object:

```shell
ascli config echo @json:'{"A":"a","B":[{"name":"B1","value":"b1"},{"name":"B2","value":"b2"}],"C":[{"C1":"c1"},{"C2":"c2"}],"D":{"D1":"d1","D2":"d2"}}'
```

```text
╭────────┬───────╮
│ field  │ value │
╞════════╪═══════╡
│ A      │ a     │
│ B.B1   │ b1    │
│ B.B2   │ b2    │
│ C.0.C1 │ c1    │
│ C.1.C2 │ c2    │
│ D.D1   │ d1    │
│ D.D2   │ d2    │
╰────────┴───────╯
```

For the same command, adding option `--out.flat=no`:

```text
╭───────┬────────────────────────────────────────────────────────────────────────╮
│ field │ value                                                                  │
╞═══════╪════════════════════════════════════════════════════════════════════════╡
│ A     │ a                                                                      │
│ B     │ [{"name" => "B1", "value" => "b1"}, {"name" => "B2", "value" => "b2"}] │
│ C     │ [{"C1" => "c1"}, {"C2" => "c2"}]                                       │
│ D     │ {"D1" => "d1", "D2" => "d2"}                                           │
╰───────┴────────────────────────────────────────────────────────────────────────╯
```

#### Option: `--out.table.pivot`

This option controls how result fields are displayed as columns or lines, when option `format` is set to `table`.
Values are `false` (default), `true` or `single`.
On command line, `no` and `yes` can be used as well (converted to `Boolean`, see [dot-path](#dot-path-notation)), but a structured value (e.g. `--out=@json:'{"table":{"pivot":true}}'`) expects a `Boolean`.
There are two types of results that are affected by this option:

| Result          | Description                                 |
|-----------------|---------------------------------------------|
| `single_object` | A single item with multiple fields.         |
| `object_list`   | A list of items, each with multiple fields. |

An item (object) is displayed in one of those 2 ways:

| Display    | rows   | columns             |
|------------|--------|---------------------|
| Simple     | Fields | `field` and `value` |
| Transposed | Items  | Fields              |

The display of result is as follows:

| Result          | `false`    | `true`      | `single`                            |
|-----------------|------------|-------------|-------------------------------------|
| `single_object` | Simple     | Simple      | Simple                              |
| `object_list`   | Transposed | Simple<br/>(Multiple objects) | Simple if 1 object.<br/>transposed if 2+ objects. |

This parameter can be set as a global default with:

```shell
ascli config preset set GLOBAL out.table.pivot single
```

Examples:

Simulate a result by executing this command:

```shell
ascli config echo @json:'<JSON_VALUE>' --out.table.pivot=<no|yes|single>
```

Example 1: A list of one object

```json
[{"user":{"id":1,"name":"toto"},"project":"blash"}]
```

Display with `no` (Transposed):

```text
╭─────────┬───────────┬─────────╮
│ user.id │ user.name │ project │
╞═════════╪═══════════╪═════════╡
│ 1       │ toto      │ blash   │
╰─────────┴───────────┴─────────╯
```

Display with `yes` and `single` (Simple):

```text
╭───────────┬───────╮
│ field     │ value │
╞═══════════╪═══════╡
│ user.id   │ 1     │
│ user.name │ toto  │
│ project   │ blash │
╰───────────┴───────╯
```

Example 2: A list of two objects:

```json
[{"id":1,"speed":111},{"id":"2","speed":222}]
```

Display with `no` and `single` (Transposed):

```text
╭────┬───────╮
│ id │ speed │
╞════╪═══════╡
│ 1  │ 111   │
│ 2  │ 222   │
╰────┴───────╯
```

Display with `yes` (multiple Simple):

```text
╭───────┬───────╮
│ field │ value │
╞═══════╪═══════╡
│ id    │ 1     │
│ speed │ 111   │
╰───────┴───────╯
╭───────┬───────╮
│ field │ value │
╞═══════╪═══════╡
│ id    │ 2     │
│ speed │ 222   │
╰───────┴───────╯
```

#### Option: `--out.level`: Verbosity of output

Output messages are categorized into three types:

- `info` output contains additional information, such as the number of elements in a table
- `data` output contains the actual output of the command (object, or list of objects)
- `error` output contains error messages

The option `--out.level` controls the level of output:

- `info` displays all messages: `info`, `data`, and `error`
- `data` displays `data` and `error` messages
- `error` displays only error messages

The default depends on the output format: `info` with format `table` (the default format), `data` with the other formats.
A level set explicitly is kept, whatever the order of `--out.level` and `--format` on the command line.

#### Option: `--out.secrets`: Hide or show secrets in results

- If value is `no` (default), then secrets are redacted from command results: replaced with `🔑`, or `***` if the terminal does not support Unicode (see [`--out.utf8`](#terminal-rendering-colors-and-utf-8)).
- If value is `yes`, then secrets are shown in clear in results.

#### Terminal rendering: Colors and UTF-8

By default, `ascli` detects the capabilities of the terminal:

| Option         | Effect when `yes`                                             | Auto-detection (default)                                                       |
|--|--|--|
| `--out.colors` | ANSI colors and styles in results, messages and logs          | `no` if [`NO_COLOR`](https://no-color.org) is set or results are written to a file (`--out.file`), else `yes` if `CLICOLOR_FORCE` is set and not `0`, else `yes` if both `stdout` and `stderr` are terminals, `TERM` is not `dumb` and `CLICOLOR` is not `0` |
| `--out.utf8`   | Unicode characters: table borders, check marks, hidden secrets, symbols in messages, half blocks in images (else ASCII equivalents) | `yes` if `stdout` is a terminal and the locale is UTF-8, or on Windows, the terminal is Windows Terminal, VS Code, Git Bash, ConEmu, or sets `TERM` to `xterm*` |

Set either option to `yes` or `no` to override detection, for example to keep colors when piping to `less -R`, or to get plain ASCII output in a terminal:

```shell
ascli config preset overview --out.colors=no --out.utf8=no
```

> [!NOTE]
> Logs issued before the option is processed (e.g. at startup) use the detected value.

### Polling: Option `poll`

Option `--poll` executes a read-only command several times, and displays its results, for example to wait for a state: a work order complete, a task waiting for a user, a package received.
It replaces a shell loop with `sleep`: arguments are read once (identifiers looked up once), the command runs again in the same process.

Its value is a `Hash` (also with dot-notation, e.g. `--poll.interval=10`):

| Field | Type | Description |
| -------- | -------------- | -------------------------------------------------------------------------------- |
| `errors` | `Enum[String]` | What an error of a run does (e.g. an API error, an entity not found yet).<br/>- `fail`: the command ends with this error.<br/>- `retry`: the error is shown on the status line, and the command runs again, as for a result where `until` is false. If the last run fails, the command ends with its error.<br/>Allowed values: `fail`, `retry`.<br/>Default: `fail`. |
| `interval` | `Number, String` | Time to wait after a run, before the next one. A duration: a number of seconds, or a `String`, e.g. `30s`, `2m`, `1h 30m`, `1d 02:00:00` (rounded down to seconds).<br/>Default: `5`. |
| `max` | `Integer` | Maximum number of runs. No limit by default. |
| `show` | `Enum[String]` | Which results are displayed.<br/>- `change`: the first result, then each result whose display differs from the previous one.<br/>- `each`: every result.<br/>- `last`: only the last result, when polling stops (including when the condition is not met).<br/>Allowed values: `change`, `each`, `last`.<br/>Default: `change`. |
| `timeout` | `Number, String` | Maximum time since the start of the first run. A duration, as `interval`, e.g. `600`, `10m`, `1h`. A last run occurs at this time. No limit by default. With `max`, polling stops at the first limit reached. |
| `until` | `String` | JMESPath expression (https://jmespath.org) evaluated on the JSON view of the result data: after `--select` (for a list of objects), before `--fields` and `--out.query`. Polling stops at the first run where it is true: as in JMESPath, `false`, `null`, empty string, empty list and empty object are false, other values are true. So `@` (the data itself) waits for a non-empty result, e.g. a list with at least one item. The syntax is checked before the first run. If the condition is not met after the last run (`max` or `timeout`), the command fails (exit code 1). |

`interval` and `timeout` are durations: a number of seconds, or a `String` with units `w`, `d`, `h`, `m`, `s`, e.g. `30s`, `2m`, `1h 30m`, `1d 02:00:00`, as for the [HTTP socket parameters](#http-socket-parameters).

```shell
# Wait for a work order to complete, check every 10 seconds, at most 30 times
ascli orchestrator workorders status <WORKORDER_ID> --poll=@json:'{"interval":10,"max":30,"until":"status == `Complete`"}'
# Same, with dot-notation, and a timeout of 10 minutes
ascli orchestrator workorders status <WORKORDER_ID> --poll.interval=10s --poll.timeout=10m --poll.until='status == `Complete`'
# Wait for a task waiting for a user (a non-empty list), display only the last result
ascli orchestrator tasks list --poll=@json:'{"interval":5,"max":60,"until":"@","show":"last"}' --format=json
# Display the status of the resources of a pool, each time it changes, until interrupted (Ctrl-C)
ascli orchestrator pools status <POOL_NAME> --poll.interval=5
```

Behavior:

- Polling stops at the first run where `until` is true, or after `max` runs, or at `timeout`.
- Without `until`, the command runs `max` times (or until `timeout`, or until interrupted), and the exit status is success.
- If `until` is not true after the last run, the command fails with `condition not met after <N> runs` (exit status `1`).
- `until` is evaluated on the data of the result (as seen by `--out.query`: JSON values), after `--out.select`, before `--out.fields` and `--out.query`.
  Expression `@` is true for a non-empty result: e.g. a list with at least one item.
- Options `--format`, `--out.fields`, `--out.select` and `--out.query` apply to each result displayed.
  With `show=change` (default), a result is displayed when its display differs from the previous one.
- Before each result displayed, a status line on `stderr` gives the run number and the time, e.g. `poll: run 3/30 2026-01-02 10:20:30`.
  Output is flushed after each result: it can be read line by line by another program, e.g. with `--format=json` (one line per result).
- An error of a run (e.g. an API error) ends the command with this error, unless `errors` is `retry`: then the run counts as one where `until` is false.
- With option `lock`, the lock is held until polling ends.
- `Ctrl-C` ends polling: with `show=last`, the last result is displayed, and the exit status is `130`.

For safety, option `poll` is refused, before anything is executed, on a command that is not marked read-only: a command that creates, modifies, deletes, sends, starts or cancels something, e.g. `faspex5 packages send`.
Commands named `list`, `show`, `status`, `info`, `health`, `ls`, `browse` and `find` are read-only (except `preview show`, which generates a preview file), and some others, e.g. `orchestrator workflows workorders`, `server du`, `node ssync state`.
It is also refused with options `once_only` (state saved at each run) and `notify.to` (email sent at each run), with format `nagios`, and in [MCP server](#plugin-mcp-model-context-protocol-server) mode (the client calls the tool again instead).

### Exit status

The exit code of `ascli` indicates the category of error, so that scripts can react to it:

| Code | Description |
| ---- | -------------------------------------------------------------------------- |
| `0` | Success |
| `1` | Other error |
| `2` | Command line error: unknown command or option, invalid or missing argument |
| `3` | Authentication or authorization failure: SSH, HTTP 401 or 403, OAuth grant |
| `4` | Resource not found, or several resources match the identifier, HTTP 404 |
| `5` | Transfer failure |
| `6` | Network or TLS failure: name resolution, connection, timeout, certificate |
| `7` | Other error returned by a remote API |
| `130` | Interrupted by user (Ctrl-C) |

With format `nagios`, the exit code is the status of the check: `0` (OK), `1` (WARNING), `2` (CRITICAL), and `3` (UNKNOWN) if the command fails, following the [Nagios plugin guidelines](https://nagios-plugins.org/doc/guidelines.html).

Example:

```bash
ascli aoc files download /report.csv
case $? in
  0) echo 'Downloaded' ;;
  6) echo 'Network failure, retry later' ;;
  *) echo 'Failed' ;;
esac
```

### URL of a Local File

Where `ascli` expects a URL, for example option `sdk.url`, the `url` of a [plugin market](#plugin-markets) or the decoder `@uri:`, a local file or folder is given by a `file:` URL.
What follows `file:///` is the path as it is:

| Path              | Canonical form                 | Short form                 |
|-------------------|--------------------------------|----------------------------|
| Absolute          | `file:////home/user/file.zip`  | `file:/home/user/file.zip` |
| In the home folder | `file:///~/file.zip`          | `file:~/file.zip`          |
| Relative to the current folder | `file:///mydir/file.zip` | `file:mydir/file.zip` |

> [!WARNING]
> An absolute path starts with `/`, so its canonical form has **four** slashes: `file:///home/user/file.zip`, with three slashes, is the relative path `home/user/file.zip`.
> In a web browser, the same URL is an absolute path.

The `file:` URI of a [growing file](#syntax-of-the-file-uri) is read by `ascp`, not by `ascli`: `~/` is not replaced in it.

### Extended Value Syntax

An **Extended Value** is a structured value - typically a `Hash` (key/value dictionary) or `Array`, potentially nested - that is passed on the command line wherever a simple string is not sufficient.

Most options and arguments are specified by a simple string (for example, `username` or `url`).
However, some situations require a complex structure:

- An option expects a **structured value** (`Hash`, `Array`) rather than a plain string.
- The value is too long or complex to type inline (for example, a PEM private key, a JSON body).
- The value must be **read from a file, an environment variable, or a URL** at runtime rather than embedded in the command.
- The value needs **type coercion**: for example, an integer `1` instead of the string `"1"`, or a boolean `true`.

The **Extended Value** syntax addresses all of these needs with a uniform, composable mechanism.
It lets you specify **what the value is** and **how to obtain or decode it**, entirely on the command line.

#### Syntax and Decoders

The syntax is:

```text
<0 or more decoders><some text value or nothing>
```

Decoders act like a function with its parameter on right-hand side and are recognized by the prefix: `@` and suffix `:`

```text
@<NAME>:
```

##### Available Decoders

The following decoders are supported:

| Decoder  | Parameter| Returns  | Description                                                                              |
|----------|----------|----------|------------------------------------------------------------------------------------------|
| `base64` | `String` | `String` | Decode a base64 encoded string. |
| `csvt`   | `String` | `Array`  | Decode a titled CSV value. |
| `date`   | `String` | `String` | Date and time in UTC, ISO 8601 (e.g. `2026-11-27T09:00:00Z`): an absolute date, or a keyword with an optional duration, e.g. `now-24h`. See [Dates](#dates). |
| `env`    | `String` | `String` | Read from the named environment variable, an error if it is not set. For example, `--password=@env:MYPASSVAR` |
| `file`   | `String` | `String` | Read value from specified file (prefix `~/` is replaced with the user's home folder). For example, `--key=@file:~/.ssh/mykey` |
| `json`   | `String` | Any      | Decode JSON values. Convenient to provide complex structures. |
| `lines`  | `String` | `Array`  | Split a string in multiple lines and return an `Array`. |
| `list`   | `String` | `Array`  | Split a string in multiple items taking first character as separator and return an `Array`. |
| `none`   | None     | Nil      | A `null` value. |
| `path`   | `String` | `String` | Performs path expansion on specified path (prefix `~/` is replaced with the user's home folder). For example, `--config-file=@path:~/sample_config.yml` |
| `preset` | `String` | Any      | Get value from configuration file using [dot-path](#dot-path-notation) notation: a whole preset (`Hash`) or a single value. |
| `extend` | `String` | `String` | Evaluates embedded [Extended Value](#extended-value-syntax) syntax in string. |
| `re`     | `String` | `Regexp` | Ruby Regular Expression (short for `@ruby:/.../`) |
| `ruby`   | `String` | Any      | Execute specified Ruby code. |
| `s`      | Any      | `String` | Converts argument to `String`. |
| `secret` | `String` | `String` | Ask password interactively: on terminal (hides input), or on a web page if option `ui` is `graphical`. Argument is the prompt. |
| `stdin`  | `String` | `String` | Read from stdin. Argument: `<empty>` (text), `bin` (binary), `chomp` (text without the last end of line), or `stream` (read by a command that reads a file, see [Standard Input](#standard-input)). |
| `uri`    | `String` | `String` | Read value from specified URL. Supported schemes: `http:`, `https:`, `data:`, `file:`. For example, `--http.proxy.pac=@uri:http://serv/f.pac` or `--key=@uri:file:/path/to/key.pem` |
| `val`    | `String` | `String` | Prevent decoding by the decoders on the right. For example, `--key=@val:@file:foo` sets the option `key` to value `@file:foo`. |
| `vault`  | `String` | `String` | Read a secret from the [Secret Vault](#secret-vault): `<label>.<field>`, or a [reference](#vault-secret-references) `//<store>/<path>[?<options>][#<field>]`. For example, `--password=@vault:my_label.password` |
| `yaml`   | `String` | Any      | Decode YAML. |
| `zlib`   | `String` | `String` | Decompress data using zlib. |
| `<empty>`| `String` | Any      | The **dot-path** modifier: argument `@:` collects the following positional arguments as `key.subkey=value` assignments and builds a `Hash` or `Array` using [dot-path](#dot-path-notation) notation. Shell-friendly alternative to `@json:` for structured values.<br/>Argument is the end marker: `<empty>` for `END`, or a custom marker (e.g. `@:STOP`). Use the end marker to stop collection when further positional arguments must follow.<br/>See [Positional Arguments with Dot-path](#positional-arguments-with-dot-path) for full syntax. |

> [!NOTE]
> A few commands support a value of type `Proc` (lambda expression).
> For example, the [Extended Value](#extended-value-syntax) `@ruby:'->(i){i["attr"]}'` is a lambda expression that returns the value for key `attr` of the `Hash` parameter named `i`.

**Chaining rule**: When multiple decoders are combined, they are applied right-to-left: the rightmost decoder runs first on the literal string, and each decoder to its left receives the output of the one to its right.

To display the result of an [Extended Value](#extended-value-syntax), use the `config echo` command.

The `extend` decoder is useful to evaluate embedded [Extended Value](#extended-value-syntax) syntax in a string.
It expects a `@` to close the embedded [Extended Value](#extended-value-syntax) syntax: `@vault:my_label.password@`.
A value inserted by `extend` is not evaluated again: `@extend:@file:<PATH>@` inserts the content of the file as is.
If the text on the right of `@extend:` is a single [Extended Value](#extended-value-syntax) without closing `@` (for example `@extend:@file:<PATH>`), it is decoded first, and embedded values in the result are then evaluated.

> [!NOTE]
> `@preset:` and `@vault:` are not supported on the command line for global options evaluated before the configuration is loaded, for example options `out` and `log`: an error is displayed.

Example: a JSON file whose values are read from the [vault](#secret-vault):

```json
{"title":"Report","recipients":["@vault:my_label.username@"]}
```

```shell
ascli config echo @json:@extend:@file:<PATH>
```

In the file, an embedded value without closing `@` (`"@vault:my_label.username"`) is not evaluated: it stays a string, and `@json:@file:<PATH>` does not evaluate values inside the JSON.

##### Dates

`@date:` gives a date and time in UTC, in the ISO 8601 format accepted by most APIs, e.g. `2026-11-27T09:00:00Z`.
Its argument is either:

- An absolute date, in a format of Ruby's `Time.parse`, e.g. `2026-11-27 10:00:00`, `2026-11-27`, `2026-11-27T10:00:00+01:00`, `Nov 27 10:00`, or `10:00` (today).
  It is in local time, unless a time zone is given.
- A keyword: `now`, or `today`, `yesterday`, `tomorrow` (at midnight, local time), optionally followed by `-` (in the past) or `+` (in the future) and a duration, as in the date math of Elasticsearch or Grafana.
  A duration is a number of seconds, or a value with units `w`, `d`, `h`, `m`, `s`, `ms`, `us` (e.g. `2w`, `1h30m`), or `1d 02:00:00`.

| Value | Date |
|-------|------|
| `now` | Current time |
| `now-24h` | 24 hours ago |
| `now+1w` | In one week |
| `today+9h` | Today at 9:00 |
| `yesterday` | Yesterday at midnight |

A duration alone, without a keyword (e.g. `24h`, `-24h` or `3600`), is refused: use `now-24h`.
A number of 8 digits or more is a date, in the ISO 8601 basic format, e.g. `20261127`.

Inside a structure, use `@extend:`, for example a query of users not logged in for 2 years:

```shell
ascli config echo @json:@extend:'{"q":"last_login_at:<@date:now-730d@"}'
```

```json
{"q":"last_login_at:<2024-11-27T09:00:00Z"}
```

Option `parser` allows definition of a default parser when the positional parameter or option expects a `Hash` or `Array`.
For example, with `--parser=json`, the parameter `{}` will be parsed as an empty JSON Hash, even without prefix `@json:`.

##### Standard Input

`@stdin:` reads the standard input when the value is evaluated, for any option or argument, and the content can be decoded, for example `@json:@stdin:` or `@lines:@stdin:`.

A command that reads a file (`config ascp logs`, `sync logs`) can read the standard input instead: give the argument `-`, short for `@stdin:stream`.
The command reads it as it reads a file, for example a log compressed with gzip is detected:

```shell
zcat /var/log/aspera.log-2026*.gz | ascli config ascp logs summary -
```

`@stdin:stream` is refused by other options and arguments, and with a decoder (e.g. `@json:@stdin:stream`): use `@stdin:`.
For other commands, `-` is a file name.
Both are refused in [MCP server](#plugin-mcp-model-context-protocol-server) mode, where the standard input is the stream of the protocol.

#### Syntax Equivalences

There are four main ways to express a structured value (for example, a `Hash` with two keys).
They are all equivalent and produce the same result:

| Syntax | Example | Best for |
|--------|---------|----------|
| `@json:` | `@json:'{"name":"alice","age":30}'` | Scripts, API payloads, copy-paste from docs |
| `@yaml:` | `@yaml:@stdin:` + here-doc | Multi-line or deeply nested structures |
| `@ruby:` | `@ruby:'{"name"=>"alice","age"=>30}'` | Advanced use: lambdas, file reads, logic |
| dot-path (`key.subkey=value`) via `@:` | `@: name=alice age=30` | Interactive CLI, simple structures, no quoting |

All four examples above produce the same `Hash`: `{"name" => "alice", "age" => 30}`.

```shell
ascli config echo @json:'{"name":"alice","age":30}' --format=json
ascli config echo @ruby:'{"name"=>"alice","age"=>30}' --format=json
ascli config echo @: name=alice age=30 --format=json
```

```json
{"name":"alice","age":30}
```

> [!NOTE]
> The dot-path form (`key.subkey=value` assignments via `@:`) does **not** need quotes for simple string values and is the most shell-friendly.
> The `@json:` form requires enclosing in single quotes to protect `"` from the shell.
> The `@ruby:` form accepts both single and double quotes and supports arbitrary Ruby expressions.
> The `@yaml:` form is most convenient when combined with a shell **here-document** (`<<EOF`).

> [!WARNING]
> `@ruby:` executes Ruby code with all the rights of the user who runs `ascli`: it is not a sandbox.
> Do not build its value from data that you do not trust, for example a file name or a value received from another system.
> It is refused at levels `medium` and `high` of option `security`, see [Security Level](#security-level).

##### Equivalences: Positional Parameter vs Option

The same `Hash` value `{"a":1,"b":"two"}` can be expressed differently depending on whether it is supplied as a **positional parameter** or as an **option**.

**As a positional parameter** (argument to a command):

```shell
# JSON form
some_command @json:'{"a":1,"b":"two"}'
# Dot-path form (END is optional when no positional argument follows)
some_command @: a=1 b=two
some_command @: a=1 b=two END
```

**As an option** named `opt`:

```shell
# JSON form
--opt=@json:'{"a":1,"b":"two"}'
# Dot-path form via option name (each key as a separate option flag)
--opt.a=1 --opt.b=two
# Dot-path form via option value (consumes following positional arguments)
--opt=@: a=1 b=two END
```

> [!NOTE]
> `--opt.a=1 --opt.b=two` and `--opt=@json:'{"a":1,"b":"two"}'` and `--opt=@: a=1 b=two` all produce the same `Hash` assigned to option `opt`.
> The `--opt.key=value` form is the most concise when only a few keys need to be set.
> Use `END` with `@:` when further positional arguments follow on the command line; it is optional otherwise.

#### Which Syntax to Choose?

**When in doubt: start with dot-path** (`--opt.key=value` for options, `@: key=value` for positional arguments).
It requires no quoting, auto-converts types, and reads naturally on the command line.
Switch to `@json:` when you already have a JSON payload from an API doc or external tool.

| Context | Recommended syntax | Reason |
|---------|--------------------|--------|
| Interactive CLI, simple values | dot-path `key.subkey=value` via `@:` or `--opt.key=value` | No quoting needed, auto-typed, readable |
| Shell scripts, API payloads | `@json:` | Standard, portable, easy to copy from API docs |
| Multi-line or nested structures in scripts | `@yaml:` + `@stdin:` heredoc | Readable, no escaping |
| Dynamic values, lambdas, file reads | `@ruby:` | Full Ruby expressiveness |

#### Common Usage Examples

Example: Create a `Hash` value - for a small structure, the dot-path `key.subkey=value` form (via `@:`) is simpler; for larger or API-sourced structures, use `@json:`:

```shell
ascli config echo @: key1=value1 key2=value2
ascli config echo @json:'{"key1":"value1","key2":"value2"}'
```

Example: read the content of the specified file, then, base64 decode, then unzip:

```shell
ascli config echo @zlib:@base64:@file:myfile.dat
```

Example: Create a `Hash` value with one key and the value is read from a file:

```shell
ascli config echo @ruby:'{"token_verification_key"=>File.read("mykey.txt")}'
```

Example: read a CSV file and create an `Array` of `Hash` for bulk provisioning:

```shell
cat test.csv
```

```text
name,email
lolo,laurent@example.com
toto,titi@tutu.tata
```

```shell
ascli config echo @csvt:@file:test.csv
```

```text
╭──────┬─────────────────────╮
│ name │ email               │
╞══════╪═════════════════════╡
│ lolo │ laurent@example.com │
│ toto │ titi@tutu.tata      │
╰──────┴─────────────────────╯
```

Example: create a `Hash` with values coming from a preset named `config`

```shell
ascli config echo @json:@extend:'{"hello":true,"version":"@preset:config.version@"}'
```

```text
╭─────────┬────────╮
│ field   │ value  │
╞═════════╪════════╡
│ hello   │ true   │
│ version │ 4.21.1 │
╰─────────┴────────╯
```

Example: Create a `Hash` from YAML provided as shell **Here document**:

```shell
ascli config echo @yaml:@stdin: --format=json<<EOF
key1: value1
key2:
- item1
- item2
key3:
  key4: value4
  key5: value5
EOF
```

```json
{"key1":"value1","key2":["item1","item2"],"key3":{"key4":"value4","key5":"value5"}}
```

#### Schema Discovery with `help`

Any option or **Command Parameter** that expects a `Hash` value accepts the special value `help`.
Instead of performing the action, `ascli` displays the schema of the expected `Hash` as a table (field name, type, description), then exits with an error.

When a mandatory `Hash` argument is missing, `ascli` automatically hints to use `help`:

```shell
ascli aoc packages send
```

```text
ERRR Missing: Missing argument: package (Hash)
HINT:Give `help` as argument to retrieve the schema of the missing argument.
```

Following the hint and passing `help` as the argument displays the schema:

```shell
ascli aoc packages send help
```

```text
INFO Schema: argument: package (Hash)
╭───────────────────────┬────────┬──────────┬────────────────────────────────────────────────────────────────────────────────────────────╮
│ name                  │ type   │ required │ description                                                                                │
╞═══════════════════════╪════════╪══════════╪════════════════════════════════════════════════════════════════════════════════════════════╡
│ bcc_recipients        │ array  │ false    │ <empty string>                                                                             │
│ bcc_recipients[].id   │ string │ true     │ The ID of the recipient.                                                                   │
│ bcc_recipients[].type │ enum   │ false    │ The entity type of the recipient.                                                          │
│                       │        │          │ Allowed: user, group                                                                       │
│ name                  │ string │ true     │ Package name. Required for POST. Optional for PUT.                                         │
│ note                  │ string │ false    │ The sender's message to recipients to include with the package. Maximum characters: 65535. │
│ recipients            │ array  │ false    │ <empty string>                                                                             │
│ recipients[].id       │ string │ true     │ The ID of the recipient.                                                                   │
│ recipients[].type     │ enum   │ false    │ The entity type of the recipient.                                                          │
│                       │        │          │ Allowed: user, group                                                                       │
...
╰───────────────────────┴────────┴──────────┴────────────────────────────────────────────────────────────────────────────────────────────╯
```

The same applies to options: display the schema of the transfer-spec option `ts`:

```shell
ascli --ts=help
```

```text
INFO Schema: option: ts
╭─────────────────────┬─────────┬──────────┬────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╮
│ name                │ type    │ required │ description                                                                                                            │
╞═════════════════════╪═════════╪══════════╪════════════════════════════════════════════════════════════════════════════════════════════════════════════════════════╡
│ apply_local_docroot │ boolean │ false    │ Apply local docroot to source paths.                                                                                   │
│ cipher              │ enum    │ false    │ In transit encryption algorithms.                                                                                      │
│                     │         │          │ Allowed: none, aes-128, aes-192, aes-256, aes-128-cfb, aes-192-cfb, aes-256-cfb, aes-128-gcm, aes-192-gcm, aes-256-gcm │
│ authentication      │ string  │ false    │ Set to `token` for SSH bypass keys, else password asked if not provided.                                               │
...
╰─────────────────────┴─────────┴──────────┴────────────────────────────────────────────────────────────────────────────────────────────────────────────────────────╯
```

This works for any `Hash` option or positional parameter that has a defined schema.

#### Schema Validation

The value of an option or **Command Parameter** with a schema defined by `ascli` (e.g. options `ts`, `transfer`, `out`, `http`, argument of `orchestrator workflows start`) is validated against it before the action.
An invalid value is rejected with the path of the invalid element and the reason:

```shell
ascli config echo 1 --ts=@json:'{"direction":"sideways"}'
```

```text
ERRR Argument: Option ts: value at `/direction` is not one of: ["send", "receive"] (use --ts=help for schema)
Use option -h to get help.
```

Option values are merged from several sources (presets, command line), so mandatory fields are not checked for options.
Request bodies of product APIs (e.g. `create` and `modify` commands) are not validated by `ascli`: the API validates them.

#### Testing Extended Value

Two complementary commands help verify that a value is parsed as expected:

| What to check | Tool | How |
|---|---|---|
| Value of a **positional parameter** | `config echo` | Pass the expression as the sole argument |
| Value of an **option** | `--show-config` | Append `--show-config` to any command line |

**Checking a positional parameter with `config echo`**:

`config echo` takes exactly **one** argument which can use the [Extended Value](#extended-value-syntax) syntax, and displays its parsed value.
Unprocessed command line arguments are shown in the error message.

```shell
ascli config echo @json:'{"a":1,"b":"two"}' --format=json
ascli config echo @: a=1 b=two --format=json
```

```json
{"a":1,"b":"two"}
```

> [!NOTE]
> The value is shown after both shell command-line parsing and `ascli` [Extended Value](#extended-value-syntax) parsing.

Example: the shell parses three arguments (`1`, `2`, `3`), but `config echo` only processes the first:

```shell
ascli config echo 1 2 3
```

```text
1
ERRR Argument: unprocessed values: ["2", "3"]
```

**Checking an option value with `--show-config`**:

Adding `--show-config` to any command line performs a dry run and displays the resolved value of all options that would be used, without executing the command.

To display a specific option, add `--fields=<option_name>`.
Add `--out.flat=no` when the option holds a structured value (`Hash`, `Array`) to display it as-is rather than flattened into dot-path keys:

```shell
ascli --opt=@json:'{"a":1,"b":"two"}' some_plugin --show-config --fields=opt --out.flat=no
ascli --opt.a=1 --opt.b=two some_plugin --show-config --fields=opt --out.flat=no
```

Both lines above display the same resolved value for option `opt`.

In the following examples (using a POSIX shell, such as `bash`), several equivalent commands are provided.
For all examples, most special character handling is not specific to `ascli`:
It depends on the underlying syntax: shell, JSON, and so on.
Depending on the case, a different `format` option is used to display the actual value.

For example, in the simple string `Hello World`, the space character is special for the shell, so it must be escaped so that a single value is represented.

Double quotes are processed by the shell to create a single string argument.
For **POSIX shells**, single quotes can also be used in this case, or protect the special character ` ` (space) with a backslash.

```shell
ascli config echo "Hello World" --format=text
ascli config echo 'Hello World' --format=text
ascli config echo Hello\ World --format=text
```

```text
Hello World
```

### Security Level

On the command line, `ascli` can do anything that the user running it is allowed to do.
Option `security` restricts the features that access local resources or execute code, for example, when commands come from another program, such as an MCP client (see [MCP Security](#security)).
It is a `Hash` with the following keys:

| Key | Type | Default | Description |
|-----|-----|-----|-----|
| `level` | `string` | `low` | `low`, `medium`, or `high` |
| `allowed_paths` | `Array<string>` | - | With level `medium`: files and folders that `@file:` can read |
| `writable_paths` | `Array<string>` | - | With levels `medium` and `high`: folders where files can be written |

| Level | `@file:` | `@ruby:`, `@uri:`, `@env:`, and `@zlib:` | Secret processed by another extended value | Write files | Features that execute code |
|---|---|---|---|---|---|
| `low` | Allowed | Allowed | Allowed | Allowed | Allowed |
| `medium` | Only files in `allowed_paths` | Refused | Refused | Only in `writable_paths` | Refused |
| `high` | Refused | Refused | Refused | Only in `writable_paths` | Refused |

With level `medium`, the real path of the file is checked: a symbolic link leading outside of `allowed_paths` is refused.

`@zlib:` is refused with levels `medium` and `high`: a small value can decompress to gigabytes and exhaust the memory of the system.

With levels `medium` and `high`, files are written only in `writable_paths` (none by default): downloaded files (`config download`, and, at level `medium`, transfers that receive files on the local host), because a file written where the client chooses could replace a file that is used later, for example a plugin or a shell startup file.
The real path of the folder is checked: neither `..` nor a symbolic link leading outside of `writable_paths` is accepted.
For a transfer that receives files on the local host, the `destination` of a pair of `paths` (`--src-type=pair`, option `ts`, or given by the server) is checked in the same way, and `symlink_policy` set to `copy` or `copy+force` is refused: the links of the server would be created on the local host, where they lead anywhere.

In the same way, at level `medium`, the local files that a transfer sends (upload) must be in `allowed_paths`: the sources given on the command line, with option `sources`, or in `paths` of option `ts` (relative to `source_root` of option `ts`, if set).
Their real path is checked (a symbolic link leading outside of `allowed_paths` is refused), and they are sent with the path given (the name at the destination is unchanged).
The links found in a folder to send are followed by `ascp` (parameter `symlink_policy` of the transfer spec, `follow` by default): each of them, at any depth, must lead inside `allowed_paths`, else the transfer is refused. To send the folder without following its links, set `symlink_policy` to `skip` or `copy` in option `ts`.
The parameters of option `ts` that remove or move the sources once sent (`remove_after_transfer`, `move_after_transfer`, `delete_source`, `remove_empty_directories`, `remove_empty_source_directory`, `remove_skipped`) write local files: the sources, the folder where they are moved, and the folders removed when empty (the folder of a source that is a file, `src_base`) must be in `writable_paths`.
Not checked: a source `faux://` (generated by `ascp`), a file generated by the command itself (for example a preview), and the sources of an agent that reads the files of a remote host (agent `node`, or `transferd` with the `url` of a remote host).

A `sync` command runs `async` on the local host: it is refused at level `high`, and at level `medium` the parameters of `async` (`sync_info`) that act on the local host are checked in the same way.
The local folder must be in `allowed_paths` when it is pushed (`push`, `bidi`), and in `writable_paths` when it is written (`pull`, `bidi`, or `remove_after_transfer`).
The database of the session is written in `local_db_dir`, by default in the local folder: it must be in `writable_paths` (to push a folder that is only in `allowed_paths`, set `local_db_dir`).
The other local paths are checked too: written in `writable_paths` (`local_keep_dir`, `log.local_dir`, `manifest_path`, `alt_logdir`), read in `allowed_paths` (`private_key_paths`, `local_mount_signature`, and the file of a filter with rule `include_from` or `exclude_from`).
Symbolic links must not lead outside of these folders: `symbolic_links` set to `follow` is refused when the local folder is pushed, and `copy` when it is written, where the default is then `skip`.
These rules apply to both formats of `sync_info` (`conf` and `args`).
Available at level `low` only: `ascp_dir`, `transport.raw_options` (any `ascp` option), `watchd`, `local_apply_docroot`, `local_db_store_dir`, and a key that is not a known parameter (it would be given as is to `async`).

A command that reads or writes a local path given by the client checks it against the security level, like `@file:`: the content read (for example `config ascp logs`, `preview show`, `orchestrator workflows import` and `check_import`, `orchestrator plugins spec` with a local `plugin_specs`, `config sync admin`, an image displayed from a local file), or the file written (for example `config genkey`, `config download`).
A path read is refused at level `high`, and at level `medium` it must be in `allowed_paths`: a path that does not exist and a path outside those give the same error, so the existence of a file is not revealed.
A path written must be in `writable_paths`, at levels `medium` and `high`.
At level `medium`, a file or folder found in a folder given to a command (for example `config ascp logs <folder>`) is skipped when its real path is outside of `allowed_paths` (a symbolic link), and the database of `sync admin` is checked also when its folder is given in `sync_info` (`local_db_dir`).
The argument `-` is the standard input (`@stdin:stream`) only for `config ascp logs` and `sync logs` (refused in MCP server mode, as `@stdin:`, see [Standard Input](#standard-input)); for other commands, `-` is a file name, checked as any path.

> [!NOTE]
> A transfer that uses a remote agent (`node`, or `transferd` attached to a remote daemon) sends and receives the files on the host of the agent, not the local host: those paths are not local, and are not restricted by the security level.
> At level `high`, a transfer that would run on the local host is refused (see below).

The same applies to `@file:<path>` in the parameters of stores of option `vault`, and in option `vault_password` (for example, `token`), although the file is read when used, not when the option is evaluated.
A store of type `command` executes a program: at levels `medium` and `high`, option `vault` is refused if it has one, also when it comes from the configuration.

A secret (read by `@secret:`, `@vault:`, or `@preset:`) is hidden in results by its value: processed by another extended value, it could be revealed (for example, split by `@list:@vault:...`, or with a short value in a text by `@extend:`).
With levels `medium` and `high`, a secret must be the whole value of an option or argument, for example `@preset:<PRESET_NAME>.password` for option `password`.

At levels `medium` and `high`, a secret of the configuration of the server is sent only to a URL of its configuration: a secret (an option whose name denotes a secret, for example `password`, `client_secret`, `private_key`, `passphrase`, `apikey`, `api_key`, `secret`) read from a preset or from the vault, or set in the environment, is refused when option `url` is neither read from the configuration nor set in the environment.
For `cos`, option `apikey` is sent to option `identity`, and the token obtained with it to option `endpoint`, which also receives option `crn`: these options are checked instead of `url`.
Option `secret` (secret of an access key) is checked against the URL that receives it: the URL of the access key, for example that of a node returned by Aspera on Cloud (`aoc admin node do`, files of a node with Basic authentication), which a client can change, not option `url`.
A secret of the configuration is refused for a node whose URL is not in the configuration: set option `secret` to `PRESET` (see [Configuration Finder](#configuration-finder)), with a preset for the node.
With Basic authentication, the token of the transfers holds the secret: it goes to the host of the node, and to another host given by Aspera on Cloud (transfer endpoint of the node, other node of `files transfer push|pull`) only if that host is in the configuration.
The value is checked, whatever the way it is given: `--preset=<PRESET_NAME>` with another `--url`, a reference to the secret (`@preset:<PRESET_NAME>.password` or `@vault:...`) as value of option `password` with another `--url`, or a preset given as a `Hash` (`--preset=@json:...`) that refers to a secret of the configuration.
The same URL as the one of the preset, given on the command line, is accepted, and so is a secret given by the client itself.
The same applies to the keys of an option that is a `Hash` with a secret (a key whose name denotes a secret, for example `password`, `api_key`, at any depth) and the host that receives it: key `url`, for example the parameters of agent `node` of option `transfer` (`--transfer=@preset:<PRESET_NAME> --transfer.url=...` is refused), and the endpoint of `transferd` commands, made of options `url` and `api_key` and of the keys of option `transfer`.
The same applies to a command argument that is a `Hash` (or a list), for example a preset given whole as the body of a request (`node access_keys create @preset:<PRESET_NAME>`): its secrets go to its key `url` and to option `url`.
For option `smtp`, the host is key `server` (`--preset=<PRESET_NAME> --smtp.server=...` is refused when the preset has the password), and, for the secrets of key `oauth`, also its key `base_url`.
For option `service_credentials` of `cos`, the hosts are its key `endpoints` (the token goes to the storage endpoint found there) and option `identity` (it receives `apikey`).
For option `ssh` of plugin `server` (and deprecated `ssh_options`), the host is option `url`.
Its keys that are not in its schema (for example `proxy`, `config`, `verify_host_key`) and `use_agent` are available at level `low` only, and option `ssh_keys` is a path read like `@file:` (a key path of the configuration is used only with a `url` of the configuration).
With a `url` that is not in the configuration, the implicit SSH credentials of the operator are not used: default keys (`~/.ssh/id_*`), `~/.ssh/config`, `ssh-agent`, and keys of `ssh_options` (`keys`, `key_data`): only the keys of option `ssh_keys`.
And the credentials of the transfer spec of a command (`remote_password`, `token`, `ssh_private_key`, `ssh_private_key_passphrase`, and a key file of the configuration: `ssh_private_key_path`), for example the password of a `server` preset or a token of the application, are not sent to another `remote_host` given in option `ts`, unless that host is in the configuration (for example, option `ts` in a preset), or the credentials are given in `ts` with it.
The same applies to a proxy given in option `ts` (`proxy`, `fasp_proxy`, `http_fallback_proxy`), as it could intercept the credentials, to parameter `remote_hosts` of agent `connect`, and, for the `sync` commands, to the remote host and proxy given in the parameters of `async`.
In the same way, the transfer agent at the `url` of option `transfer` (`node`, `httpgw`, `transferd` with an address other than `:0`, where a daemon may already listen) receives the final transfer spec: the transfer is refused when that `url` is not in the configuration and the transfer spec has a secret that the client does not give in option `ts`: the credentials above, and `content_protection_password`, `password` (node), `http_fallback_proxy.password` (for example, option `ts` in a preset).
An agent without `url` (for example, the HTTP Gateway of the application, the default `node` preset) and an agent chosen by the command (for example, the node of a transfer between nodes of Aspera on Cloud) are not checked.
In addition to the options and arguments, each request of a REST API or for an OAuth token is checked just before it is sent: it is refused if any part of it (URL, headers, query, body) contains a secret of the configuration, or if a private key of the configuration signs it, unless the scheme, host and port are those of a URL of the configuration, or of a service known by the plugin (for example, IBM Cloud IAM for `cos`, or the API of Aspera on Cloud for the URL of the organization in the configuration).
So a secret given as an identifier, as a user name, or under a key whose name does not denote a secret (for example, `name=@preset:<PRESET_NAME>.password`) is refused too.
The other connections are checked in the same way, just before they are opened: commands executed over SSH (password, private key, command), email (option `smtp`), proxy of option `http`, HTTP Gateway, `transferd` daemon, and transfers: any parameter of the transfer spec that has a secret of the configuration, sent to the remote host or through a proxy.
For SSH, email and transfers, only the host is compared with the configuration.
The remote host given by the application is accepted, unless the URL of the application is given by the client.
A secret shorter than 12 characters may be a common word: it is found only as the value of a key whose name denotes a secret.
This prevents a client that drives `ascli` (for example through the MCP server) from redirecting the saved credentials of the server to a host that it chooses.
A secret of a preset sent to the URL of another preset of the configuration, or to a service known by a plugin, is not refused.

At levels `medium` and `high`, the configuration is read-only: commands that change presets or the vault are refused (see the table below), and the configuration file is not saved when a command changed it.
So its presets are the ones of the operator: a client cannot add its own URL to a preset that holds a secret, or copy a secret to a preset of its own.
Change the configuration at level `low`, for example on the command line, before starting the MCP server.
At these levels, the commands that show the configuration show the names of its values, and only the values that tell which service and account it is for.
For a preset (`config preset show`, `get`, `overview` and `lookup`): `url`, `username` and comments (`_comment`); sections `default` and `config` are shown whole.
For an entry of the vault (`config vault show` and `list`): `label`, `id`, `url`, `username` and `description`.
The other texts and numbers are hidden, like secrets: a secret is known by its name (for example `password`), but it can be stored under any name (for example `key`).
A client selects a preset by its name (`--preset=<PRESET_NAME>`): it does not need its values.
This rule is for the commands that show the configuration: it does not protect the values of a preset from a client.
A command that refers to a preset shows its values, for example `config echo @preset:<PRESET_NAME>` or `config echo @preset:<PRESET_NAME>.<KEY>`: a value is then hidden only when its name denotes a secret.
So store a secret under such a name (`password`, `secret`, `token`, `api_key`...), or in the [vault](#secret-vault).

Features that execute code (own, or downloaded), load code, write a file chosen by the client, or change the configuration, are available only at level `low`:

| Feature | Why |
|---|---|
| Option `notify`, key `template` (and deprecated option `notify_template`) | ERB template: Ruby code |
| Option `http`, key `proxy.pac` (and deprecated option `fpac`) | Proxy auto configuration: JavaScript code |
| Option `ui`, key `command` | Command executed to open a URL |
| Option `sdk`, keys `url`, `locations` and `folder` (and deprecated options `sdk_url`, `locations_url`, `sdk_folder`) | The SDK, including `ascp`, is downloaded from this location, then executed, or executed from this folder |
| Option `out`, key `file` (and `output`), option `pid_file` | Write (or truncate, or delete) a file chosen by the client |
| Option `temp`, key `folder` (and deprecated option `temp_folder`), option `lock`, keys `file` and `port` (and deprecated option `lock_port`), also as a plain value (`--temp=<FOLDER>`, `--lock=<PORT>`) | Folder of temporary files, file created, or local port opened, chosen by the client |
| Option `out`, key `secrets` (and deprecated option `show_secrets`) | Secrets in clear in the results: those of the configuration are the ones of the operator |
| Option `log`, key `secrets` (and deprecated option `log_secrets`) | Secrets in clear in the logs of the process, that are the ones of the operator (for example, the logs of the MCP server) |
| Option `home` | Configuration folder: its presets, and its folder `plugins` (Ruby code) are used |
| Option `config_file` | Configuration file: its presets are used, and a command that changes presets writes it |
| Commands that change the configuration: `config preset set`, `delete`, `unset`, `initialize`, `update`, `ask`, `secure`, `config wizard`, `config initdemo`, `config vault create`, `delete`, `import`, `password` | The presets and the vault are the ones of the operator: changed by a client, a secret of the server could be sent to a host of the client |
| Command `config open` | Starts the editor on the configuration file |
| Command `config test throw` | Raises an exception chosen by the client: some stop the server |
| Command `config tokens flush` | Deletes the cache of tokens of the operator (files) |
| Commands `transferd install`, `transferd download`, `transferd service install`, `configure`, `uninstall`, `use` (and deprecated `config ascp install`) | Download executables, run them (not `download`), write the files of a system service |
| Command `node asperabrowser` | Starts the browser, and gives the credentials of the node to the web application of option `asperabrowserurl` |
| URL scheme `local:` of plugin `server` | Runs `ascmd` on the local host, on local files |
| Options `vault` and `vault_password` | Secret stores of `@vault:`: a file store is created and written at the path given, other stores connect to the server given |
| Stores of type `command` of option `vault`, also when read from the configuration | Executes the program given in the parameters of the store: option `vault` is refused if one of its stores has this type |
| Option `plugin`, keys `folder` and `market` (and deprecated option `plugin_folder`) | Plugins are Ruby code: the folders where they are looked up, and the markets where they are found |
| Plugins of the folders of option `plugin.folder` (by default, folder `plugins` of the configuration folder) | Ruby code: not loaded at other levels, also if the file was there before |
| Command `config plugins create` | Creates Ruby code, loaded as a plugin |
| Command `faspex5 postprocessing` | Executes scripts, or Ruby code |
| Commands `node emulator` (`simulator`), `aoc gateway`, `faspex5 gateway`, `preview server` | Start a local server that listens on the network, serves a local folder, or accepts transfers |
| Command `node telemetry` | Runs until stopped (by default), and sends the local host name to the URL that it is given |
| Option `tls`, keys `insecure`, `ignore`, `trusted_certs` (and deprecated options `insecure`, `ignore_certificate`, `cert_stores`), parameter `trusted_certs` of agent `direct` and parameter `ca_file` of agent `transferd` (option `transfer`), option `ca_file` of plugin `transferd`, and keys `proxy`, `ca_file`, `verify_mode`, `ssl_options` of option `http` (and deprecated options `http_proxy`, `fpac`, `http_options`), and its keys not in its schema (setters of `Net::HTTP`, e.g. `verify_hostname`, `proxy_address`, `ipaddr`) | Disable or redirect the validation of a server certificate, or route through a proxy: a client could intercept the connections (and the credentials) of the server |
| Key `use_agent` of option `ssh` of plugin `server` (and deprecated `ssh_options`), and its keys not in its schema (options of `Net::SSH`, e.g. `proxy`, `config`, `verify_host_key`) | Use the credentials of the operator (`ssh-agent`, `~/.ssh/config`), run a local program (`proxy`), redirect the connection or disable the verification of the host key |
| Transfer parameters `ascp_args` (agents `direct` and `transferd`) and `ssh_args` (transfer spec), and keys of option `ts` that are not parameters of the transfer spec (for example `extra_opts`, or the transfer spec v2 of `transferd`) | Raw arguments to `ascp` or the external `ssh`: can start a local program (for example an `ssh` `ProxyCommand`) |
| Transfer spec parameters `use_system_ssh`, `ssh_private_key_path` and `wss_cert_auth_path` | The system `ssh` uses the keys, agent and `~/.ssh/config` of the operator; a local key file (a name is looked up in `~/.ssh`) or certificate authority chosen by the client. Give a key in `ssh_private_key` instead (for example `@file:` of a file in `security.allowed_paths`) |

At other levels, an option is refused when the client sets it (command line, or preset given as a `Hash`, for example `--preset=@json:...`), and a command is not listed by `config commands`.
Values from the environment of the process (for example `ASCLI_HOME`) are not restricted: they are set by the one who starts the process, not by a client.
Neither are the values of a preset read from the configuration (a default preset, or `--preset=<PRESET_NAME>`), as the configuration is read-only at these levels: for example, key `ignore` of option `tls` in the default preset of the server.
Extended values in a preset are restricted as on the command line (for example `@ruby:`).
A sub-option of an option is restricted in the same way: it is marked `x-security: low` in the schema of the option (for example, `file` of option `out`), and refused when given, by dot notation (`--out.file=...`) or in a `Hash`.

At levels `medium` and `high`, a client cannot make a request wait without end, because the commands of the other clients of `mcp server` wait for it:

- The keys of option `http` have a maximum: `retry_max` 3, `retry_sleep` 60 seconds, `open_timeout` 60 seconds, `read_timeout` and `write_timeout` 5 minutes. A command with a larger value is refused.
- When a server asks to wait more than 60 seconds before a new request (header `Retry-After`), the request is not retried: the command ends with the error of the server.

As for other options, this applies to what the client gives: for a slow server, set larger values in a preset of the configuration, or in the environment (e.g. `ASCLI_HTTP`).

At level `high`, a transfer uses an agent that runs on a host that the user controls, not the local host: agent `node`, or agent `transferd` attached to a remote daemon (parameter `url` of a daemon on another host).
An agent that runs on the local host is refused: `direct` (local `ascp`), a local `transferd` daemon (started by `ascli`, or with a `url` whose host is local by its addresses: loopback, `0.0.0.0` or `::`, an address of the local host, or a name that resolves to one of them or does not resolve), `connect` and `desktop` (local applications), and `httpgw` (the files pass through the process).
These agents read and write local files and run local programs, so they are available at levels `low` and `medium` only.
With a remote `url`, `ascli` never starts a daemon, and connects to the address it checked; the same rule applies to commands `transferd info` and `transferd transfers`.
For the same reason, commands `preview scan`, `events`, `trevents`, `check`, `test` and `show` (they run `ffmpeg` and ImageMagick on local copies of the files), `config ascp info`, `config ascp logs find`, `transferd service status` and `versions` (local programs and folders), and `config documentation` and the display of an image in a browser (start the browser; at level `medium`, an image only from an `http(s)` URL), are available at levels `low` and `medium` only.
At level `medium`, `transferd service status` reads the unit file in the default folder of `systemd`: another folder (`service.unit_dir`) must be in `security.allowed_paths`.
Option `reencode_ffmpeg` of `preview` gives any option to `ffmpeg` (for example another input or output file): it is available at level `low` only.
The default agent is `direct`, so a transfer at level `high` without an agent is refused: set option `transfer` to a remote agent, for example `--transfer.agent=node`.

Options are evaluated in the order of the command line: place `--security` before options that use extended values.

```shell
ascli config echo @file:/etc/hosts --security.level=high
```

```text
ERRR Argument: Evaluation of @file: for argument: value: @file: extended value is disabled by security level high: use level medium with the file in security.allowed_paths (option security), or give the value itself
```

### Main, configuration and Persistency Folder

`ascli` looks for configuration and persistency files (token cache, file lists, persistency files) in the folder specified using option `home`.
The default value is `[User's home folder]/.aspera/ascli`.

> [!NOTE]
> The `[User's home folder]` is determined using Ruby's `Dir.home` method.
> Primary source: The HOME environment variable.
> On Windows: Ruby also checks `%HOMEDRIVE%%HOMEPATH%` and `%USERPROFILE%` (via `rb_w32_home_dir`).
> Additionally, `ascli` sets the `%HOME%` environment variable to the value of `%USERPROFILE%` if it exists and is valid.
> Therefore, on Windows, `%USERPROFILE%` is preferred because it is generally more reliable than `%HOMEDRIVE%%HOMEPATH%`.

The configuration folder can be displayed using:

```shell
ascli config folder
```

```shell
/Users/kenji/.aspera/ascli
```

> [!NOTE]
> This is equivalent to displaying the value of the `home` option.

```shell
ascli --show-config --fields=home
```

Example (Windows):

```batchfile
set ASCLI_HOME=C:\Users\Kenji\.aspera\ascli

ascli config folder

C:\Users\Kenji\.aspera\ascli
```

#### OAuth token cache

Plugins that use OAuth 2 (e.g. `aoc`, `faspex5`, `shares` with `--auth=web`, `cos`, `ats`, `orchestrator`) get a bearer token from the server.
`ascli` keeps it in a cache: folder `persist_store` of the configuration folder, one file per token.
A token is cached for each server (URL), user, API client (`client_id`) and scope: `config tokens list` displays them, in field `cached_for`.
The name of the file is a digest of these values.

> [!NOTE]
> With a login in the browser (`--auth=web`), the user is known only by the server: to log in as another user, first delete the cached tokens with `config tokens flush`.

When a command needs a token:

1. The cached token is used, unless it expires in less than `token_refresh_threshold` (default: 2 minutes), or was obtained more than `token_refresh_max_age` ago (default: no limit).
2. Else, the token is refreshed with its refresh token, if the server gave one.
3. Else, or if the refresh fails (warning `Refresh failed`), a new token is created with the authentication method of the plugin (e.g. JWT, or a login in the browser).
   The refresh token is deleted only if the server refuses it, not for a temporary error (e.g. HTTP 503).
   If the server cannot be reached, the command fails, and the refresh token is kept.

When several commands run at the same time, only one renews the token: the others wait, then use the new token.

If the server refuses the token (HTTP 401), e.g. because it was revoked, it is renewed once, as in steps 2 and 3.

A cached token is deleted when it can no longer be used:

- A token with a refresh token: when the refresh token expires, if the server gives its lifetime (`refresh_expires_in`), else `token_cache_max_age` (default: 30 days) after the token was obtained (or refreshed).
- A token without refresh token: when it expires, or `token_cache_max_age` after it was obtained if its expiration is not known.

`token_cache_max_age`, `token_refresh_threshold` and `token_refresh_max_age` are parameters of option `http` (see [HTTP socket parameters](#http-socket-parameters)).

Commands:

- `config tokens list`: the cached tokens, with the information decoded from the token, e.g. `exp` and `sub` of a JWT.
- `config tokens show <ID>`: a cached token, with its expiration.
- `config tokens flush`: deletes all the cached tokens: the next command creates new ones (e.g. a new login in the browser).

Tokens and refresh tokens are hidden in results, as other secrets (see option `--out.secrets` in section [Output](#output)).

Option `cache_tokens` (**yes**/no): with `no`, tokens are not saved in files, and each command creates a new token, kept in memory until the command ends (with a login in the browser: one login per command).

> [!NOTE]
> The cache contains credentials: tokens and refresh tokens.
> Its files are readable only by the user (mode `600`, folder `700`).
> On a shared host, delete them with `config tokens flush` when they are no longer needed.

### Configuration file

On the first execution of `ascli`, an empty configuration file is created in the configuration folder (`ascli config folder`).
There is no mandatory information required in this file.
Its use is optional, as any option can be provided on the command line.

Although the file is a standard `YAML` file, `ascli` provides commands to read and modify it using the `config` command.

All options for `ascli` can be set on command line, or by env vars, or using [Option Preset](#option-preset) in the configuration file.

A configuration file provides a way to define default values, especially for authentication options, thus avoiding having to always specify those options on the command line.

The default configuration file is: `$HOME/.aspera/ascli/config.yaml` (this can be overridden with option `config_file`).
To run without configuration file: `--config-file=@none:`: no [Option Preset](#option-preset) is read, and a command that changes the configuration fails.
An empty file is an empty configuration.

The configuration file is a catalog of named lists of options, called: [Option Preset](#option-preset).
Then, instead of specifying some common options on the command line (for example, address, credentials), it is possible to invoke the ones of an [Option Preset](#option-preset) (for example, `<PRESET_NAME>`) using the option `preset`: `--preset=<PRESET_NAME>` or its shortcut: `-P<PRESET_NAME>`.

#### Format of configuration file

The configuration file is a `Hash` in a YAML file.

**Example**:

```yaml
config:
  version: 0.3.7
default:
  config: cli_default
  server: demo_server
cli_default:
  ui:
    interactive: no
demo_server:
  url: ssh://demo.asperasoft.com:33001
  username: asperaweb
  password: <PASSWORD>
```

We can see here:

- The configuration was created with `ascli` version 0.3.7
- The default [Option Preset](#option-preset) to load for `server` plugin is: `demo_server`
- The [Option Preset](#option-preset) `demo_server` defines some options: the URL and credentials
- The default [Option Preset](#option-preset) to load in any case is: `cli_default`

Two [Option Presets](#option-preset) are reserved:

- `config` contains a single value: `version` showing the version used to create the configuration file.
  It is used to check compatibility.
- `default` is reserved to define the default [Option Preset](#option-preset) name used for known plugins.

The user may create as many [Option Presets](#option-preset) as needed.
For instance, a particular [Option Preset](#option-preset) can be created for a particular application instance and contain URL and credentials.

Values in the configuration also follow the [Extended Value](#extended-value-syntax) syntax.

> [!NOTE]
> If the user wants to keep the [Extended Value](#extended-value-syntax) syntax inside the configuration file, the user shall use the `@val:` prefix.

Example:

```shell
ascli config preset set <AOC_ORG> private_key @val:@file:"$HOME/.aspera/ascli/<PKEY_NAME>"
```

This creates the [Option Preset](#option-preset):

```yaml
<AOC_ORG>:
  private_key: "@file:/Users/laurent/.aspera/ascli/<PKEY_NAME>"
```

So, the key file is read only at execution time and is not embedded in the configuration file.

> [!NOTE]
> The main use of the configuration file is to store collections of options.
> Nevertheless, it can be used to store any type of information, not only option values.
> For example, the special preset: [`default`](#special-option-preset-default).

#### Option Preset

An [Option Preset](#option-preset) is a collection of options and their associated values in a named section in the configuration file.

A named [Option Preset](#option-preset) can be modified directly using `ascli`, which will update the configuration file:

```text
ascli config preset <show|delete|get|set|ask> <PRESET_NAME> ...
```

The syntax of all `config preset` commands, including `list` and `overview`, is displayed with `ascli config commands config preset`.

The command `set` merges values into the configuration, at one of three levels, depending on its arguments:

| Arguments | Merged into | Example |
| --------- | ----------- | ------- |
| `<Hash>` | Presets, by name | `ascli config preset set @: demo_server.url=ssh://demo.asperasoft.com:33001 default.server=demo_server` |
| `<preset_name> <Hash>` | Parameters of a preset | `ascli config preset set demo_server @: url=ssh://demo.asperasoft.com:33001 username=asperaweb` |
| `<preset_name> <parameter_name> <value>` | One parameter of a preset | `ascli config preset set demo_server password <PASSWORD>` |

The `Hash` is usually given with [dot-path](#positional-arguments-with-dot-path) (`@:`), or with `@json:`.
Parameters have the names of options, without `--`, for example:

```shell
ascli config preset set demo_server @: url=ssh://demo.asperasoft.com:33001 username=asperaweb password=<PASSWORD> ts.precalculate_job_size=true
ascli config preset set demo_server @json:'{"url":"ssh://demo.asperasoft.com:33001","username":"asperaweb","password":"<PASSWORD>","ts":{"precalculate_job_size":true}}'
```

A preset is created if needed.
Values are **deep-merged** (as JSON Merge Patch, RFC 7396): parameters not given are kept, also in a nested `Hash`: for example, `@: out.level=data` keeps `out.format`.

The value `@none:` (`null` in JSON) **removes** a key: a parameter, a key in a nested `Hash`, or a whole preset (with its default declarations):

```shell
ascli config preset set GLOBAL out.table.pivot @none:
ascli config preset set demo_server @: username=@none: ts.precalculate_job_size=@none:
ascli config preset set @: demo_server=@none:
```

The parameter name of the third form supports **dot-notation** to set nested hash options:

```shell
ascli config preset set GLOBAL out.table.pivot single
ascli config preset set GLOBAL out.level data
```

Values given on the command line (with `@:`, or the value of the third form) are **automatically coerced** to their natural type: integers, floats and booleans (`true`/`yes`/`false`/`no`) are stored as native YAML types rather than strings.

Options of the command line are not saved in the preset: they apply to the command `set` itself (for example `--log-level`).
The section `config` of the configuration file cannot be changed.

> [!NOTE]
> Commands `update`, `initialize` and `unset` are deprecated, and show the command to use instead:
>
> - `update <preset_name> --url=...` is replaced by `set <preset_name> @: url=...`. It takes only the options placed after `update`.
> - `initialize <preset_name> <Hash>`, which replaces a preset, is replaced by `delete <preset_name>`, then `set <preset_name> <Hash>`.
> - `unset <preset_name> <parameter_name>` is replaced by `set <preset_name> <parameter_name> @none:`.

A full terminal based overview of the configuration can be displayed using:

```shell
ascli config preset overview
```

The list of [Option Presets](#option-preset) can be displayed using:

```shell
ascli config preset list
```

Any key starting with `_` (underscore) in a preset is treated as a comment and is ignored when the preset is applied.
This is useful to annotate presets directly in the configuration file:

```yaml
demo_server:
  _comment: "Demo server - public credentials"
  url: ssh://demo.asperasoft.com:33001
  username: asperaweb
  password: <PASSWORD>
```

> [!NOTE]
> Comment keys are preserved and visible in `config preset overview` for inspection, but are never injected as CLI options.
> Use them instead of YAML comments (`# ...`): these are lost when `ascli` saves the file, e.g. after a change of version.

By convention, `_comment` holds a short description of the preset.
The [shell completion](#shell-completion) of preset names (e.g. `-P <tab>`) shows it next to each name.
The wizard sets it for the presets it creates: `_comment: "wizard: <application>"`.

A good practice is to not manually edit the configuration file and use modification commands instead.
If necessary, the configuration file can be opened in a text editor with:

```shell
ascli config open
```

> [!NOTE]
> This starts the editor specified by env var `EDITOR` if defined.

It is possible to load an [Option Preset](#option-preset) from within another [Option Preset](#option-preset) using the `preset` option.
For example if `pcommon` is a preset with common options, and `pspecific` is a preset with specific options, then `pspecific` can load `pcommon` using:

```shell
ascli config preset set pspecific preset pcommon
```

When `pspecific` is loaded, then cumulative option `preset` will be set, and it will also load `pcommon`.

#### Special Option Preset: `config`

This preset name is reserved and contains a single key: `version`.
This is the version of `ascli` which created the file.

#### Special Option Preset: `default`

This preset name is reserved and contains a `Hash`, where the key is the name of a plugin, and the value is the name of another preset.
Usually, [Option presets](#option-preset) are used to contain pre-defined options and values, but this preset contains names of presets to be used by default for plugins.

When a plugin is invoked, the preset associated with the name of the plugin is loaded, unless the option `--no-default` (or `-N`) is used.

> [!NOTE]
> The special plugin name `config` in the `default` preset points to a preset containing **global default options**
> (such as `--log-level`, `--vault`, `--ui.interactive`), loaded before any plugin is invoked.
> To set global default options, use the `GLOBAL` keyword (see [Plugin: `config`](#plugin-config-configuration)).
> Option `-N` skips it too.
> To skip only the preset of the plugin, load the global one by its name: `-N -P@preset:default.config`.
> Option `progress_bar`, used at startup, is not taken from a preset loaded with `-P`.

Operations on this preset are done using regular `config` operations:

```shell
ascli config preset set default _plugin_name_ _default_preset_for_plugin_
```

> [!NOTE]
> `default` is not a command, it is the name of the special preset.

```shell
ascli config preset get default _plugin_name_
```

```json
"_default_preset_for_plugin_"
```

### Handling invalid filename characters

Some commands of `ascli` may create files or folders based on input that may contain invalid characters for the local file system.
The option `invalid_characters` allows specifying a replacement character for a list of characters that are invalid in filenames on the local file system and replaces them with the specified character.

The first character specifies the replacement character, and the following characters are the invalid ones.
This is used when a folder or file is created from a value that potentially contains invalid characters.
For example, using the option `package_folder`, a package name may contain characters not allowed, such as `/`.
The default value is `_<>:"/\|?*`, corresponding to replacement character `_` and characters not allowed on Windows.

> [!NOTE]
> This option is different from the `replace_illegal_chars` parameter in `aspera.conf`, which applies to transfers only.

### Managing temporary files

Some temporary files may be needed during runtime, for example the file list of `ascp`.
The composite option `temp` (use `--temp=help` to display this schema) controls them:

| Field | Type | Description |
| ------ | -------------------- | -------------------------------------------------------------------------------- |
| `clean` | `Bool` | Delete temporary files created by the command when it ends. `false` keeps them, e.g. for debugging. Files left by previous commands are still deleted according to `expiry`.<br/>Default: `true`. |
| `expiry` | `String, Number, Bool` | Age after which file lists of `ascp` left by previous commands (e.g. interrupted) are deleted, when a command starts. They are in folder `filelists` of the main folder (option `home`). A duration, e.g. `5d`, `12h`, `1w`, `1h 30m`, `1d 02:00:00`, a plain number is seconds. `false` or `null` (`@none:`): never delete them. `0`: delete all of them, including file lists of transfers in progress in other executions of ascli. Such a transfer fails if `ascp` reads its file list again: next session of a multi-session transfer, or resume after an error. Use `0` only when no other transfer is in progress, not in a permanent configuration.<br/>Default: `5d`. |
| `folder` | `String` | Folder for temporary files, e.g. certificate for WSS transfers, logs of `transferd`.<br/>- `@sys`: temporary folder of the system for the current user (Ruby `Etc.systmpdir`).<br/>- `@env`: from environment variables, e.g. `TMPDIR` (Ruby `Dir.tmpdir`).<br/>Default: `@sys`. |

A plain value is the `folder`, for example: `--temp=/data/tmp`.

Temporary files of a command are deleted when it ends, unless `clean` is `false`.
If a command is interrupted (for example, killed), its `ascp` file lists remain: a later command deletes them when they are older than `expiry`.

> [!WARNING]
> `--temp.expiry=0` also deletes the file lists of transfers in progress in other executions of `ascli`, which may then fail: use it only when no other transfer is in progress.

> [!TIP]
> Options `temp_folder` and `clean_temp` are deprecated aliases for `temp.folder` and `temp.clean`.

### Plugin: `config`: Configuration

Plugin `config` provides general commands for `ascli`:

- Option Preset operations (configuration file)
- `wizard`
- `vault`
- `ascp`
- `transferd` (deprecated, use plugin [`transferd`](#plugin-transferd-transfer-daemon))

The default preset for `config` is read for any plugin invocation: this allows setting global options, such as `--log-level` or `--ui.interactive`.
When `ascli` starts, it looks for the `default` Option Preset and checks the value for `config`.
If set, it loads the options independently of the plugin used.

> [!NOTE]
> If `default.config` is not set, `ascli` automatically uses `global_common_defaults` as the global preset name
> and saves that mapping in the configuration file the first time the `GLOBAL` keyword is used.

> [!TIP]
> If you do not know the name of the global preset, you can use `GLOBAL` to refer to it.

Show current default (global) Option Preset (`config` plugin):

```shell
ascli config preset get default config
```

```text
global_common_defaults
```

Set a global parameter:

```shell
ascli config preset set GLOBAL version_check_days 0
```

If you want to use a custom name instead of `global_common_defaults`:

```shell
ascli config preset set default config <GLOBAL_OPTIONS_NAME>
ascli config preset set GLOBAL version_check_days 0
```

#### Tested commands for `config`

> [!NOTE]
> Add `ascli config` in front of the following commands:

```shell
agents jobs cleanup
agents jobs list
agents jobs status <CONF_ASYNC_NODE_UPLOAD>
agents list
agents parameters connect
agents parameters direct
agents parameters node
agents show connect
agents show direct
ascp errors
ascp info --sdk.folder=sdk_test_dir
ascp products list
ascp schema --format=jsonpp
ascp show
ascp spec
check_update
coffee
coffee --log-level=trace2 --log.format=caller
coffee --ui=text
coffee --ui=text --out.img.text=true
coffee --ui=text --out.img=@json:'{"text":true,"double":false}'
commands
commands aoc --expand-mounts=yes
commands aoc files
commands server
detect @: url=app.example.com
detect @: url=https://f5.example.com/path
detect @: url=https://f5.example.com/path plugin=faspex5
detect @: url=https://node.example.com/path
detect @: url=https://server1.example.com/path
detect @: url=https://shares.example.com/path plugin=shares
detect @: url=https://tst.example.com/path plugin=faspio
detect @: url=https://tst.example.com/path plugin=httpgw
detect @: url=my_org plugin=aoc
doc
doc github transfer-parameters
doc local quick-start --ui=text
doc toc
echo '<svg viewBox="0 0 100 100" xmlns="http://www.w3.org/2000/svg"><circle cx="50" cy="50" r="50" fill="#069"/></svg>' --format=image --out.img.text=true
echo -- --special-string
echo @base64:SGVsbG8gV29ybGQK
echo @csvt:@stdin:
echo @env:USER
echo @json:'[{"email":"a@x.com"},{"email":"b@x.com"},{"email":"c@y.org"}]' --out.query=@ruby:'->(users){users.group_by{|u|u["email"].split("@").last}.transform_values(&:count)}' --format=json
echo @json:'[{"name":"alice","size":10},{"name":"bob","size":2000}]' --out.query='[?size > `100`].name' --format=text
echo @json:'[{"user":{"id":1,"name":"foo"},"project":"bar"}]' --out.table.pivot=single
echo @json:'[{"user":{"id":1,"name":"foo"},"project":"bar"}]' --out.table.pivot=yes
echo @json:'{"empty":"","bool":true}' --out.colors=yes --out.utf8=yes
echo @lines:@stdin:
echo @list:,1,2,3
echo @secret: --ui=text --out.secrets=yes
echo @stdin:bin
echo @uri:/etc/hosts
echo @uri:file:/etc/hosts
echo @uri:http://ifconfig.me
echo @uri:https://ifconfig.me
echo @uri:https://ifconfig.me/ip --tls.trusted_certs=@ruby:[OpenSSL::X509::DEFAULT_CERT_DIR,OpenSSL::X509::DEFAULT_CERT_FILE] --http.ssl_options=@list:,CIPHER_SERVER_PREFERENCE,-NETSCAPE_CA_DN_BUG --tls.insecure=yes
echo @vault:my_preset.password
echo @zlib:@stdin:
echo hello
email_test --notify.to=my_email_external
file
file --log-level=debug --log.format=@ruby:'->(s, d, p, m){"#{d.strftime("%Y-%m-%d %H:%M:%S")} - #{p} - #{s} - #{m}\n"}'
file --log-level=debug --log.format=default
file --log-level=debug --log.format=standard
file --log-level=debug --log.type=syslog
folder
gem name
gem path
gem version
genkey my_key
genkey my_key 4096
image https://eudemo.asperademo.com/wallpaper.jpg
initdemo
open
options aoc
options server
options server --select=@json:'{"option":"--display"}' --fields=replacement
plugins create my_command .
plugins list
plugins show node
preset delete conf_name
preset list
preset overview
preset set @: conf_name.p4=v4 conf_name_other.p1=v1
preset set @: conf_name_other=@none:
preset set GLOBAL sdk.folder 'product:IBM Aspera Connect'
preset set GLOBAL vault @: default=local stores.local.type=file stores.local.file=/secure/vault_file
preset set GLOBAL vault_password <PASSWORD>
preset set GLOBAL version_check_days 0
preset set conf_name @: p1=@none: p2.sub=v2 p3=v3
preset set conf_name param @none:
preset set conf_name param value
preset set default shares conf_name
preset show conf_name
proxy_check --http.proxy.pac=@file:proxy.pac https://eudemo.asperademo.com --http.proxy.username=user --http.proxy.password=<PASSWORD>
pubkey @file:my_key
remote_certificate chain https://node.example.com/path
remote_certificate name https://node.example.com/path
remote_certificate only https://node.example.com/path
skill
smtp_settings
sync spec
tokens flush
tokens list
vault check @vault://local/my_label
vault create @: label=my_label password=<PASSWORD> 'description=my secret'
vault delete foo --vault.type=system
vault delete my_label
vault field my_label
vault ids
vault info
vault list
vault overview
vault show my_label
wizard @: url=https://console.example.com/path plugin=console override=yes --username=my_username --password=<PASSWORD>
wizard @: url=https://f5.example.com/path plugin=faspex5 override=yes --username=my_username --private-key=@file:<PRIVATE_KEY_FILE> --client-id=<CLIENT_ID> --client-secret=<CLIENT_SECRET>
wizard @: url=https://node.example.com/path plugin=node override=yes --username=test --password=<PASSWORD>
wizard @: url=https://orch.example.com/path plugin=orchestrator override=yes --username=test --password=<PASSWORD>
wizard @: url=https://server1.example.com/path plugin=server override=yes --username=my_username --password=<PASSWORD>
wizard @: url=https://shares.example.com/path plugin=shares override=yes --username=test --password=<PASSWORD>
wizard @: url=https://tst.example.com/path plugin=faspio override=yes --username=my_username --password=<PASSWORD>
wizard @: url=https://tst.example.com/path plugin=httpgw override=yes
wizard @: url=my_org plugin=aoc override=yes --username=my_user_email --private-key=@file:<PRIVATE_KEY_FILE> --use-generic-client=no --ui.interactive=yes
wizard @: url=my_org plugin=aoc override=yes --username=my_user_email --private-key=@file:<PRIVATE_KEY_FILE> --use-generic-client=yes
wizard @: url=my_org plugin=aoc preset=my_aoc_preset override=yes --username=my_user_email --private-key=@file:<PRIVATE_KEY_FILE>
```

#### Evaluation order of options

Some options are global, others are available only for some plugins (the plugin is the first-level command).

Options are loaded using this algorithm:

- If option `--no-default` (or `-N`) is specified, then no default preset is loaded: neither the global one nor the one of the plugin.
- Else it looks for `config` (global default options), then for the name of the plugin, as key in section `default`: the value is the name of the default [Option Preset](#option-preset), and loads it.
- If option `--preset=<NAME>` is specified (or `-P<NAME>`), this reads the [Option Preset](#option-preset) specified from the configuration file by name.
- If option `--preset=<EXTENDED_VALUE_HASH>` is specified, it is used as option values (`Hash` of option/value pairs).
- Environment variables are evaluated.
- Command line options are evaluated.

Options are evaluated in the order of command line.

To avoid loading the default [Option Preset](#option-preset) (global and of the plugin), use: `-N`.
To skip only the one of the plugin: `-N -P@preset:default.config`.

On command line, words in option names are separated by a dash (`-`).
In the configuration file, the separator is an underscore.
For example, `--xxx-yyy` on command line gives `xxx_yyy` in configuration file.

The main plugin name is `config`, so it is possible to define a default [Option Preset](#option-preset) for the main plugin with:

```shell
ascli config preset set cli_default ui.interactive no
```

```shell
ascli config preset set default config cli_default
```

An [Option Preset](#option-preset) value can be removed with `@none:`:

```shell
ascli config preset set cli_default ui.interactive @none:
```

Example: Define options using command line:

```shell
ascli -N --url=<URL> --password=<PASSWORD> --username=<USERNAME> node --show-config
```

Example: Define options using a `Hash`:

```shell
ascli -N --preset=@json:'{"url":"<URL>","password":"<PASSWORD>","username":"<USERNAME>"}' node --show-config
```

#### Shell Completion

`ascli` supports shell tab-completion for **Bash**, **Zsh**, **Fish**, and **PowerShell** (Windows PowerShell 5.1 and PowerShell 7, on any OS).
The command `ascli config completion <shell>` displays the completion script for the given shell.

The default shell is Zsh on macOS, Bash on most Linux distributions, and PowerShell on Windows (its prompt starts with `PS`).
In Bash and Zsh, `echo $0` displays the name of the running shell.

To activate completion, add the line for your shell to its startup file:

```bash
# Bash, in ~/.bashrc
eval "$(ascli config completion bash)"
```

```zsh
# Zsh, in ~/.zshrc, after compinit
eval "$(ascli config completion zsh)"
```

```fish
# Fish, in ~/.config/fish/config.fish
ascli config completion fish | source
```

```powershell
# PowerShell, in $PROFILE (edit with notepad $PROFILE)
ascli config completion powershell | Out-String | Invoke-Expression
```

The startup file then executes `ascli` each time a shell starts.
Alternatively, save the script once in the completion folder of the shell (and save it again after an upgrade of `ascli`):

```bash
# Bash, with package bash-completion
ascli config completion bash > ~/.local/share/bash-completion/completions/ascli
# Zsh (the folder must be in $fpath before compinit)
ascli config completion zsh > ~/.zsh/completions/_ascli
# Fish
ascli config completion fish > ~/.config/fish/completions/ascli.fish
```

PowerShell has no completion folder: save the script, and dot-source it in `$PROFILE`:

```powershell
ascli config completion powershell | Set-Content "$HOME\ascli_completion.ps1"
Add-Content -Path $PROFILE -Value ". '$HOME\ascli_completion.ps1'"
```

In PowerShell, the words proposed are kept for the session, so only the first `Tab` at a given position executes `ascli`.

Once active, press `Tab` to complete:

```bash
ascli <Tab>                            # plugins and global options: aoc, server, node, ..., --format=, --help, ...
ascli server <Tab>                     # sub-commands and options of plugin: upload, download, ls, ..., --url=, ...
ascli aoc admin <Tab>                  # sub-commands at any depth: user, node, ...
ascli server ls --u<Tab>               # options, after any command: --url=, --username=, ...
ascli --format=<Tab>                   # values of option: --format=json, --format=table, ...
ascli --ts.<Tab>                       # keys of option, from its schema: --ts.direction=, --ts.target_rate_kbps=, ...
ascli --out.t<Tab>                     # a sub-structure is followed by a dot: --out.table.
ascli --ts.direction=<Tab>             # values of key: --ts.direction=send, --ts.direction=receive
ascli --transfer=<Tab>                 # plain value of option, key agent: --transfer=direct, --transfer=node, ...
ascli faspex5 admin accounts list --query.<Tab> # keys of --query, from the command: --query.limit=, ...
ascli server upload <Tab>              # local files
ascli server download --to-folder <Tab> # local folders
ascli config genkey <Tab>              # local files, where a local path is expected
ascli --temp.folder=<Tab>              # local folders, for a key of option
ascli --ts=@<Tab>                      # extended value modifiers: @json:, @file:, @preset:, @:, ...
ascli --private-key=@file:<Tab>        # local files, after @file: or @path:
ascli -P <Tab>                         # presets: also for config preset show, @preset:
ascli config preset get myconf <Tab>   # parameters of preset: url, username, ...
ascli config agents jobs status <Tab>     # asynchronous transfer jobs
ascli node access_keys do <Tab>        # type of expected value, not inserted: <identifier>
ascli aoc packages send <Tab>          # type, and keys of structure (required ones with *): <Hash> name*, workspace_id*, ...
ascli aoc packages send @: <Tab>       # keys of structure built with @:, from its schema: name=, workspace_id=, recipients.0., ...
ascli aoc packages send @: archived=<Tab> # values of key: archived=true, archived=false
ascli aoc packages send @: name=x <Tab> # end marker of structure built with @: END, and the other keys
```

No space is inserted after a word that continues: an option that takes a value (`--format=`, a flag such as `--help` is followed by a space), `key=`, `key.`, `@file:`, or a folder (Bash 4 and later).
The value of an option can also be given in the next word: `--format <Tab>` lists the values.
Zsh, Fish and PowerShell also display the description of commands, options, keys and extended value modifiers.
In PowerShell, a word starting with `@` is inserted with quotes (e.g. `'@file:README.md'`), as required by PowerShell.
Zsh lists options once `-` is typed (zsh style `prefix-needed`).
The type of an expected value is displayed by Bash and Zsh, and by PowerShell in the list of `MenuComplete` (`Ctrl+Space`).

The scripts call `ascli config completion candidates -- [<word>...] <current word>`, which lists the candidates for the word at the cursor, with their description, followed by a directive for the shell: `:files` or `:folders` (local paths, followed by the beginning of the word that is not part of the path, if any, e.g. `:files --private-key=@file:`), `:hint <text>` or `:`.
The words are not evaluated (e.g. `@env:` is not replaced).
The command `ascli config completion words [<word>...]` lists the words that can follow the given ones.
It can be used directly to inspect available commands:

```bash
ascli config completion words aoc admin
```

#### Wizard

The wizard is a command that asks the user for information and creates an [Option Preset](#option-preset) with the provided information for a given application.

It takes one optional argument: a `Hash`, usually given with [`@:`](#positional-arguments-with-dot-path) as `key=value` items, in any order:

| Key        | Description                                                                     | If not provided, `ascli`                 |
|------------|---------------------------------------------------------------------------------|--------------------------------------------|
| `url`      | **URL** or hostname of the application                                          | asks for it.                               |
| `plugin`   | The **plugin name** to limit search to                                          | tries to detect known plugins from the URL |
| `preset`   | The **preset name** to save in config file                                      | generates a unique preset name             |
| `default`  | Set the preset as default configuration for the plugin (`yes`/`no`)             | `yes`                                      |
| `override` | Override the existing default preset of the plugin, if it exists (`yes`/`no`)   | `no`                                       |

Options of the plugin (for example `--username`, `--password`, `--client-id`, `--private-key`), see the plugin, are given as usual on the command line: they are added to the [Option Preset](#option-preset) created by the wizard.
Options that the wizard needs, but that are not provided, are asked.
An unknown key in the `Hash` is refused.

For example:

```shell
ascli config wizard @: url=<URL> plugin=<PLUGIN> preset=<PRESET>
```

The command `config detect` takes the same argument, with keys `url` and `plugin`, and shows the detected applications, without creating a preset.
Use `ascli config wizard help` to show the schema of the argument.

The simplest invocation (without argument: the URL is asked) is:

```shell
ascli config wizard
```

If the application requires a private key, the user can provide it with option `--private-key` (the key, e.g. `@file:<path>`, not only its path), or let the wizard generate one.
The user is told where to place the associated public key PEM in the application.

#### Example of configuration for a plugin

For Faspex 5, Shares, Node (including ATS, Aspera Transfer Service), Console,
only username/password and URL are required (either on command line, or from configuration file).
Those can be provided on the command line:

```shell
ascli shares files browse / --url=https://10.25.0.6 --username=john --password=<PASSWORD>
```

This can also be provisioned in a configuration file:

- Build [Option Preset](#option-preset)

```shell
ascli config preset set shares06 url https://10.25.0.6
ascli config preset set shares06 username john
ascli config preset set shares06 password <PASSWORD>
```

This can also be done with one single command:

```shell
ascli config preset set shares06 @json:'{"url":"https://10.25.0.6","username":"john","password":"<PASSWORD>"}'
```

Or:

```shell
ascli config preset set shares06 @: url=https://10.25.0.6 username=john password=<PASSWORD>
```

- Define this [Option Preset](#option-preset) as the default [Option Preset](#option-preset) for the specified plugin (`shares`)

```shell
ascli config preset set default shares shares06
```

- Display the content of the configuration file in table format

```shell
ascli config preset overview
```

- Execute a command on the **Shares** application using default options

```shell
ascli shares files browse /
```

### Secret Vault

Secrets, for example, passwords, keys, are needed when connecting to applications.
Those secrets are usually provided as command options: on the command line, in env vars, in files, and so on.

For security reasons, those secrets shall not be exposed in clear, either:

- On terminal during input
- In logs
- In command output

Instead, they shall be hidden (logs, output) or encrypted (configuration).

Terminal output (command result) secret removal is controlled by option `--out.secrets` (default: `no`).
Log secret removal is controlled by option `log.secrets` (default: `no`).
Secrets are identified by the name of their field (for example, `password`, `token`), and by their value: values of secret options and of presets, of [Extended Values](#extended-value-syntax) `@secret:` and `@vault:`, tokens obtained or generated, and secrets of transfer specs are hidden wherever they appear, also in field names.
In logs, they are also hidden in the bodies of HTTP requests and responses (JSON, form, URL query), and so are the values of cookies at level `trace2`.
A value of a URL query that is a structure in base64 JSON containing a secret, such as the context of a Faspex 5 public link, is hidden in logs, and in command output when it is given in an option.
In presets, a secret made of digits only (for example, a password not quoted in the YAML file) is converted to a string, so that it is identified as a secret.
A value shorter than 8 characters is hidden only when it is the whole value, not inside a text, except in responses of `mcp server`, where it is also hidden as a word (not next to a letter or digit).
Mandatory command line options can be requested interactively (for example, password) using option `ui.interactive`.
It is possible to use [Extended Value](#extended-value-syntax) `@secret:[name]` to ask for a secret interactively.
If option `ui` is `graphical` (see [Graphical Interactions](#graphical-interactions-browser-and-text-editor)), the secret is entered on a web page opened in the browser, served by a local web server on `127.0.0.1`, else on terminal.
In MCP server mode, the secret is entered on a web page, see [Secrets entered in a web page](#secrets-entered-in-a-web-page).
It is also possible to enter an option as an environment variable, for example, `ASCLI_PASSWORD` for option `password` and read the env var like this:

```shell
read -s ASCLI_PASSWORD
export ASCLI_PASSWORD
```

Another possibility is to retrieve values from a secret vault.

Option `vault` declares named secret stores (`stores`), and the name of the default store (`default`):

- `@vault:<label>.<field>` reads field `<field>` of secret `<label>` of the default store, managed with command `config vault` (see [Vault: Operations](#vault-operations)).
- `@vault://<store>/<path>[?<options>][#<field>]` reads a secret of any store (see [Vault: Secret references](#vault-secret-references)).

| Field | Type | Description |
| --------- | ------ | -------------------------------------------------------------------------------- |
| `cache_ttl` | `Number` | Time in seconds a value read by reference is kept in memory, `0` for no cache.<br/>Default: `60`. |
| `default` | `String` | Name of the default store, in `stores`: read by `@vault:<label>.<field>`, managed by `config vault`, unlocked with option `vault_password`. No default store if not set. |
| `stores` | `Hash` | Name of store (letters, digits, `_`, `.`, `-`) → parameters of store, with `type`. Secrets are read by reference with `@vault://<store>/<path>[?<options>][#<field>]` from any store.<br/>Required. |

For example, to use as default store an encrypted file `vault.bin` in the configuration folder (see [Vault: Encrypted file](#vault-encrypted-file)):

```shell
ascli config preset set GLOBAL vault @json:'{"default":"local","stores":{"local":{"type":"file","file":"vault.bin"}}}'
```

The stores can also be in a YAML file, given with `--vault=@yaml:@file:<VAULT_CONFIG_FILE>`.
Another tool can read the same file, and keep its own settings in it, in a key that starts with `x-`: `ascli` ignores such keys.
For example, the Orchestrator plugin `SecretReference` uses `x-orchestrator`:

```yaml
default: ops
stores:
  ops:
    type: file
    file: /opt/aspera/var/config/orchestrator/vaults/ops_vault.bin
    password: '@file:/etc/orchestrator/creds/ops_vault.pass'
x-orchestrator:
  policy:
    ops:
      writable: true
```

Parameters of a store, with `type` (see sections below):

| Field | Type | Description |
| ----------------- | ------------- | -------------------------------------------------------------------------------- |
| **type** | `String` | `vault`: IBM HashiCorp Vault secret store, also for OpenBao. Labels of `config vault` and `@vault:<label>.<field>` are in mount `secret` (KV v2). Reference `@vault://<store>/<mount>/<path>#<field>` (field required) in any KV v2 mount, options `version=<n>`, `mount=<mount>` (when the mount contains `/`). |
| `allowed_prefixes` | `Array[String]` | Allowed prefixes of `<mount>/<path>` of references: a prefix ending with `/` is a folder, else a path or a folder. All paths are allowed if not set. |
| `approle` | `Hash` | AppRole authentication: the token is obtained by login, renewed, and obtained again when refused. |
| `approle.mount` | `String` | Mount path of the AppRole auth method.<br/>Default: `approle`. |
| `approle.role_id` | `String` | Role ID.<br/>Required. |
| `approle.secret_id` | `String` | Secret ID (if the role requires one): the value, or `@file:<path>`. |
| `ca_file` | `String` | File with the CA certificates that verify the certificate of the server (HTTPS). |
| `namespace` | `String` | Namespace (Vault Enterprise, OpenBao). |
| `token` | `String` | The authentication token. Its value, or `@file:<path>` (e.g. written and renewed by Vault Agent), read again when modified. One of `token` or `approle` is required. For the default store, defaults to the value of `vault_password`, unless `approle` is set.<br/>Example: `<TOKEN>`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `vault`. |
| `url` | `String` | URL of the HashiCorp Vault server.<br/>Required.<br/>Example: `http://127.0.0.1:8200`. |
| **type** | `String` | `system`: macOS system keychain secret store. |
| `name` | `String` | Name of the keychain to use (file `<name>.keychain-db` in the keychain search list).<br/>Default: `ascli`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `system`. |
| **type** | `String` | `secret_service`: Linux Secret Service secret store (GNOME Keyring, KWallet, KeePassXC...), using `secret-tool`. |
| `name` | `String` | Name of the group of secrets (attribute `service` of the items).<br/>Default: `ascli`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `secret_service`. |
| **type** | `String` | `file`: Encrypted file secret store. Reference `@vault://<store>/<label>[#<field>]`, field `password` by default. |
| `file` | `String` | Path to the encrypted vault file, created when the first secret is added. Relative paths are resolved from the configuration folder. Read when used, and again when modified.<br/>Default: `vault.bin`. |
| `name` | `String` | Same as `file` (compatibility). |
| `password` | `String` | Password of the vault file: the value, or `@file:<path>`, read again when modified. For the default store, defaults to the value of `vault_password`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `file`. |
| **type** | `String` | `1password`: 1Password secret store (Connect REST API or CLI). |
| `account` | `String` | Account shorthand for `op` (used when `source` is `cli`). Uses the default account if omitted. |
| `source` | `Enum[String]` | Backend source. Use `api` for the Connect REST API, `cli` for the `op` CLI.<br/>Required.<br/>Allowed values: `api`, `cli`.<br/>Default: `api`. |
| `token` | `String` | Bearer token for the Connect API (required when `source` is `api`): the value, or `@file:<path>`, read at each request. For the default store, defaults to the value of `vault_password`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `1password`. |
| `url` | `String` | Base URL of the 1Password Connect server (required when `source` is `api`).<br/>Example: `http://localhost:8080`. |
| `vault` | `String` | Name or ID of the 1Password vault to use with the CLI (used when `source` is `cli`). Uses the default vault if omitted. |
| `vault_id` | `String` | ID of the 1Password vault to use (required when `source` is `api`). |
| **type** | `String` | `keeper`: Keeper Secrets Manager secret store (Keeper Vault), using gem `keeper_secrets_manager`. A secret is a record shared with the application: its label is its title or its UID. Reference `@vault://<store>/<title or uid>[#<field>]`, field `password` by default: standard field by type (`login`, `password`, `url`...), custom field by label, or `notes`. |
| `config` | `String` | Configuration of the client device (base64 or JSON, e.g. from `ksm profile export`): the value, or `@file:<path>`. For the default store, defaults to the value of `vault_password`. |
| `folder_uid` | `String` | UID of the shared folder where `config vault create` adds records (not needed to read). |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `keeper`. |
| **type** | `String` | `aws`: AWS Secrets Manager secret store, read only, using gem `aws-sdk-secretsmanager`. Authentication is the default credential chain of the AWS SDK (environment, profile, SSO, IAM role). Reference `@vault://<store>/<name or ARN>[?<options>][#<field>]`, options `version_id=<id>` and `version_stage=<stage>`. Field of a JSON object, `password` by default; a plain text is the value. |
| `endpoint` | `String` | URL of the service (`https`), e.g. a VPC endpoint. Default, the public endpoint of the region. |
| `profile` | `String` | Profile of the AWS configuration files. |
| `region` | `String` | AWS region. Default, the one of the AWS SDK (`AWS_REGION`, profile). |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `aws`. |
| **type** | `String` | `azure`: Azure Key Vault secret store (secrets), read only. Reference `@vault://<store>/<name>[?version=<version>][#<field>]`: the value of the secret, or a field of the value if it is a JSON object (`password` by default). |
| `auth` | `Enum[String]` | Authentication: `client_credentials` (application, with `tenant_id`, `client_id` and `client_secret`), `managed_identity` (on a virtual machine of Azure, optional `client_id`), or `cli` (user signed in with `az login`, optional `tenant_id`).<br/>Allowed values: `client_credentials`, `managed_identity`, `cli`.<br/>Default: `client_credentials`. |
| `authority` | `String` | URL of the login server, for `client_credentials`. Default: the one of the Azure cloud of `url` (global, China, US Government).<br/>Example: `https://login.microsoftonline.com`. |
| `client_id` | `String` | Client ID of the application, or of the user-assigned managed identity. |
| `client_secret` | `String` | Client secret of the application. Its value, or `@file:<path>`, read each time a token is requested. For the default store, defaults to the value of `vault_password`. |
| `scope` | `String` | Scope of the access token. Default: the one of the Azure cloud of `url`.<br/>Example: `https://vault.azure.net/.default`. |
| `tenant_id` | `String` | Tenant (directory) of Microsoft Entra ID: identifier or domain name. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `azure`. |
| `url` | `String` | URL of the vault (HTTPS).<br/>Required.<br/>Example: `https://<VAULT_NAME>.vault.azure.net`. |
| **type** | `String` | `cyberark`: CyberArk secret store, read only: Central Credential Provider (`source`: `ccp`), or Conjur and Secrets Manager (`source`: `conjur`). `ccp`: reference `@vault://<store>/<safe>/<object>[#<field>]`, or `<object>` alone with parameter `safe`, field `password` by default: `password`, `username`, `url`, or a property of the account by name. `conjur`: reference `@vault://<store>/<variable id>[#<field>]`, field of a value that is a JSON object (`password` by default), else the value. |
| `account` | `String` | Account, i.e. organization (required when `source` is `conjur`), `conjur` for Secrets Manager SaaS. |
| `api_key` | `String` | API key of `login` (required when `source` is `conjur`): the value, or `@file:<path>`, read again when modified. For the default store, defaults to the value of `vault_password`. |
| `app_id` | `String` | Application ID (required when `source` is `ccp`). |
| `ca_file` | `String` | File with the CA certificates that verify the certificate of the server (HTTPS). |
| `cert` | `String` | Path of the client certificate (PEM), followed by its intermediate certificates if any (`source` `ccp`). |
| `folder` | `String` | Folder in the safe, not for Privilege Cloud (`source` `ccp`). Default of the server if omitted (`Root`). |
| `key` | `String` | Path of the private key of the client certificate (PEM) (`source` `ccp`). In the file of `cert` if omitted. |
| `key_passphrase` | `String` | Passphrase of the private key (`source` `ccp`): the value, or `@file:<path>`. For the default store with `cert`, defaults to the value of `vault_password`. |
| `login` | `String` | User, or `host/<id>` (required when `source` is `conjur`). |
| `safe` | `String` | Default safe, for a reference that has only the name of the object (`source` `ccp`). |
| `source` | `Enum[String]` | Backend source. Use `ccp` for Central Credential Provider, `conjur` for Conjur (open source) and Secrets Manager.<br/>Required.<br/>Allowed values: `ccp`, `conjur`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `cyberark`. |
| `url` | `String` | URL of the server. `https` is required, except for localhost.<br/>Required.<br/>Example: `https://ccp.example.com`. |
| `web_service` | `String` | Name of the web service, if changed by the administrator (`source` `ccp`).<br/>Default: `AIMWebService`. |
| **type** | `String` | `keepass`: KeePass database (`.kdbx`), read with the tool `keepassxc-cli` of KeePassXC. Read only. The label of an entry is its path `<group>/<entry>`, without the root group. Reference `@vault://<store>/<group>/<entry>[#<field>]`, field `password` by default: `username`, `password`, `url`, `notes`, or name of a custom attribute. |
| `file` | `String` | Path to the database. Relative paths are resolved from the configuration folder. Read when used, and again when modified.<br/>Required. |
| `key_file` | `String` | Path to the key file of the database. Relative paths are resolved from the configuration folder. |
| `password` | `String` | Master password of the database: the value, or `@file:<path>`, read again when modified. For the default store, defaults to the value of `vault_password`. Not required if the database has only a key file. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `keepass`. |
| **type** | `String` | `command`: Read only secret store that executes the command line tool of another vault (`gcloud`, `bw`, `pass`...), and reads the secret on its standard output. Reference `@vault://<store>/<path>[#<field>]`, field `password` by default. Available at level `low` of option `security` only. |
| `format` | `Enum[String]` | Format of the output of the tool: `text`: the value, without the last end of line, `line`: the value is the first line, `json`: an object whose keys are the fields.<br/>Allowed values: `text`, `line`, `json`.<br/>Default: `text`. |
| `get` | `Array[String]` | Program (name in `PATH`, or path) and its arguments, executed without shell. `{path}` (required) and `{field}` are replaced with the path and the field of the reference.<br/>Required.<br/>Example: `["gcloud", "secrets", "versions", "access", "latest", "--secret={path}"]`. |
| `timeout` | `Number` | Maximum time of execution in seconds, the tool is then stopped.<br/>Default: `30`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `command`. |
| **type** | `String` | `credential_manager`: Windows Credential Manager secret store (generic credentials of the user). |
| `name` | `String` | Name of the group of secrets: the name of a credential is `<name>:<label>`.<br/>Default: `ascli`. |
| `type` | `Enum[String]` | Vault type selector.<br/>Required.<br/>Allowed values: `credential_manager`. |

> [!NOTE]
> The parameters of one store, without `stores` (for example, `{"type":"file","name":"vault.bin"}`), are deprecated: they define a store named after its type (for example, `file`), which is the default store.
> Set the store in `stores`, and its name in `default` instead: `{"default":"local","stores":{"local":{"type":"file","file":"vault.bin"}}}`.

Secrets used to access a store (`token`, `approle.secret_id`, `password`) are the value, or `@file:<path>` (for example, a credential of `systemd`, or a token written by Vault Agent): the file is read when used, and again when it is modified.
As for extended value `@file:`, reading the file is restricted by option `security` (see [Security Level](#security-level)).
In a YAML file, quote the value: `@` cannot start a plain scalar.

The secret of the default store (`password` of types `file` and `keepass`, `token` of type `vault` without `approle`, of type `1password` with `source` `api`, `config` of type `keeper`, `client_secret` of type `azure` with `auth` `client_credentials`, and, for type `cyberark`, `api_key` with `source` `conjur`, or `key_passphrase` with `source` `ccp` and a `cert`), if not in its parameters, is the value of option `vault_password`.
To avoid exposing the vault password in the shell history, provide it via an environment variable:

```shell
export ASCLI_VAULT_PASSWORD=<YOUR_PASSWORD>
```

> [!TIP]
> Set it interactively using `read` so that it is not recorded in the shell history:
>
> ```shell
> read -rs ASCLI_VAULT_PASSWORD && export ASCLI_VAULT_PASSWORD
> ```

#### Vault: IBM HashiCorp Vault

<https://developer.hashicorp.com/vault>

A store of type `vault` also works with [OpenBao](https://openbao.org) (tested with version 2.7.4), with the same parameters.

Quick start macOS:

```shell
brew tap hashicorp/tap
brew install hashicorp/tap/vault
vault server -dev -dev-root-token-id=<TOKEN>
```

```shell
--vault=@json:'{"default":"corp","stores":{"corp":{"type":"vault","url":"http://127.0.0.1:8200"}}}' --vault-password=<TOKEN>
```

With a token in a file (for example, written and renewed by Vault Agent), read again when the file is modified:

```shell
--vault=@json:'{"default":"corp","stores":{"corp":{"type":"vault","url":"https://vault.example.com:8200","token":"@file:/run/vault/token"}}}'
```

With AppRole authentication, the token is obtained by login, and renewed:

```shell
--vault=@json:'{"default":"corp","stores":{"corp":{"type":"vault","url":"https://vault.example.com:8200","approle":{"role_id":"<ROLE_ID>","secret_id":"@file:/etc/vault/secret_id"}}}}'
```

The server at `url` must answer itself: a redirect is followed only on the same server.
If a standby server of a cluster redirects to the active one, set `url` to the address given in the error, or to the load balancer of the cluster.

#### Vault: System keychain

> [!WARNING]
> **macOS only**

It is possible to manage secrets in macOS keychain.
Commands `list`, `ids` and `overview` are not supported: use the **Keychain Access** app.
Field `url` is not supported: use `description`.

```shell
--vault=@json:'{"default":"keychain","stores":{"keychain":{"type":"system","name":"ascli"}}}'
```

#### Vault: Windows Credential Manager

> [!WARNING]
> **Windows only**

It is possible to manage secrets in Windows Credential Manager, as generic credentials of the user on this computer.
The name of a credential is `<name>:<label>`, where `<name>` is parameter `name` (default: `ascli`). It is not case-sensitive.
The credentials are also visible in the **Credential Manager** control panel, and with `cmdkey /list`.
A credential created there with such a name can be read by `ascli`.

```shell
--vault=@json:'{"default":"windows","stores":{"windows":{"type":"credential_manager","name":"ascli"}}}'
```

Windows limits the size of values: 1280 characters for the password, 512 for the username, 255 for the description, and 256 bytes for the URL.

> [!NOTE]
> Windows does not give access to Credential Manager in a network logon session, for example with SSH or WinRM (error 1312).
> Use a desktop session, or a scheduled task run with the password of the user (**Run whether user is logged on or not**).
> A service or a task that runs as `SYSTEM` has its own credentials, not those of the user.

#### Vault: Linux Secret Service

> [!WARNING]
> **Linux only**

It is possible to manage secrets in the Linux Secret Service (GNOME Keyring, KWallet, KeePassXC...), using the `secret-tool` command of `libsecret` (for example, package `libsecret-tools` on Debian and Ubuntu).
A session with an unlocked keyring is required.
Secrets are grouped with attribute `service`, which is parameter `name` (default: `ascli`).

```shell
--vault=@json:'{"default":"keyring","stores":{"keyring":{"type":"secret_service","name":"ascli"}}}'
```

#### Vault: Encrypted file

It is possible to store and use secrets encrypted in a file, with a store of type `file`:

```json
{"default":"local","stores":{"local":{"type":"file","file":"vault.bin"}}}
```

To configure the encrypted file vault as the default store, set the `vault` option in the global preset:

```shell
ascli config preset set GLOBAL vault @json:'{"default":"local","stores":{"local":{"type":"file","file":"vault.bin"}}}'
```

The vault file is created automatically when the first secret is added - no explicit initialization is needed.
It is read when used, and again when it is modified.

> [!WARNING]
> The `vault_password` option should **not** be stored in the config file: doing so would protect secrets with a password that is itself stored in plain text, defeating the purpose of the vault.
> Use an environment variable as described above, or parameter `password` with `@file:<path>` (for example, a credential of `systemd`).

#### Vault: 1Password

Use `type: 1password` with a `source` parameter to select the backend.

##### Source: API (Connect REST API)

<https://developer.1password.com/docs/connect/>

[1Password Connect](https://developer.1password.com/docs/connect/) exposes a local REST API backed by a 1Password vault.
Deploy the Connect server with Docker, then point `ascli` at it:

```shell
docker run -d --name op-connect \
  -p 8080:8080 \
  -v /path/to/1password-credentials.json:/home/opuser/.op/1password-credentials.json \
  1password/connect-api:latest
```

```shell
--vault=@json:'{"default":"op","stores":{"op":{"type":"1password","source":"api","url":"http://localhost:8080","vault_id":"<VAULT_ID>"}}}' \
--vault-password=<CONNECT_TOKEN>
```

> [!TIP]
> The `vault_id` is the alphanumeric ID shown in the 1Password web app under **Vault Settings**.
> The `vault_password` holds the Connect bearer token generated when creating the Connect server credentials.

> [!NOTE]
> The [1Password Service Accounts API](https://developer.1password.com/docs/service-accounts/) is also supported: use `url=https://api.1password.com` with a service account token as `vault_password`.
> No local server is required in that case.

##### Source: Cli (`op` CLI)

<https://developer.1password.com/docs/cli/>

Requires the `op` CLI to be installed and signed in.
No server to deploy: authentication is handled by the 1Password desktop app (biometric unlock) or by `op signin`.

```shell
--vault=@json:'{"default":"op","stores":{"op":{"type":"1password","source":"cli"}}}'
# or, to target a specific vault and account:
--vault=@json:'{"default":"op","stores":{"op":{"type":"1password","source":"cli","vault":"<VAULT_NAME>","account":"<ACCOUNT_SHORTHAND>"}}}'
```

> [!TIP]
> Install `op` on macOS with `brew install 1password-cli`, then connect it to the desktop app:
> `op signin`

##### Referencing items

An item can be referenced by its title (label) or by its 1Password ID, in `@vault:<item>.<field>`:

```shell
--password=@vault:<ITEM_ID>.password
--password=@vault:<ITEM_TITLE>.password
```

> [!NOTE]
> If several items share the same title, use the item ID (or the `vault` parameter to restrict the search).

#### Vault: Keeper

<https://docs.keeper.io/keeperpam/secrets-manager/overview>

Keeper Secrets Manager (KSM) gives an application access to the records of shared folders of a Keeper vault, without the credentials of a user.
It requires the optional gem `keeper_secrets_manager`:

```shell
gem install keeper_secrets_manager
```

Create an application and a client device in Keeper (see the [Quick Start Guide](https://docs.keeper.io/keeperpam/secrets-manager/quick-start-guide)), share the folders of secrets with the application, and get the configuration of the device (base64 or JSON, for example with `ksm profile export`).
Parameter `config` is the value, or `@file:<path>`:

```shell
--vault=@json:'{"default":"keeper","stores":{"keeper":{"type":"keeper","config":"@file:<KSM_CONFIG_FILE>"}}}'
```

If `config` is not set in the default store, it is the value of option `vault_password`.

A secret is a record of the vault: its label is its title, or its UID.
The field of a reference is `password` by default: standard field of the record (`login`, `password`, `url`...), custom field by its label, or `notes`.
Field `username` is an alias of `login`.

```shell
--password=@vault:<RECORD_TITLE>.password
--password=@vault://keeper/<RECORD_TITLE>#<FIELD>
```

To create records with `config vault create` (type `login`), set parameter `folder_uid`: UID of the shared folder where records are added.
Reading does not need it.

> [!NOTE]
> If several records share the same title, use the UID.
> Deleting a record with `config vault delete` requires that the application has edit permission.

#### Vault: AWS Secrets Manager

<https://docs.aws.amazon.com/secretsmanager/>

Secrets of AWS Secrets Manager are read, not written: create and modify them with AWS tools.
This type requires the optional gem `aws-sdk-secretsmanager`:

```shell
gem install aws-sdk-secretsmanager
```

Authentication is the default credential chain of the AWS SDK: environment variables, profile, SSO (`aws sso login`), IAM role.
No access key is set in the parameters of the store.

All parameters are optional: `region`, `profile` and `endpoint`.

```shell
--vault=@json:'{"default":"aws","stores":{"aws":{"type":"aws","region":"<REGION>"}}}'
```

A reference gives the name or the ARN of the secret.
If the value of the secret is a JSON object, the field of the reference is one of its keys, `password` by default.
If it is another text, it is the value itself, with no field or field `password`.
Binary secrets are not supported.

```shell
--password=@vault://aws/<SECRET_NAME>
--password=@vault://aws/<SECRET_NAME>#<FIELD>
--password=@vault://aws/<SECRET_NAME>?version_stage=AWSPREVIOUS
--password=@vault:<SECRET_NAME>.password
```

The options of a reference are `version_id` and `version_stage`, default is the current version.

The AWS SDK has its own connections: options `http` and `tls`, and variable `http_proxy`, are not used by this type.

The application needs permissions `secretsmanager:GetSecretValue` to read secrets, `secretsmanager:ListSecrets` to list them, and `kms:Decrypt` if they are encrypted with a customer managed key.

#### Vault: Azure Key Vault

<https://learn.microsoft.com/en-us/azure/key-vault/secrets/about-secrets>

Read secrets of Azure Key Vault.
This type is read only: secrets are created and deleted with the tools of Azure (for example, `az keyvault secret set`).
No gem is needed.

Parameter `url` is the URL of the vault, and `auth` is the authentication:

- `client_credentials` (default): an application of Microsoft Entra ID, with `tenant_id`, `client_id` and `client_secret`.
  It works on any computer.
- `managed_identity`: the identity of the virtual machine of Azure where `ascli` runs, without secret.
  Set `client_id` for a user-assigned identity.
- `cli`: the user signed in with `az login` ([Azure CLI](https://learn.microsoft.com/en-us/cli/azure/)).
  Parameter `tenant_id` is optional.

The identity needs permissions `get` and `list` on secrets, for example with role `Key Vault Secrets User`.

```shell
--vault=@json:'{"default":"azure","stores":{"azure":{"type":"azure","url":"https://<VAULT_NAME>.vault.azure.net","tenant_id":"<TENANT_ID>","client_id":"<CLIENT_ID>","client_secret":"@file:<CLIENT_SECRET_FILE>"}}}'
```

If `client_secret` is not set in the default store, it is the value of option `vault_password`.

```shell
--vault=@json:'{"default":"azure","stores":{"azure":{"type":"azure","url":"https://<VAULT_NAME>.vault.azure.net","auth":"cli"}}}'
```

A secret is found by its name.
If its value is a JSON object, the field of a reference is a key of this object, `password` by default.
Else, the only field is `password`: the value.

```shell
--password=@vault:<SECRET_NAME>.password
--password=@vault://azure/<SECRET_NAME>
--password=@vault://azure/<SECRET_NAME>?version=<VERSION_ID>#<FIELD>
```

Disabled secrets cannot be read, and are not listed.
An expired secret is read, with a warning: for Key Vault, the date of expiry is only information.

The login server and the scope of the token are found from the domain of `url`: `vault.azure.net`, `vault.azure.cn` (China), or `vault.usgovcloudapi.net` (US Government).
For another domain, set `scope`, and also `authority` (URL of the login server) with `client_credentials`.

#### Vault: CyberArk

Use `type: cyberark` with a `source` parameter to select the product: `ccp` or `conjur`.
Access is read only: create and delete secrets in CyberArk.
`https` is required in `url`, except for localhost, and the certificate of the server is always validated: use `ca_file` for a private certificate authority.

##### Source: Central Credential Provider (`ccp`)

<https://docs.cyberark.com/credential-providers/latest/en/content/ccp/calling-the-web-service-using-rest.htm>

The application is identified by `app_id`, and authenticated by CCP with a client certificate (`cert` and `key`, PEM files), or its address:

```shell
--vault=@json:'{"default":"ccp","stores":{"ccp":{"type":"cyberark","source":"ccp","url":"https://ccp.example.com","app_id":"<APP_ID>","safe":"<SAFE>","cert":"<CLIENT_CERT_FILE>","key":"<CLIENT_KEY_FILE>"}}}'
```

If the private key is encrypted, its passphrase is `key_passphrase` (the value, or `@file:<path>`), or option `vault_password` for the default store.
If the administrator changed the name of the web service (`AIMWebService`), set it in `web_service`.

A secret is an account: its label is `<safe>/<object>`, or `<object>` in the default safe (parameter `safe`).
The field of a reference is `password` by default, or `username`, `url`, or a property of the account by its name (for example, `Database`):

```shell
--password=@vault://ccp/<OBJECT>
--username=@vault://ccp/<SAFE>/<OBJECT>#username
```

> [!NOTE]
> CCP does not list accounts: commands `list`, `ids` and `overview` are not supported.
> Characters `+`, `&`, `%`, `;` and `*` are not supported in the names of safes and objects.

##### Source: Conjur (`conjur`)

<https://github.com/cyberark/conjur-openapi-spec>

Conjur (open source), Secrets Manager Self-Hosted and Secrets Manager SaaS (`url`: `https://<TENANT>.secretsmgr.cyberark.cloud/api`, `account`: `conjur`).
Parameter `login` is a user, or `host/<id>` for an application, with its API key:

```shell
--vault=@json:'{"default":"conjur","stores":{"conjur":{"type":"cyberark","source":"conjur","url":"https://conjur.example.com","account":"<ACCOUNT>","login":"host/<HOST_ID>","api_key":"@file:<API_KEY_FILE>"}}}'
```

If `api_key` is not set in the default store, it is the value of option `vault_password`.

A secret is a variable: its label is its identifier (for example, `ops/db/password`).
If its value is a JSON object, the field of a reference is one of its fields, `password` by default, else the reference reads the whole value:

```shell
--password=@vault://conjur/<VARIABLE_ID>
--password=@vault://conjur/<VARIABLE_ID>#<FIELD>
```

#### Vault: KeePass

<https://keepassxc.org>

Secrets can be read in a KeePass database: a file `.kdbx` managed with KeePass or KeePassXC.
It requires the tool `keepassxc-cli`, installed with KeePassXC on Windows, macOS and Linux (for example, package `keepassxc-minimal` on Debian).
The tool is found in the `PATH`, or in the usual folder of KeePassXC on Windows and macOS.

```shell
--vault=@json:'{"default":"keepass","stores":{"keepass":{"type":"keepass","file":"<DATABASE_FILE>"}}}' --vault-password=<MASTER_PASSWORD>
```

Parameters:

- `file`: path to the database. A relative path is in the configuration folder.
- `password`: the master password, or `@file:<path>`. In the default store, it is the value of option `vault_password` if not set.
- `key_file`: path to the key file, if the database has one. If there is no `password`, the database has only a key file.

The label of an entry is its path: `<group>/<entry>`, without the root group.
An entry is also found by its title, if it is unique, or by its identifier (UUID, see `config vault ids`).
If several entries have the same path, their labels end with `/<id>`.

The field of a reference is `password` by default: `username`, `password`, `url`, `notes` (or `description`), or a custom attribute by its name.

```shell
--password=@vault:<ENTRY_TITLE>.password
--password=@vault://keepass/<GROUP>/<ENTRY_TITLE>
--password=@vault://keepass/<GROUP>/<ENTRY_TITLE>#<ATTRIBUTE>
```

The database is read when used, and again when it is modified.
Entries in the recycle bin are ignored.
A reference to a field of another entry (`{REF:P@I:...}`) is replaced, other placeholders (for example, `{USERNAME}`) are not.

> [!NOTE]
> This type is read only: add and modify entries with KeePass or KeePassXC.
> To copy all entries to another vault, see [Migration between vaults](#vault-migration-between-vaults): custom attributes are not copied.

#### Vault: Command line tool of another vault

A store of type `command` reads secrets with the command line tool of a vault that has no type of its own: `gcloud`, `bw`, `pass`, `doppler`, `keepassxc-cli`...
The tool is installed and authenticated separately.
The store is read only: secrets are created, listed and deleted with the tool.

Parameter `get` is the program and its arguments, executed without a shell.
`{path}` (required) is replaced with the path of the reference, or the label, and `{field}` with the field (default: `password`).
For example, with Google Cloud Secret Manager:

```shell
--vault=@json:'{"default":"gcp","stores":{"gcp":{"type":"command","get":["gcloud","secrets","versions","access","latest","--secret={path}"]}}}'
```

```shell
--password=@vault:<SECRET_NAME>.password
--password=@vault://gcp/<SECRET_NAME>
```

Parameter `format` tells how to read the standard output of the tool:

| `format` | Value | Field |
|----------|-------|-------|
| `text` (default) | The whole output, without the last end of line | `password` only, or any if `{field}` is used |
| `line` | The first line | Same as `text` |
| `json` | A key of the JSON object | Name of the key (default: `password`) |

Other examples of `get`:

| Tool | `get` | `format` |
|------|-------|----------|
| Bitwarden | `["bw","get","{field}","{path}"]` | `text` |
| pass | `["pass","show","{path}"]` | `line` |
| Doppler | `["doppler","secrets","get","{path}","--plain"]` | `text` |

The tool has an empty standard input: if it asks for a password, it fails.
It is stopped after `timeout` seconds (default: 30).
On Windows, a process that the tool started in background may continue.
An error of the tool, or an empty output, is an error.

If this store is the default store, a secret given to `config preset set` stays in the preset, with a warning.

> [!WARNING]
> As this type executes a program, it is available only at level `low` of option `security`, also when it is in the configuration.
> For example, `mcp server`, whose default level is `high`, refuses an option `vault` that has a store of type `command` (see [Security Level](#security-level)).

> [!NOTE]
> A path or field is refused if it has control characters, or if it would be an option of the tool (argument that begins with `-`).
> On Windows, if the tool is a `.cmd` or `.bat` file (for example, `gcloud`), only letters without accents, digits, spaces and `_ . : / \ @ + -` are accepted, because `cmd.exe` interprets the others.
> Also on Windows, a value with a space cannot end with `\`.
> Do not put a secret in `get`: arguments are visible in the list of processes.

#### Vault: Command in an option value

Without option `vault`, a secret can also be read with a command given in the value of an option, executed by [Extended Value](#extended-value-syntax) `@ruby:`.
It is convenient for a single use; else prefer a store of type `command` (see [above](#vault-command-line-tool-of-another-vault)), which reports the errors of the tool.

Values to give to an option, for example after `--password=`:

| Vault | Value of the option |
|-------|---------------------|
| Google Secret Manager | ``@ruby:'`gcloud secrets versions access latest --secret=<SECRET_NAME>`.chomp'`` |
| Bitwarden | ``@ruby:'`bw get password <ITEM_NAME>`.chomp'`` |
| `pass` (first line) | ``@ruby:'`pass show <SECRET_NAME>`.lines.first.chomp'`` |

In Ruby, a command between backticks is executed by a shell, and its output is returned: `.chomp` removes the end of line.
If the secret is a JSON document, extract the field: ``@ruby:'JSON.parse(`...`)["<FIELD>"]'``.

In a preset, use `@val:` so that the expression is saved, not the secret: the tool is executed only when a command uses the option.

```shell
ascli config preset set <PRESET_NAME> password @val:@ruby:'`gcloud secrets versions access latest --secret=<SECRET_NAME>`.chomp'
```

> [!WARNING]
> Keep the single quotes: between double quotes, a Unix shell executes the command between backticks itself.
> In Windows `cmd`, single quotes are not quotes: use double quotes around the whole argument.

If the tool fails (for example, session expired), its error is displayed, but the value is empty: the command continues, and typically ends with an authentication error.
As type `command`, `@ruby:` is refused at levels `medium` and `high` of option `security` (see [Security Level](#security-level)).

#### Vault: Operations

Secrets of the default store can be manipulated using the `config vault` command:

- `info` : Show vault information
- `ids` : List secret labels in the vault
- `list` : List all secrets with full details
- `overview` : List labels of all secrets with their field names, without values
- `field` : List field names of a secret by label, without values
- `show` : Show a secret by label (or id)
- `create` : Add a new secret to the vault
- `delete` : Delete a secret by label (or id)
- `password` : Set a new password for the vault
- `import` : Import secrets from a JSON array (supports `--bulk`)
- `check` : Check that a [Secret Reference](#vault-secret-references) can be read, without its value

To add a new password entry in the vault for label `<NAME>`:

```shell
ascli config vault create @: label=<NAME> password=@secret:password description='for this account'
```

#### Vault: Migration between vaults

To migrate all secrets from one vault backend to another (for example, from the encrypted file vault to 1Password), use `vault list` piped into `vault import`.

> [!NOTE]
> Use `list` (not `ids`) as the source: `ids` returns only labels, while `list` returns the full secret details needed for import.

```shell
ascli config vault list --format=json --out.level=data --out.secrets=yes \
  --vault=@json:'{"default":"local","stores":{"local":{"type":"file","file":"<SOURCE_VAULT_FILE>"}}}' \
  --vault-password=<SOURCE_PASSWORD> | \
ascli config vault import @json:@stdin: --bulk=yes \
  --vault=@json:'{"default":"op","stores":{"op":{"type":"1password","url":"<CONNECT_URL>","vault_id":"<VAULT_ID>"}}}' \
  --vault-password=<CONNECT_TOKEN>
```

> [!TIP]
> Use `--out.level=data` on the `list` command so that only the raw JSON array is written to stdout, with no table headers or status lines, and `--out.secrets=yes` so that secrets are not replaced by a placeholder.

The `import` command accepts a JSON array where each element is a vault secret object (same schema as `create`).
`--bulk` makes each entry reported individually in the result table; omit it to get a single-line summary.
On error (for example a duplicate label), the default behavior is to stop (`--bfail=yes`).
Pass `--bfail=no` to skip failures and continue with the remaining entries.

#### Vault: Secret references

Secrets can also be read by reference, from any store of option `vault`:

```text
@vault://<store>/<path>[?<options>][#<field>]
```

- `<store>`: name of a store in `stores` of option `vault`.
- `<path>`: path of the secret in the store, and `<field>`: field of the secret. Both are percent-decoded (for example, `%20` for a space).
  For most types, the path is the label, and the field is `password` by default.
  For type `vault`, the path is `<mount>/<path>` in a KV v2 secrets engine, and the field is required.
- `<options>`: options of the store, as a URL query (for example, `version=2`).

References only read secrets: they are managed with the tools of the store (for example, `vault kv put` for HashiCorp Vault), or with `config vault` for the default store.
Compared to `@vault:<label>.<field>`, several stores can be used in the same command, and a HashiCorp Vault store reads any KV v2 mount, a given version, and limits the paths that can be read by reference (`allowed_prefixes`).
Values read by reference are kept in memory for `cache_ttl` seconds.
The configuration of stores is the same as in applications that use the library with references `secret://<store>/<path>` (for example, IBM Aspera Orchestrator).

For example, a HashiCorp Vault server with AppRole authentication, limited to secrets under `kv/aspera/`, and the encrypted file of `config vault` as default store, unlocked with option `vault_password`:

```shell
--vault=@json:'{"default":"local","stores":{"corp":{"type":"vault","url":"https://vault.example.com:8200","approle":{"role_id":"<ROLE_ID>","secret_id":"@file:/etc/vault/secret_id"},"allowed_prefixes":["kv/aspera/"]},"local":{"type":"file","file":"vault.bin"}}}'
```

References in a preset: to field `password` of secret `aspera/faspex` in mount `kv`, and to field `password` (default field of type `file`) of label `<VAULT_LABEL>` in the encrypted file:

```shell
ascli config preset set <PRESET_NAME> @: url=... username=... password=@val:@vault://corp/kv/aspera/faspex#password
ascli config preset set <PRESET_NAME> @: url=... username=... password=@val:@vault://local/<VAULT_LABEL>
```

To check that a reference can be read, without its value (store, version, time of update):

```shell
ascli config vault check @vault://corp/kv/aspera/faspex#password
```

#### Configuration Finder

When a secret is needed by a sub command, the command can search for existing configurations in the configuration file by setting option `secret` to the special value `PRESET`.

The lookup is done by comparing the service URL and username (or access key): the secret is the `password` of the preset, read as `@preset:<PRESET_NAME>.password` (a reference such as `@vault:` is evaluated), and is sent only to the URL of that preset.
For example, for a node of Aspera on Cloud:

```shell
ascli config preset set <PRESET_NAME> @: url=https://<NODE_ADDRESS> username=<ACCESS_KEY_ID> password=@val:@vault:<VAULT_LABEL>.password
ascli aoc admin node do <NODE_ID> v3 info --secret=PRESET
```

When the node has a transfer endpoint on another host (`transfer_url` of the node in Aspera on Cloud), add it to the same preset, so that, at [Security Level](#security-level) `medium` and `high`, the token of the transfers, which holds the secret, is sent to it:

```shell
ascli config preset set <PRESET_NAME> ts.remote_host <TRANSFER_HOST>
```

The value of option `secret`, other than `PRESET`, is used for every access key of the command.
At [Security Level](#security-level) `medium` and `high`, a value read from the configuration is sent only to a URL of the configuration.

#### Securing passwords and secrets

A password can be saved in clear in an [Option Preset](#option-preset) together with other account information (URL, username, and so on).
Example:

```shell
ascli config preset set <PRESET_NAME> @: url=... username=... password=...
```

For more secure storage, first create a vault entry (see [Vault: Operations](#vault-operations)), then refer to it in the preset:

```shell
ascli config preset set <PRESET_NAME> @: url=... username=... password=@val:@vault:<VAULT_LABEL>.password
```

> [!NOTE]
> Use `@val:` in front of `@vault:` so that the [Extended Value](#extended-value-syntax) is not evaluated.

To migrate existing clear-text passwords from presets to the vault in one step, use the `secure` command.
The vault must already be configured (option `vault`, see [Secret Vault](#secret-vault)).

```shell
ascli config preset secure
```

This scans all presets (or a single one if a name is provided) and, for every option whose name denotes a secret, moves the value into the vault and replaces it with a `@vault:` reference.
The name of such an option ends with `password`, `secret`, `passphrase`, `passcode`, `_key`, `apikey`, `crn` or `token`, for example `private_key` (but not `access_key`, nor a public key).
A value that is already a reference, for example `@file:key.pem` or `@env:MY_TOKEN`, is not moved.
Option `vault_password`, the global preset, and secrets inside a `Hash` option (for example `smtp`) are not moved: a warning gives the names of the secrets that are still in a preset.

```shell
ascli config preset secure <PRESET_NAME>
```

When a vault is configured, the `set` and `ask` preset commands automatically move the same values into the vault as they are written, so no manual migration is needed.
To disable this behavior for a single command, pass `--vault=@none:`.

### Private Key

Some Aspera applications allow the user to be authenticated using [Public Key Cryptography](https://en.wikipedia.org/wiki/Public-key_cryptography):

- For SSH: Server
- For OAuth JWT: AoC, Faspex 5, faspio Gateway

It consists of using a pair of associated keys: a private key and a public key.
The same pair can be used for multiple applications.
The file containing the private key (key pair) can optionally be protected by a passphrase.
If the key is protected by a passphrase, then the passphrase is prompted when the key is used.
Some plugins support option `passphrase`.

Keys of type `ed25519` and OpenSSH encoded keys (default on modern Linux) are supported.
See section: [Private key type ed25519](#private-key-type-ed25519).
For OpenSSH encoded keys protected by a passphrase, install gem `bcrypt_pbkdf` (not available for JRuby):

```shell
gem install bcrypt_pbkdf
```

The following sample commands use the shell variable `KEY_PAIR_PATH`.
Set it to the desired safe location of the private key.
Typically, located in folder `$HOME/.ssh` or `$HOME/.aspera/ascli`.
For example:

```shell
KEY_PAIR_PATH=~/.aspera/ascli/<PKEY_NAME>
```

Several methods can be used to generate a key pair.

The format expected for keys is [PEM](https://en.wikipedia.org/wiki/Privacy-Enhanced_Mail).

If another format is used, such as `DER`, it can be converted to `PEM`, for example, using `openssl`.

#### `ascli` for key generation

The generated key is of type `RSA`, by default: **4096** bit.
For convenience, the public key is also extracted with extension `.pub`.
Files are PEM encoded.
The key is not passphrase protected.

```shell
ascli config genkey ${KEY_PAIR_PATH} 4096
```

To display the public key of a private key:

```shell
ascli config pubkey @file:${KEY_PAIR_PATH}
```

#### `ssh-keygen`

Both private and public keys are generated, option `-N` is for passphrase.

```shell
ssh-keygen -t rsa -b 4096 -m PEM -N '' -f ${KEY_PAIR_PATH}
```

#### `openssl`

To generate a key pair with a passphrase, the following can be used on any system:

```shell
openssl genrsa -passout pass:<PASSPHRASE> -out ${KEY_PAIR_PATH} 4096
openssl rsa -pubout -in ${KEY_PAIR_PATH} -out ${KEY_PAIR_PATH}.pub
```

`openssl` is sometimes compiled to support option `-nodes` (no DES, that is, no passphrase, for example, on macOS).
In that case, add option `-nodes` instead of `-passout pass:<PASSPHRASE>` to generate a key without passphrase.

If option `-nodes` is not available, the passphrase can be removed using this method:

```shell
openssl rsa -passin pass:<PASSPHRASE> -in ${KEY_PAIR_PATH} -out ${KEY_PAIR_PATH}.no_des
mv ${KEY_PAIR_PATH}.no_des ${KEY_PAIR_PATH}
```

To change (or add) the passphrase for a key:

```shell
openssl rsa -des3 -in ${KEY_PAIR_PATH} -out ${KEY_PAIR_PATH}.with_des
mv ${KEY_PAIR_PATH}.with_des ${KEY_PAIR_PATH}
```

#### Using an application to generate a key pair

Many applications are available, including on the internet, to generate key pairs.
For example: <https://cryptotools.net/rsagen>

> [!WARNING]
> Private keys are sensitive information, and shall be kept secret (like a password), so using online tools is risky.

### Web service

`ascli` is a command-line tool: it runs in a shell, with the credentials and presets of the user who starts it, and it assumes that only this user uses it.
It is not intended to be a public-facing web server.
When commands come from another program, for example an MCP client, see [Security Level](#security-level).

Some commands start a web server, for a specific client:

| Command | Client | Protection required when `url` is not loopback |
|---|---|---|
| `mcp server`, `http` transport | MCP client | `auth_token`, see [MCP Security](#security) |
| `faspex5 postprocessing` | Faspex 5 web hooks | `secret_token` or `allowed_ips`, see [Faspex 4-style post-processing](#faspex-5-faspex-4-style-post-processing) |
| `faspex5 gateway`, `aoc gateway` | Faspex 4 client applications | `username` and `password`, see [Faspex 4 Gateway](#faspex-5-faspex-4-gateway) |
| `node emulator` | Node API clients, for tests | `username` and `password`, see [Node emulator](#node-emulator) |
| `preview server` | Web application and its browsers, to play videos and show images | `api_key`, see [Video player server](#video-player-server) |

By default, the server listens on a loopback address: `localhost`, an address of `127.0.0.0/8`, or `::1`.
It can be reached only from the same host.

> [!WARNING]
> Loopback restricts the host, not the user: on a host shared with other users, they can also reach the server.
> On such a host, also set the protection of the command.

When the host of `url` is not a loopback address, for example `0.0.0.0` (all interfaces), the server can be reached from the network: the command refuses to start without its protection.
On a network, use HTTPS (`https://` in `url`) or a reverse proxy with TLS: with HTTP, passwords and tokens are sent in clear.

Other features listen on a loopback address only, to receive input from the browser of the user:

- [Web login flow](#web-login-flow): the result of the login, on `redirect_uri`.
- `@secret:`, with option `ui` set to `graphical` (see [Secret Vault](#secret-vault)), or with `mcp server` and the `stdio` transport (see [Secrets entered in a web page](#secrets-entered-in-a-web-page)): the secret entered by the user.

The server serves HTTP, or HTTPS with a certificate.
The following parameters are supported:

| Parameter         | Type     | Default                 | Description                                                      |
|-------------------|----------|-------------------------|------------------------------------------------------------------|
| `url`             | `String` | `http://localhost:8080` | Base URL on which requests are received; a path can be included. | <!-- markdownlint-disable-line -->
| `cert`            | `String` | -       | (HTTPS) Path to certificate file (with ext. `.pfx` or `.p12` for `PKCS12`).        |
| `key`             | `String` | -       | (HTTPS) Path to private key file (PEM), or passphrase for `PKCS12`.                |
| `chain`           | `String` | -       | (HTTPS) Path to certificate chain (PEM only).                                    |

Parameter `url` (base URL) defines:

- If `http` or `https` is used
- The local port number (default 443 for HTTPS, 80 for HTTP)
- The **base path**, that is, the path under which requests are received (useful for routing when a reverse proxy is used).

A web page open in a browser can send requests to a local web server, also on `localhost`.
To refuse them, the server checks each request:

- When `url` is a loopback address (`localhost`, `127.0.0.0/8`, `::1`), header `Host` shall be a loopback name or address, else HTTP 403: a host name that resolves to `127.0.0.1` is refused (DNS rebinding).
- Header `Origin`, sent by browsers, shall be the origin of the server, else HTTP 403.
- A JSON body shall have `Content-Type: application/json`, else HTTP 415: a web page cannot send it to another site without the agreement of that site.

Clients that are not browsers send no `Origin`, and the `Host` of the URL they call.
They shall send the type of a JSON body: for example, with `curl`, add `-H 'Content-Type: application/json'`.

The body of a request is at most 8 MiB, else HTTP 413: these servers receive JSON and forms, read in memory.

### Image and video thumbnails

`ascli` can display thumbnails for images and videos in the **terminal**, using [iTerm2 inline image protocol](https://iterm2.com/documentation-images.html) or through colorized text.

This feature can be used:

- In the `thumbnail` command of `node` when using **gen4/access key** API.
- When using the `show` command of `preview` plugin.
- `coffee` and `image` commands of `config` plugin.
- Any displayed value which is a URL to image can be displayed with option `format` set to `image`

The following options can be specified in option `--out.img`:

| Field | Type | Description |
| ---------- | ------- | -------------------------------------------------------------------------------- |
| `double` | `Bool` | Use double vertical resolution via half-block characters (Unicode). Default is `true` if the terminal supports Unicode (see `utf8`). |
| `font_ratio` | `Number` | Terminal font aspect ratio (height divided by width).<br/>Default: `2.3`. |
| `reserve` | `Integer` | Number of terminal lines reserved for non-image output.<br/>Default: `3`. |
| `text` | `Bool` | Display the image as colorized text instead of using the iTerm2 inline protocol.<br/>Default: `false`. |

Examples:

- Display image as colorized text (requires `rmagick`)

```shell
ascli config image https://eudemo.asperademo.com/wallpaper.jpg --ui=text --out.img.text=true
```

- Display image from byte stream as image in terminal (requires iTerm2-compatible terminal)

```shell
curl -so - https://eudemo.asperademo.com/wallpaper.jpg | ascli config image @stdin:bin
```

- Display image from file (requires iTerm2-compatible terminal)

```shell
ascli config image @stdin:bin < A-team.jpg
```

### Graphical Interactions: Browser and Text Editor

Some actions may require the use of a graphical tool:

- A browser for Aspera on Cloud authentication (web auth method)
- A browser to enter a secret requested with `@secret:`
- A text editor for editing the configuration file

By default, `ascli` assumes that a graphical environment is available on Windows and macOS; on other systems, it relies on the presence of the `DISPLAY` environment variable.
The composite option `ui` (use `--ui=help` to display this schema) selects the mode, the way a web login is received, and the browser command:

| Field | Type | Description |
| ------------- | ------------- | -------------------------------------------------------------------------------- |
| `ask_optional` | `Bool` | With `interactive`: also ask for optional options that are not set.<br/>Default: `false`. |
| `command` | `Array[String]` | Command that opens a URL, instead of the system default. First item is the executable (full path, or name of an executable found in `PATH`), then its arguments. The URL is added as last argument. When set, it is used to open URLs, whatever the `mode`. |
| `hidden_silent` | `Bool` | Secrets typed or pasted on a terminal are read without any feedback (no echo, no mark), as `getpass`. By default, a mark shows whether something was typed or pasted, without revealing the length.<br/>Default: `false`. |
| `interactive` | `Bool` | Ask the user for missing mandatory options and arguments (e.g. a password), instead of failing.<br/>Default: `false`. |
| `mode` | `Enum[String]` | - `auto`: `browser` on Windows and macOS, or if env var `DISPLAY` is set, else `terminal`.<br/>- `terminal`: URLs to open are displayed on terminal, and secrets are entered on terminal.<br/>- `browser`: a browser opens URLs, and secrets are entered on a web page.<br/>`text` is an alias for `terminal`, and `graphical` is an alias for `browser`.<br/>Files to edit are always opened with a text editor, whatever the `mode`.<br/>Allowed values: `auto`, `terminal`, `browser`, `text`, `graphical`.<br/>Default: `auto`. |
| `web_auth` | `Enum[String]` | How the result of a web login (`--auth=web`, SSO) is received.<br/>- `port`: `ascli` listens on the loopback port of `redirect_uri`, the browser is redirected to it.<br/>- `paste`: no port is opened. After login, the browser shows a connection error on `redirect_uri`: copy the full URL from the address bar of the browser and paste it in the terminal. Use it when the browser cannot reach the host that runs `ascli` and a SSH tunnel is not possible. For `shares`, Shares displays a code (a long text of letters, digits, `-` and `_`) instead: paste it in the terminal.<br/>Allowed values: `port`, `paste`.<br/>Default: `port`. |

A plain value is the `mode`:

- `--ui=browser` (or `graphical`) forces a graphical environment: a browser is opened for URLs or secrets.
- `--ui=terminal` (or `text`) forces a text environment: the URL to open is displayed on terminal, and secrets are entered on terminal.
- `--ui=auto` selects the mode from the environment (default).

The browser is opened, by priority, with: `--ui.command`, or the system default.
The system default is opened with the following command:

| OS      | Command                |
|---------|------------------------|
| macOS   | `open <url>`           |
| Windows | `start explorer "<url>"` |
| Linux   | `xdg-open <url>`       |

To edit a file (for example `config open`), whatever the `mode`, the editor is, by priority: the command in the environment variable `EDITOR`, else `notepad.exe` on Windows, else the system default above (or `--ui.command` if defined).

When a command is defined, it is used to open URLs whatever the `mode`.
The command is an array: the URL is appended as last argument.
The executable is either a full path, or the name of an executable found in the `PATH`.
For example, to use Firefox:

```bash
ascli config echo @secret: --ui=browser --ui.command=@json:'["firefox","--private-window"]'
```

### Web login flow

Authentication methods that need a user login in a browser (`--auth=web`, including for Shares) all work the same way: `ascli` listens on a local port, the browser is redirected to it after login.

![Web login flow: `ascli` listens on a loopback port and receives the result of the login from the browser](login-flow.svg)

1. `ascli` generates a random `state` and starts a local HTTP server on the loopback address of `redirect_uri` (default: `http://localhost:12345`).
   With `localhost`, it listens on both `127.0.0.1` and `::1`: if another program already uses the port on one of them, `ascli` stops with an error, as the browser could send the result of the login to that program.
2. `ascli` opens the login URL in the browser (see [Graphical Interactions](#graphical-interactions-browser-and-text-editor)): the authorization endpoint with `redirect_uri` and `state` for `web`, or, for Shares, the SAML login page with `RelayState`.
   If no graphical environment is available, the URL is displayed, to be opened on any browser of the same host.
3. The user logs in on the server, possibly redirected to an identity provider.
4. The server redirects the browser to `redirect_uri`, with the OAuth code (`web`), or, for Shares, the tokens, and the `state`.
5. The browser sends this request to `ascli`, which checks that `state` is the one it generated, and stops listening.
6. `ascli` requests the token to the server: exchange of the code (`web`) or, for Shares, of the refresh token, and saves it in the cache.
   For Faspex 5, the code is protected with PKCE: `ascli` sends a challenge with the login URL, and the matching verifier with the code.
   Next calls use the cached token, renewed if needed without a browser.

The code or tokens never go to another host than the local one: the host of `redirect_uri` shall be loopback.

#### Option `ui.web_auth`

Option `ui.web_auth` (part of the composite option `ui`, see [Graphical Interactions](#graphical-interactions-browser-and-text-editor)) selects how the result of a web login is received:

| Value            | Local port | Use when |
|------------------|------------|----------|
| `port` (default) | Yes: `ascli` listens on the loopback address of `redirect_uri` | The browser runs on the same system as `ascli`, or an SSH tunnel is possible. |
| `paste`          | No: `redirect_uri` is only used in the login URL | The browser cannot reach the system that runs `ascli`, and no tunnel is possible. |

With `paste`, after login the user gives the result to `ascli` through the terminal (it is hidden, as it contains a code or tokens: see [Hidden Input](#hidden-input)):

- the code displayed by Shares (a long text of letters, digits, `-` and `_`), or the code shown by `ascli config web_login` on the workstation,
- or the full URL (or only the query) from the address bar of the browser, which shows a connection error on `redirect_uri`: this is expected.

In all cases the `state` is checked.
Details are in the following sections.

Example:

```shell
ascli <PLUGIN> <COMMAND> --ui=terminal --ui.web_auth=paste
```

#### Web login when the browser is on another system

The browser sends the result of the login to `redirect_uri`, on the loopback address of the system where the browser runs.
If `ascli` runs on another system than the browser (for example, `ascli` is installed on a server, and the user is connected with SSH from a workstation), the redirection does not reach `ascli`.

To solve this, forward the port of `redirect_uri` from the workstation to the server with an SSH tunnel, and open the login URL in the browser of the workstation:

1. On the workstation, open the SSH session with a tunnel (same port on both sides, default `12345`):

   ```shell
   ssh -L 127.0.0.1:12345:127.0.0.1:12345 <SERVER_USER>@<SERVER_HOST>
   ```

2. In this session, run the command with `--ui=terminal`, so that the login URL is displayed instead of opening a browser on the server (this is the default if the server has no graphical environment):

   ```shell
   ascli <PLUGIN> <COMMAND> --ui=terminal
   ```

3. Copy the displayed URL in the browser of the workstation, and log in.
4. The browser is redirected to `http://localhost:12345`: the tunnel sends the request to `ascli` on the server, and the flow continues as described above.

The tunnel only exists as long as the SSH session is open.

If no tunnel is possible (for example, a jump server between the workstation and the server), use `--ui.web_auth=paste`: `ascli` then opens no local port, and the result of the login is given through the terminal.
There are two ways, depending on whether `ascli` is also installed on the workstation.

With `--ui.web_auth=port` (default), in an SSH session with `--ui=terminal`, a warning reminds this option.

##### With `ascli` on the workstation

`ascli` on the workstation opens the login page, receives the redirection of the browser, and shows a code to paste in the terminal of the server.
Nothing else is needed on the workstation: no configuration, no preset, no access to the server of the application.
The exchange of the code for a token is done by `ascli` on the server: the secret of the client does not leave it.

1. In the SSH session, run the command with `--ui=terminal --ui.web_auth=paste`:

   ```shell
   ascli <PLUGIN> <COMMAND> --ui=terminal --ui.web_auth=paste
   ```

2. `ascli` displays a message that proposes the two ways to log in, with the login URL for the first one, and a command to run on the workstation for the second one: it contains a code made of letters, digits, `-` and `_`. Then `ascli` waits:

   ```text
   USER ACTION: To continue, choose one of these two ways:
     1. With any browser (ascli is not needed on the workstation):
        - Open this URL in a browser and log in:
            https://...
        - The browser shows a connection error on http://localhost:12345: this is expected.
        - Copy the full URL from the address bar of the browser, and paste it in the prompt below.
     2. If ascli is installed on the workstation that has the browser:
        - Run there:
            ascli config web_login <CODE>
        - Log in in the page that opens.
        - Copy the code shown by the browser, and paste it in the prompt below.
   ```

   The command is displayed only if `ascli` does not start the browser itself (`--ui=terminal` without `--ui.command`).
   If the browser is started by `ascli` (`--ui=graphical`, or `--ui.command`), it is on the same host as `ascli`, and the redirection may be immediate (user already logged in): only the steps to log in, copy the URL from the browser and paste it are displayed.

3. On the workstation, run this command.
   The first time for a login host, `ascli` displays the host of the login page, and asks to trust it (`yes`): it opens a URL that comes from another system.
   Trusted hosts are saved; without a terminal, an unknown host is refused.
   `ascli` then opens the browser on the login page and listens on `redirect_uri`.
4. Log in. The browser shows a page "Login Complete" with the code to paste, hidden by default:
   - The button **Copy** puts the code in the clipboard.
   - The **eye** button shows or hides the code, to select it manually.
5. Paste the code in the terminal of the server ([hidden](#hidden-input): `🔑` becomes `…`). `ascli` on the server checks the `state`, and the flow continues as described above, from step 6.

The command on the workstation:

- accepts only a login page in `https`, and a `redirect_uri` on a loopback address; the host shown for confirmation is the one of the URL, not a label given in the code;
- is available only at security level `low`;
- ends once the browser has received the page with the code; the port of `redirect_uri` shall be free on the workstation (the URL is registered for the login and cannot be changed);
- gives to the server only the parameters it needs (the `code` and the `state`).

The codes are compressed and encrypted with a key that is not secret (derived from a constant and the current time, in slots of 15 minutes): they are hard to read and are valid for 15 to 30 minutes (the clocks of both computers must be correct), but they are **not confidential**: do not keep them, nor send them. The code shown by Shares also uses the random `state` of the login in its key.
The codes are authenticated: a code that is incomplete, mistyped or modified is detected.
Spaces and line breaks are ignored (letter case matters): a code displayed on several lines can be pasted.

##### Without `ascli` on the workstation

If `ascli` is not installed on the workstation, the URL of the error page is used:

1. In the SSH session, run the command with `--ui=terminal --ui.web_auth=paste`.
2. Copy the displayed login URL in the browser of the workstation, and log in.
3. The browser is redirected to `redirect_uri` (for example `http://localhost:12345/?code=...&state=...`) and shows a connection error: this is expected.
4. Copy the full URL from the address bar of the browser, and paste it in the terminal ([hidden](#hidden-input), as it contains a code or tokens).
   The query alone (`code=...&state=...`) is also accepted.
   The `state` is mandatory: it is checked like in the standard flow, then the flow continues from step 6.

Both ways accept, at the prompt, the code, the URL or the query.
If standard input is not a terminal, the line is read from it.
The size of a pasted line may be limited by the terminal: the code of the reply contains only what is needed.

Notes:

- For Shares with `--auth=web`, `paste` is simpler: Shares itself displays the code, so neither the tunnel, nor `ascli config web_login`, nor the URL of the error page is used (see [Authentication of SAML users](#authentication-of-saml-users)).
- The port must be free on the workstation.
  To use another port, change it in the tunnel and in `--redirect-uri`, for example `--redirect-uri=http://localhost:23456` and `-L 127.0.0.1:23456:127.0.0.1:23456`.
  For Aspera on Cloud, this `redirect_uri` shall also be declared in the API client (see [API Client Registration](#api-client-registration)).
- The tunnel listens on `127.0.0.1`: if the browser resolves `localhost` to `::1`, use `--redirect-uri=http://127.0.0.1:12345`.
- On Windows, `ssh` is the OpenSSH client provided with the system; with PuTTY, add a local port forwarding (Connection &rarr; SSH &rarr; Tunnels) from `127.0.0.1:12345` to `127.0.0.1:12345`.
- Another solution is X11 forwarding: run an X server on the workstation (for example `VcXsrv` or X410 on Windows) and connect with `ssh -X`.
  The browser then runs on the server and is displayed on the workstation, so no tunnel is needed.
  It is heavier (X server to install, slower display), and the browser is the one of the server.
- Without interaction (automation), prefer a method that needs no browser, such as `--auth=jwt` for Aspera on Cloud.

### Logging, Debugging

The gem is equipped with traces, mainly for debugging and learning APIs.
The composite option `log` groups all logging parameters (use `--log=help` to display this schema):

| Field | Type | Description |
| ------- | ------------ | ------------------------------------------------------------------------- |
| `format` | `Enum[String]` | Log line formatter. Use `@ruby:` for a custom lambda.<br/>Allowed values: `default`, `caller`, `standard`.<br/>Default: `default`. |
| `level` | `Enum[String]` | Minimum log level displayed.<br/>Allowed values: `trace2`, `trace1`, `debug`, `info`, `warn`, `error`, `fatal`, `unknown`.<br/>Default: `warn`. |
| `secrets` | `Bool` | Show passwords and secrets in logs.<br/>Default: `false`. |
| `type` | `Enum[String]` | Log output destination.<br/>Allowed values: `stderr`, `stdout`, `syslog`.<br/>Default: `stderr`. |

> [!TIP]
> Option `log_level` is a shorthand for `log.level`.
> Options `log_format`, `logger`, and `log_secrets` are deprecated: use `log.format`, `log.type`, and `log.secrets`.

#### `log.level` and `log.secrets`

To increase debug level, use option `log_level` (for example, using command line `--log-level=xx`, env var `ASCLI_LOG_LEVEL`, or an [Option Preset](#option-preset)).

> [!NOTE]
> When using the `direct` agent (`ascp`), additional transfer logs from `ascp` can be activated using `ascp` options and `ascp_args`, see [`direct`](#agent-direct).

By default, passwords and secrets are redacted from logs.
Set `log.secrets` to `yes` to include secrets in logs.
This is available at [Security Level](#security-level) `low` only: the logs are the ones of the operator, for example those of `mcp server`.

#### `log.format`

Key `format` of option `log` supports a few pre-defined formatters or a custom one using `@ruby:`.
A custom formatter is a lambda that takes 4 arguments; see [Ruby Formatter](https://github.com/ruby/logger/blob/master/lib/logger/formatter.rb): `severity`, `time`, `progname`, `msg`.
The default formatter is:

```ruby
->(s, _d, _p, m){"#{s[0..2]}#{s[-1]} #{m}\n"}
```

#### Logging examples

- Display debugging log on `stdout`:

```shell
ascli config preset overview --log.level=debug --log.type=stdout
```

- Log errors to `syslog`:

```shell
ascli config preset overview --log-level=error --log.type=syslog
```

Or using the composite option in a preset:

```yaml
log:
  level: error
  type: syslog
```

> [!NOTE]
> When `ascli` is used interactively in a shell, the shell itself will usually log executed commands in the history file (`history | grep ascli`).

### Learning Aspera Product APIs (REST)

`ascli` uses mainly REST APIs to interact with Aspera applications.

To get traces of execution, with dump of API calls, use argument: `--log-level=debug`.

To display HTTP/S traffic set option `log_level` to `trace2`: `--log-level=trace2`.
It will display the exact content of HTTP requests and responses.

### HTTP socket parameters

The validation of the certificates of servers is controlled by option `tls` (use `--tls=help` to display this schema):

| Field | Type | Description |
| ------------- | ------------- | -------------------------------------------------------------------------------- |
| `ignore` | `Array, String` | URLs whose certificate is not validated, e.g. `https://<ADDRESS>:<PORT>`: only the address and the port are used. A single URL can be given as a string. |
| `insecure` | `Bool` | Do not validate any certificate. Do not use in production.<br/>Default: `false`. |
| `trusted_certs` | `Array, String` | Trusted certificates, instead of the default store of the system. Each item is a file (PEM, one or several certificates), a folder, or `DEF` for the default locations of the system (OpenSSL, or env vars `SSL_CERT_FILE` and `SSL_CERT_DIR`). For REST calls, a folder is looked up by OpenSSL: certificates are found by the hash of their subject (`openssl rehash`). For `ascp` (WSS), the files of a folder with extension `.crt`, `.cer`, `.pem` or `.der` are given. A single location can be given as a string. Not set or empty: default locations of the system. Given to agent `direct` as its parameter `trusted_certs`, unless set in option `transfer`. |
| `warn` | `Bool` | Warn when a certificate is not validated (once for each address and port).<br/>Default: `true`. |

Options `insecure`, `ignore_certificate`, `warn_insecure` and `cert_stores` are deprecated: use `tls.insecure`, `tls.ignore`, `tls.warn` and `tls.trusted_certs`.

To ignore SSL certificate for **any** address/port, use `--tls.insecure=yes`.
To ignore SSL certificate for a list of specific address/port, set `tls.ignore` to a URL or an `Array` of URLs for which the certificate is ignored (only the address and port are matched), for example, `--tls.ignore=https://127.0.0.1:9092` or `--tls.ignore=@list:,https://127.0.0.1:9092,https://127.0.0.1:9093`

> [!NOTE]
> Ignoring certificate also applies to `ascp` WSS.

Ignoring a certificate is **not recommended**.
It is preferable to add the certificate to the trusted store.
When certificate validation is skipped, a warning is displayed.
To disable this warning, set `tls.warn` to `no`.

HTTP connection parameters (not `ascp` WSS) can be adjusted using option `http` (deprecated: `http_options`):

| Field | Type | Description |
| ----------------------- | ------------------- | -------------------------------------------------------------------------------- |
| `ca_file` | `String` | File with the CA certificates that verify the certificate of the server (HTTPS). (SSL) |
| `download_partial_suffix` | `String` | File suffix appended to the target filename while a download is in progress, without folder separator. (Rest)<br/>Default: `.http_partial`. |
| `jwt_accepted_offset_sec` | `String, Number` | Tolerance of clock difference with the server: a generated JWT is valid since this duration in the past (`nbf`). (OAuth) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `300`. |
| `jwt_expiry_offset_sec` | `String, Number` | Validity of a generated JWT, used to request a token. (OAuth) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `3600`. |
| `keep_alive_timeout` | `String, Number` | Maximum time in seconds to keep an idle persistent connection open. (Net::HTTP) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `2`. |
| `open_timeout` | `String, Number` | Maximum time in seconds to wait for a connection to be established. (Net::HTTP) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `60`. |
| `proxy` | `Hash` | Proxy of the HTTP/S connections, by URL (`url`) or by proxy auto-configuration script (`pac`), and its credentials. Without `url` and `pac`, the proxy is the one of environment variable `http_proxy`. (Proxy) |
| `proxy.pac` | `String` | Proxy auto-configuration script (PAC), JavaScript code with function `FindProxyForURL`, e.g. `@file:proxy.pac` or `@uri:https://<HOST>/proxy.pac`: the first proxy of type `PROXY` that it returns is used, none for `DIRECT`. Exclusive with `url`. |
| `proxy.password` | `String` | Password for the proxy (`url`, or the one returned by `pac`). |
| `proxy.url` | `String` | URL of the proxy, without credentials (see `username` and `password`), e.g. `http://proxy.example.com:3128`. Not for a server on the local host. Not for the hosts of environment variable `no_proxy`. Exclusive with `pac`. Empty: direct connection, also with environment variable `http_proxy`. |
| `proxy.username` | `String` | User name for the proxy (`url`, or the one returned by `pac`). |
| `read_timeout` | `String, Number` | Maximum time in seconds to wait for data to be read from the server. (Net::HTTP) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `60`. |
| `retry_max` | `Integer` | Maximum number of retry attempts. (Rest)<br/>Default: `1`. |
| `retry_on_error` | `Bool` | Retry the request on any HTTP error response or network error (e.g. no response in `read_timeout` for a method not in `retry_on_timeout`). (Rest)<br/>Default: `false`. |
| `retry_on_rate_limit` | `Bool` | Retry the request on HTTP 429 Too Many Requests, after the delay given by the server (`Retry-After`). (Rest)<br/>Default: `true`. |
| `retry_on_timeout` | `Bool, Array[String]` | Retry the request on connection timeout, and on no response in `read_timeout` if its HTTP method is in the list. (Rest) `true` is `[GET]`, `false` retries no timeout.<br/>Default: `true`. |
| `retry_on_unavailable` | `Bool` | Retry the request on HTTP 503 Service Unavailable. (Rest)<br/>Default: `true`. |
| `retry_sleep` | `String, Number` | Delay in seconds between retry attempts, unless the server gives one (`Retry-After`). (Rest) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `4`. |
| `ssl_options` | `Array` | List of OpenSSL option flags to set on the HTTP session (e.g. `IGNORE_UNEXPECTED_EOF`), or integer that replaces all flags. (SSL) |
| `token_cache_max_age` | `String, Number` | Age in seconds (since it was obtained) after which a cached OAuth token is discarded, when the end of its validity is not known: a refresh token whose lifetime is not given by the server, or a token without expiration. A token is otherwise discarded when it expires, and its refresh token, if any. (OAuth) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `30d`. |
| `token_refresh_max_age` | `String, Number` | Age in seconds (since it was obtained) above which the token is proactively refreshed, `0` for no limit. E.g. keeps a session alive when the refresh token expires at the same time as the token (Shares). (OAuth) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `0`. |
| `token_refresh_threshold` | `String, Number` | Remaining token lifetime in seconds below which the token is proactively refreshed. (OAuth) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `120`. |
| `user_agent` | `String` | Value sent in the `User-Agent` HTTP request header. (Rest) |
| `verify_mode` | `String` | OpenSSL verify mode of the server certificate, e.g. `none` to disable validation. (SSL) |
| `write_timeout` | `String, Number` | Maximum time in seconds to wait for data to be written to the server. (Net::HTTP) A duration, e.g. `30s`, `12h`, `1d`, `1h 30m`, a plain number is seconds.<br/>Default: `60`. |

Time values are durations: a number of **seconds** (`Integer` or `Float`), or a `String`, e.g. `30s`, `12h`, `1d`, `1h 30m`, `1d 02:00:00`.

A request is retried, up to `retry_max` times, on a connection timeout or no response in `read_timeout` for the HTTP methods of `retry_on_timeout` (`true`: `GET` only, e.g. `--http.retry_on_timeout=@list:,GET,POST`), HTTP 503 (`retry_on_unavailable`), HTTP 429 (`retry_on_rate_limit`), or any error (`retry_on_error`).
It waits the delay given by the server (header `Retry-After` of HTTP 429 and 503), else `retry_sleep`.
At security levels `medium` and `high`, these values have a maximum for a client (see [Security Level](#security-level)).
Any additional key is forwarded as a setter to the `Net::HTTP` session, at security level `low` only (see [Security Level](#security-level)).
For a full list, refer to the Ruby library: [`Net::HTTP`](https://github.com/ruby/net-http/blob/master/lib/net/http.rb).

Like any other option, those can be set either on command line, or in configuration file, either in a global preset or server-specific one.

Example:

```shell
ascli aoc admin package list --http.read_timeout=10
```

With a server whose token and refresh token expire at the same time (e.g. Shares: 24 hours), `token_refresh_max_age` refreshes the token before its refresh token expires.
A command executed between this age and the expiration refreshes the token: the session lasts, without a new login, as long as no more than the lifetime minus `token_refresh_max_age` passes between two commands.
A higher value shortens this interval: a value equal to or greater than the lifetime refreshes the token too late.
For example, with Shares, a command at least every 12 hours keeps the session alive:

```shell
ascli shares files browse / --http.token_refresh_max_age=12h
```

The option `ssl_options` corresponds to a list of options as listed in `man SSL_CTX_set_options`.
The default initial value is the default of Ruby as specified in `openssl/ssl.rb`.
Each option can be specified as a `String` with the same name as in the OpenSSL library by removing the prefix: `SSL_OP_`, or an `Integer` (for example, `0` resets to no option).
If the name appears in the list, the option is set.
If the name appears in the list prefixed with a hyphen (`-`), the option is cleared.
For example to enable option `SSL_OP_CIPHER_SERVER_PREFERENCE`, add it to the list as `CIPHER_SERVER_PREFERENCE`.
To disable option `SSL_OP_SAFARI_ECDHE_ECDSA_BUG`, add it as `-SAFARI_ECDHE_ECDSA_BUG`.

Example:

```json
{"ssl_options":["CIPHER_SERVER_PREFERENCE","-SAFARI_ECDHE_ECDSA_BUG"]}
```

### Proxy

There are several types of network connections, each of them uses a different mechanism to define a (forward) **proxy**:

- REST calls (APIs) and HTTP Gateway
- `ascp` WSS and Legacy Aspera HTTP/S Fallback
- `ascp` SSH and UDP (Aspera FASP)

See the following sections.

#### Proxy for REST and HTTP Gateway

REST API calls and transfers based on HTTP Gateway both use Ruby's `Net::HTTP` class.

The proxy is defined by key `proxy` of option `http`, either by URL (`url`), or by a [Proxy Auto Configuration (PAC)](https://en.wikipedia.org/wiki/Proxy_auto-config) script (`pac`), and if the proxy requires credentials: `username` and `password`.

```shell
ascli --http.proxy.url=http://proxy.example.com:3128 --http.proxy.username=<USERNAME> --http.proxy.password=<PASSWORD> ...
```

`url` is the URL of the proxy, without credentials: scheme `http` (or `https` for a TLS connection to the proxy, not supported by Ruby 3.3), host and port, e.g. `http://proxy.example.com:3128`.
The credentials are given in `username` and `password`: the password is hidden in logs and in the display of presets, and can be a reference, e.g. `@vault:`.
A server on the local host (e.g. `localhost`, or the application used by agents `desktop` and `connect`) is always connected directly.
The hosts listed in environment variable `no_proxy` are connected directly.
With an empty `url` (`--http.proxy.url=`), the connection is direct, also if environment variable `http_proxy` is set.

As for any option of type `Hash`, the keys given by several sources are merged: with a proxy and its `username` and `password` in a preset, `--http.proxy.url=` followed by the URL of another proxy sends them to the other proxy.
Give also the credentials of the other proxy, or remove them: `--http.proxy.username=@none: --http.proxy.password=@none:`.

Without `url` and `pac`, `Net::HTTP` uses the proxy of environment variable `http_proxy` (**lower case**), see [Ruby find proxy](https://rubyapi.org/4.0/o/uri/generic#method-i-find_proxy): the URL of the proxy, with optional credentials.
Syntax is: `(http|https)://[user:password@]host:port`.
For example, `http://myproxy.org.net:3128`.

> [!NOTE]
> Ruby expects a URL and `myproxy.org.net:3128` alone is **not** valid.

```shell
export http_proxy=http://<USERNAME>:<PASSWORD>@proxy.example.com:3128
```

`pac` is a JavaScript script that defines function `FindProxyForURL`.
The first proxy of type `PROXY` that it returns for the URL of the server is used, with the credentials of `username` and `password`, if any.
For `DIRECT`, the connection is direct.
To read the script from a file or a URL (`http:`, `https:` and `file:`), use prefix: `@file:` or `@uri:`.
A minimal script can be specified to define the use of a local proxy:

```shell
ascli --http.proxy.pac='function FindProxyForURL(url, host){return "PROXY localhost:3128"}' ...
```

The proxies used for a URL (by `pac`, or `url`) can be tested with command: `config proxy_check`.
Example, using command line option:

```shell
ascli config proxy_check --http.proxy.pac='function FindProxyForURL(url, host) {return "PROXY proxy.example.com:3128;DIRECT";}' http://example.com
```

```text
proxy://proxy.example.com:3128
```

```shell
ascli config proxy_check --http.proxy.pac=@file:./proxy.pac http://www.example.com
```

```text
proxy://proxy.example.com:8080
```

```shell
ascli config proxy_check --http.proxy.pac=@uri:http://server/proxy.pac http://www.example.com
```

```text
proxy://proxy.example.com:8080
```

> [!NOTE]
> Deprecated options, still accepted: `http_proxy` (URL with optional credentials) sets `url`, `username` and `password`, `fpac` sets `pac`, and `proxy_credentials` (`Array` of username and password) sets `username` and `password`.

#### Proxy for Legacy Aspera HTTP/S Fallback

To specify a proxy for legacy HTTP fallback, use transfer spec parameter `http_fallback_proxy` (agents `direct` and `transferd`), with the address of the proxy without scheme:

```shell
--ts=@json:'{"http_fallback_proxy":{"url":"proxy.example.com:3128","username":"<USERNAME>","password":"<PASSWORD>"}}'
```

#### FASP proxy (forward) for transfers

To specify a FASP proxy (forward), set the [**transfer-spec**](#transfer-specification) parameter: `proxy` (only supported with the `direct` agent).

For example, for an Aspera forward proxy not encrypted (HTTP) without authentication running on port 9091, the option would be:

```shell
--ts=@json:'{"proxy":"dnat://proxy.example.org:9091"}'
```

Or, alternatively, (prefer transfer spec like above, generally):

```shell
--transfer=@json:'{"ascp_args":["--proxy","dnat://proxy.example.org:9091"]}'
```

### FASP configuration

`ascli` uses one of the transfer agents to execute transfers.

By default, it uses the `direct` agent, which is a local `ascp`.
Nevertheless, `ascli` does not come with `ascp` installed.
This is the reason why it is advised to install the Aspera Transfer Daemon during installation (`ascli transferd install`).

By default, `ascli` uses the `ascp` binary found in **well known locations**, that is, typical Aspera product installation paths.

The `config` plugin allows finding and specifying the location of `ascp`.
It provides the following commands for `ascp` sub-command:

- `show` : Show the path of `ascp` used
- `info` : Show information on `ascp` and its environment
- `install` : Install the Transfer SDK (deprecated, same as `transferd install`)
- `spec` : List transfer spec parameters supported by `ascp`
- `schema` : Show the JSON schema of the transfer spec
- `errors` : List known `ascp` errors and whether they are retry-able
- `products list` : List Aspera transfer products available locally

#### Selection of `ascp` location for [`direct`](#agent-direct) agent

Key `folder` of option `sdk` specifies the location of `ascp`.
By default, `ascli` uses `ascp` from the Transfer SDK installed in its configuration folder (see `transferd install`).

To override and use an alternate `ascp` path, use `--sdk.folder=` (or `--sdk=`, a plain value is the folder).

For a permanent change, set a global default.
For example, `<INSTALL_DIR>` could be `~/my_install_dir` on Linux, or `C:\Users\admin\.aspera\ascli\sdk` on Windows.

Using a POSIX shell:

```shell
ascli config preset set GLOBAL sdk.folder <INSTALL_DIR>
```

```text
INFO Updated: global_common_defaults: sdk.folder <- <INSTALL_DIR>
INFO Saving config file: /home/john/.aspera/ascli/config.yaml
```

If the path has spaces, read section: [Shell and Command line parsing](#command-line-parsing-special-characters).

A special value `product:<PRODUCT_NAME>` can be used for `sdk.folder`.
It specifies to use `ascp` from the given product name.
A special value for product name is `FIRST`, which means: use the first product found in the internal list.
In that case, other files (SSH keys, `aspera.conf`, `transferd`) are still taken from the default SDK folder.

Locally installed Aspera products can be listed with:

```shell
ascli config ascp products list
```

```text
╭───────────────────────────────────────┬──────────────────────────────────────╮
│ name                                  │ app_root                             │
╞═══════════════════════════════════════╪══════════════════════════════════════╡
│ IBM Aspera Transfer SDK               │ /Users/laurent/.aspera/sdk           │
│ IBM Aspera for Desktop                │ /Applications/IBM Aspera.app         │
│ IBM Aspera Connect                    │ /Applications/IBM Aspera Connect.app │
│ IBM Aspera High-Speed Transfer Server │ /Library/Aspera                      │
╰───────────────────────────────────────┴──────────────────────────────────────╯
```

To permanently use the `ascp` of a product:

```shell
ascli config preset set GLOBAL sdk.folder 'product:IBM Aspera Connect'
```

```text
INFO Updated: default: config <- global_common_defaults
INFO Updated: global_common_defaults: sdk.folder <- product:IBM Aspera Connect
INFO Saving config file: /home/john/.aspera/ascli/config.yaml
```

To show the path of currently used `ascp`:

```shell
ascli config ascp show
```

```text
/Users/laurent/.aspera/sdk/ascp
```

```shell
ascli config ascp info
```

```text
╭─────────┬──────────────────────────────────────────────────╮
│ field   │ value                                            │
╞═════════╪══════════════════════════════════════════════════╡
│ ascp    │ /Users/john/.aspera/sdk/ascp                     │
...
╰─────────┴──────────────────────────────────────────────────╯
```

### Transfer Clients: Agents

Some actions on Aspera Applications lead to file transfers (upload and download) using the FASP protocol (`ascp`).
Transfers will be executed by a transfer client, here called **Transfer Agent**.

The following agents are supported and selected with option `transfer`:

| `transfer` | location | Description of agent          |
|----------|----------|-------------------------------|
| [`direct`](#agent-direct)          | local    | direct execution of `ascp`    |
| [`transferd`](#agent-transfer-daemon) | local    | Aspera Transfer Daemon        |
| [`connect`](#agent-connect-client) | local    | Aspera Connect Client (to be deprecated in 2027, use `desktop`) |
| [`desktop`](#agent-desktop-client) | local    | Aspera for Desktop            |
| [`node`](#agent-node-api)          | remote   | Aspera Transfer Node          |
| [`httpgw`](#agent-http-gateway)    | remote   | Aspera HTTP Gateway           |

The list of agents and their short identifier can be displayed with:

```shell
ascli config agents list
```

To display the configurable parameters of a specific agent (with required fields, default values, enumerated values):

```shell
ascli config agents parameters <agent name>
```

For example:

```shell
ascli config agents parameters direct
ascli config agents parameters node
```

To display the description of an agent:

```shell
ascli config agents show <agent name>
```

> [!NOTE]
> All transfer operations are seen from the point of view of the agent.
> For example, an agent executing an **upload**, or **package send** operation will effectively push files to the related server from the system where the agent runs.

All above agents (including `direct`) receive transfer parameters as a [**transfer-spec**](#transfer-specification).
Parameters in transfer-spec can be modified with option `ts`.

**Specific** options for agents are provided with option `transfer` (as a `Hash`, optionally with an `agent` key).

> [!NOTE]
> Parameters in `transfer` are specific for each agent type and are described in the agents respective sections.

#### Dry run of a transfer

With option `dry_run` (`--dry-run=yes`), a transfer command does not start the transfer: its result is the final transfer spec, as it would be given to the agent (with option `ts` and file list applied), with secrets hidden (unless `--out.secrets=yes`).
Nothing is transferred.

```shell
ascli server download /aspera-test-dir-large/100MB --dry-run=yes
```

Commands that change something before the transfer are refused with option `dry_run`, before any change: `aoc packages send` and `faspex5 packages send` (the package is created first), `sync` commands, and preview generation of `preview`.

#### Asynchronous Transfer Mode

Adding `asynchronous: true` to the `transfer` option makes `ascli` return immediately after
submitting the transfer, without waiting for completion.

The returned `job_id` can be used at any time to check progress:

```shell
# Start a download and return immediately
ascli server download /remote/big-file.bin --to-folder=/tmp \
  '--transfer=@json:{"agent":"desktop","asynchronous":true}'

# Poll status later
ascli config agents jobs status <job_id>

# List all pending/completed async transfers (status of jobs not ended is queried)
ascli config agents jobs list

# Remove completed/failed entries
ascli config agents jobs cleanup

# Remove the entry of a job, whatever its status (the transfer is not cancelled)
ascli config agents jobs delete <job_id>
```

> [!NOTE]
> `config transfer` (`list`, `status`, `cleanup`, `delete`) is deprecated after 4.28.0: use `config agents jobs`. It still works, with a warning.

All transfer agents support asynchronous mode:

| Agent       | Status source                                                                 | Persisted across restart |
| ----------- | ----------------------------------------------------------------------------- | ------------------------ |
| `desktop`   | JSON-RPC `get_transfer` (auto-discovered URL)                                 | Yes |
| `node`      | REST `ops/transfers/{id}`                                                     | Yes |
| `connect`   | REST `transfers/info/{id}` (auto-discovered URL)                              | Yes |
| `transferd` | gRPC `QueryTransfer` (daemon left running, see below)                         | Yes |
| `direct`    | In-process thread state (re-queryable while process lives, e.g. MCP mode)    | No: last saved status after restart |
| `httpgw`    | In-process thread state (re-queryable while process lives, e.g. MCP mode)    | No: last saved status after restart |

For `direct` and `httpgw`, the transfer runs as a Ruby thread inside the `ascli` process.
The `job_id` is persisted on disk but the live thread state is only available as long as the same process is running.
If the process is restarted, `config agents jobs status` shows the last saved status of those jobs, with a `note`.

With agent `transferd`, the transfer runs in the daemon: an asynchronous transfer needs a daemon that stays after `ascli` exits, with parameter `stop` set to `false`, a fixed port in `url`, and parameter `api_key` (see [Agent: Transfer Daemon](#agent-transfer-daemon)).
With the default (`stop` is `true`), the daemon started by `ascli` stops when `ascli` exits: the transfer stops, and its status can no longer be queried.
The first command starts the daemon, the next ones use it.
For example, with a preset:

```shell
ascli config preset set daemon @json:'{"agent":"transferd","url":"127.0.0.1:55002","stop":false,"asynchronous":true,"api_key":"<API_KEY>"}'
ascli server download /aspera-test-dir-large/1GB --transfer=@preset:daemon
ascli config agents jobs list --transfer=@preset:daemon
ascli transferd stop --transfer=@preset:daemon
```

The last command stops the daemon, once its transfers are ended.

Parameters of the agent are persisted, except secrets (e.g. `password` of agent `node`, `api_key` of agent `transferd`): `config agents jobs status` and `list` take them from the current `transfer` option, if it is for the same agent (e.g. same option on command line, or in a preset).

`config agents jobs status` and `list` query the agent for the status of the jobs not ended (not `completed`, `failed` or `cancelled`), and save it.
`list` queries the agents of 10 jobs at a time: an agent that does not answer costs its call timeout (e.g. parameter `timeout` of agent `transferd`) once for 10 jobs.
When the agent gives no status (e.g. agent not reachable, missing secret), the last saved status is kept: `status` shows it with the `error`, and `list` shows it with a warning.
A job whose agent is gone (e.g. the daemon of `transferd` was stopped) keeps its last saved status (e.g. `running`) and is never ended: `cleanup` does not remove it, use `config agents jobs delete <job_id>`.

> [!NOTE]
> **`asynchronous` and MCP** - When `ascli` is used as an MCP server, an AI assistant calling
> a transfer command may time out or cancel the request and retry, causing duplicate transfers.
> Using `asynchronous: true` eliminates this risk: the transfer is submitted immediately,
> the `job_id` is returned, and the AI can poll
> `config agents jobs status <job_id>` to track progress without any risk of duplication.
> This works with all agents, including `direct` and `httpgw`.

#### Agent: Direct

The `direct` agent directly executes a local `ascp` in `ascli`.
This is the default agent for `ascli` (option `--transfer=direct`).
`ascli` will locally search installed Aspera products, including SDK, and use `ascp` from that component.
See [FASP](#fasp-configuration).

##### Agent: Direct: `transfer`

The `transfer` option accepts the following optional parameters to control multi-session, Web Socket Session, Resume policy and add any argument to `ascp`:

| Field | Type | Description |
| -------------------- | ------------- | -------------------------------------------------------------------------------- |
| `ascp_args` | `Array[String]` | List of native `ascp` command-line arguments.<br/>Default: `[]`. |
| `client_ssh_key` | `Enum[String]` | SSH key type to use for token-based transfers.<br/>Allowed values: `rsa`, `dsa_rsa`.<br/>Default: `rsa`. |
| `file_list` | `Bool` | If `true`, source paths are written to a temp file passed to `ascp` via `--file-list` or `--file-pair-list`.<br/>If `false`, source paths are placed directly on the `ascp` command line.<br/>Default: `true`. |
| `monitor` | `Bool` | Enable use of the `ascp` management port for transfer monitoring.<br/>Default: `true`. |
| `multi_incr_udp` | `Bool` | Multi session - Increment UDP port for each session.<br/>If `true`, each session uses a different UDP port starting at `fasp_port` (default: 33001).<br/>If `false`, all sessions use the same `fasp_port` (or `ascp` default).<br/>Default: `true` on Windows, `false` on other platforms. |
| `quiet` | `Bool` | Suppress the `ascp` progress bar display.<br/>If `false`, the progress bar of option `progress_bar` is not displayed, unless that option is set.<br/>Default: `true`. |
| `resume` | `Hash` | Configuration for automatic transfer resume on interruption. |
| `resume.iter_max` | `Integer` | Maximum number of retry attempts on error.<br/>Default: `7`. |
| `resume.sleep_factor` | `Integer` | Multiplier applied to sleep duration between consecutive retry attempts.<br/>Default: `2`. |
| `resume.sleep_initial` | `Integer` | Initial sleep duration (in seconds) before first retry.<br/>Default: `2`. |
| `resume.sleep_max` | `Integer` | Maximum sleep duration (in seconds) between retry attempts.<br/>Default: `60`. |
| `spawn_delay_sec` | `Number` | Multi session - Delay (in seconds) between starting each `ascp` session.<br/>Default: `2`. |
| `spawn_timeout_sec` | `Number` | Multi session - Maximum time (in seconds) to verify that `ascp` is running.<br/>Default: `2`. |
| `trusted_certs` | `Array[String]` | List of trusted certificate repositories. |
| `wss` | `Bool` | Enable Web Socket Session when available.<br/>Default: `true`. |

Resume is enabled by default (parameter `resume`, default values in the table above).
When `ascp` fails with a retry-able error (for example, connection lost or timeout, see below), the agent starts it again, up to `iter_max` times after the first attempt.
Files already transferred are not sent again, and partial files are resumed (transfer spec parameter `resume_policy`).
Other errors end the transfer without retry: for example, wrong password, or source file not found (such as a broken symbolic link).

Sleep between iterations is given by the following formula where `iter_index` is the current iteration index, starting at 0:

```text
min( sleep_max, sleep_initial * sleep_factor ^ iter_index )
```

With the default values, the waits are 2, 4, 8, 16, 32, 60 and 60 seconds: about 3 minutes in total.
To disable resume, set `iter_max` to `0`:

```shell
--transfer.resume.iter_max=0
```

By default, the progress bar of `ascli` is displayed (see [Transfer progress bar](#transfer-progress-bar)): it aggregates all sessions of a multi-session transfer.

To display the native progress bar of `ascp` instead, set parameter `quiet` to `false`:

```shell
--transfer.quiet=false
```

In that case, the progress bar of `ascli` is not displayed, unless option `progress_bar` is set.
For multi-session transfers, each `ascp` process displays its own progress bar.

To skip usage of management port (which disables the progress bar of `ascli`), set option `monitor` to `false`.

By default, Ruby's root CA store is used to validate any HTTPS endpoint used by `ascp` (for example, WSS).
To use a custom certificate store, use the `trusted_certs` option of direct agent's option `transfer`.
To use `ascp`'s default, use option:

```shell
--transfer.trusted_certs=@none:
```

Some transfer errors are considered **retry-able** (for example, timeout) and others are not (for example, wrong password).
The list of known protocol errors and retry level can be listed:

```shell
ascli config ascp errors
```

Error codes of sessions (`errcode` in `ascp` logs) are a different numbering, listed with their category and the corresponding error above:

```shell
ascli config ascp errors session
```

Examples:

```shell
ascli ... --transfer.wss=true --transfer.resume.iter_max=20
ascli ... --transfer.spawn_delay_sec=2.5 --transfer.multi_incr_udp=false
```

Parameter `ascp_args` can also be used to activate logging using option `-L` of `ascp`.
For example, to activate debug level 2 for `ascp` (`DD`), and display those logs on the terminal (`-`):

```shell
--transfer=@json:'{"ascp_args":["-DDL-"]}'
```

This is useful to debug if a transfer fails.

To store `ascp` logs in file `aspera-scp-transfer.log` in a folder, use `--transfer=@json:'{"ascp_args":["-L","/path/to/folder"]}'`.

To analyze `ascp` log files (`ascp` 4.0 and later), give log files, or folders with log files, to `config ascp logs`:

```shell
ascli config ascp logs summary /path/to/folder
ascli config ascp logs sessions /path/to/folder/aspera-scp-transfer.log
```

| Command             | Result                                                          |
|---------------------|-----------------------------------------------------------------|
| `summary`           | Statistics of sessions, errors by category, maximum throughput, findings. |
| `health`            | Health check for monitoring in Nagios format (failed sessions and low efficiency over last N minutes). |
| `sessions`          | One row per session, with diagnostics.                          |
| `diagnostics`       | One row per diagnostic of a session: `id`, `severity` (`error`, `warning`, `info`), `message` and `recommendation` (action to take, when the diagnostic has one). |
| `multi_sessions`    | Multi-session transfers: sessions grouped by transfer, with aggregate rate. |
| `snapshots`         | Aggregate rates per period.                                     |
| `snapshot_sessions` | Rates of each session per period.                               |
| `peers`             | Sessions and errors by peer address.                            |
| `transfers`         | Transferred files.                                              |
| `licenses`          | Licenses of local and peer systems.                             |
| `overdrives`        | Sessions with loss due to overdriving of network or storage.    |
| `records`           | Log lines parsed into records: `samples`, `sessions` or `transfers` (see below). |
| `fields`            | Description of the fields of records: `samples`, `sessions` or `transfers`. |
| `find`              | `ascp` log files of this system (no argument): `path`, `size`, `modified`, `source`, most recent first. |

Command `find` lists the local files that contain `ascp` log lines, in the log folders of the installed products (including `<logging><directory>` of their `aspera.conf`), of `ascp` found in `PATH`, of IBM Aspera for Desktop, and in the default locations of `ascp` (below). Give the paths it lists to the other commands:

```shell
ascli config ascp logs find --fields=path
ascli config ascp logs sessions ~/Library/Logs/Aspera
```

`ascp` writes its log in the folder of option `-L`, else in `<logging><directory>` of `aspera.conf`, else in a location that depends on the OS:

| OS            | Default location of the `ascp` log |
|---------------|------------------------------------|
| Linux, Unix   | syslog, facility `local2`: `/var/log/messages` or `/var/log/syslog` by default, `/var/log/aspera.log` if syslog is configured to separate the Aspera logs. |
| macOS         | `~/Library/Logs/Aspera` (`/Library/Logs/Aspera` for `root`). |
| Windows       | `var\log` of the product if this folder exists, else the folder of `ascp`. |

For the `ascp` used by `ascli`, `ascli config ascp info --fields=log` gives this location (a folder, or `syslog`).

In a folder, the file is `aspera-scp-transfer.<n>.log` (rotated, `n` from `0` to `log_count` of `aspera.conf`), and `aspera-scp-transfer.log` is a hard link to the current one. `ascp` 4 (`ascp4`) writes `ascp4.<n>.log`.

| Application            | Location of the `ascp` log |
|------------------------|----------------------------|
| `ascli`, agent `direct` or `transferd` | No `-L`: default location above (e.g. on Linux in syslog). With agent `direct`, `-L` can be set with `ascp_args` (see above). |
| IBM Aspera Connect     | `-L` set to its log folder (e.g. `~/Library/Logs/Aspera_Connect`). |
| IBM Aspera for Desktop | Log folder of the application, also used for its own logs and those of `transferd`: `~/Library/Logs/com.ibm.software.aspera.desktop` on macOS, `%APPDATA%\com.ibm.software.aspera.desktop\logs` on Windows, `~/.config/com.ibm.software.aspera.desktop/logs` on Linux. |
| IBM Aspera Transfer Daemon | `-L` set to `fasp_runtime.log.dir` of its configuration (or `localLog` of the transfer), else the default location above. |
| Server side of a transfer | On the server, configured by its `aspera.conf`, or by option `-R` of the client: see [`server logs`](#analyze-ascp-logs-of-the-server). |

On Linux, the syslog files are often readable only by `root`, and a container may have no syslog daemon (the log of `ascp` is then lost): use `-L`, or read the system journal, e.g. `journalctl -t ascp | ascli config ascp logs summary -`.
For the other logs of Aspera products, see the IBM support page [Where are IBM Aspera logs located](https://www.ibm.com/support/pages/where-are-ibm-aspera-desktop-client-or-ibm-aspera-server-logs-located).

Log files compressed with gzip (e.g. rotations `aspera.log-20261101.gz`, `aspera-scp-transfer.1.log.gz`) are read directly, in a folder or given as argument; gzip is detected from the first bytes of the file, not from its name. Argument `-` reads the logs from the standard input, plain or compressed with gzip:

```shell
ascli config ascp logs summary /var/log/aspera.log-20261101.gz
zcat /var/log/aspera.log-2026*.gz | ascli config ascp logs summary -
```

To analyze the logs of an HSTS read over SSH, instead of files of the local machine, use command `logs` of the plugin [`server`](#analyze-ascp-logs-of-the-server).

A file must contain `ascp` log lines (`FASP` messages, or lines of process `ascp` in syslog): in a folder, other files are ignored; a file given as argument that is not an `ascp` log is refused.

When logs of both sides of a session are analyzed (client and server), each session includes the status, error and diagnostics of the other side (`peer_side`, `peer_diagnostics`).

For example, to list only errors:

```shell
ascli config ascp logs diagnostics /path/to/folder --select=@json:'{"severity":"error"}'
```

Besides the default columns, `sessions` rows have context columns to filter sessions (show them with `--fields=ALL`, or select with `--fields=session,product_name,transport,authentication`, or filter with `--select`/`--query`); a column is absent when the log does not give it:

| Column           | Value                                                                                                              |
|------------------|--------------------------------------------------------------------------------------------------------------------|
| `product_name`   | Product that wrote the log, from the line `<product> version <version>` (e.g. `Aspera High-Speed Transfer Server`, `Aspera Transfer SDK`, `Aspera Connect`), without `IBM`. |
| `transport`      | `ssh` if `Session Start` has `tcp_port`, `wss` if it has `wss_port`.                                                |
| `authentication` | `token` if `ascp` logs that `ASPERA_AUTH_TOKEN` is set, else `node` if it logs the storage of a node access key. Never the token, the access key or the storage root. |
| `proxy`          | Address of the proxy (`proxy_ip` of `Session Params`), absent if there is none.                                     |
| `fips`           | `true` or `false` (`fips_enabled` of `Session Params`).                                                             |

Diagnostics of a session include: category of error (e.g. `udp_setup`, `storage`, `authentication`) with a hint, retry of a failed session, parameters set by the server (cipher, resume policy, virtual link), efficiency and loss of control messages, decline of the rate during the transfer (`rate_decline`: second half of the samples below 70% of the first half, not evaluated if the peer changes the rate, if another transfer session starts meanwhile, or if the session failed), and for a sender, which limit of the receiver (network, disk, virtual link) or reading from storage limits the rate. Other diagnostics: no packet received for some seconds, by the receiver (`reception_interruption`) or by the sender, which gets no feedback of the receiver (`feedback_interruption`); overflow of the retransmission timer (`rex_timer_overflow`: the retransmission RTT is very large); maximum rate of the license of `ascp` below the target rate (`license_rate_limit`); license that expires within `license_expiry_days` (default `30`) of the start of the session, or has expired (`license_expiry`); and many small files transferred (`small_files`): at least `small_files_min_count` (default 100) files with a mean size below `small_files_max_mean` (default 1 MB); path MTU measured by `ascp` below `small_mtu_max` (default 1400, `ascp` measures 1492, 1006, 508 or 296), which suggests a VPN or a tunnel (`small_mtu`). Two configuration messages, which have no effect on the transfer, are not diagnostics but only appear in `findings` of `summary`: OpenSSL modules folder not found (`ossl-modules not found`), and a schedule of virtual link capacity that could not be registered (`unable to submit change event`).

The `recommendation` of a diagnostic is only in the list `diagnostics` (not in `sessions`, where `diagnostics` is a list of messages, and not in `summary`): it tells what to check or change, with the `ascp` options and `aspera.conf` parameters concerned (e.g. UDP port and firewalls, target and minimum rate, storage write, SSH). Diagnostics without action (e.g. information, or cancelled by the user) have no `recommendation`; the diagnostic of the category of a failed session gives its hint in `message`.

Option `ascp_logs` (dot-notation) sets `period` (snapshot period in minutes, default `1`), `zero_bytes` (include sessions without transferred bytes), `mtu` (when not found in logs), `resolve` (host names of peers), `timezone`, `health_minutes` (window in minutes for health check command, default `60`), `remote_max_size` (maximum total size in bytes of the log files read from a server with [`server logs`](#analyze-ascp-logs-of-the-server), default `268435456`), and `thresholds` (diagnostic thresholds, including `rate_decline_ratio`, `rate_decline_min_samples`, `rate_decline_delay`, `rate_decline_end_fraction`, `license_expiry_days`, `small_files_min_count`, `small_files_max_mean` and `small_mtu_max`), e.g. `--ascp-logs.period=5` or `--ascp-logs.thresholds.efficiency=95`.

Times of log lines are read in the time zone of the analyst, and displayed in it. To read the log of another system without shifting it, set the time zone of the log with `timezone`: `UTC` or an offset `+HH:MM`, e.g. `--ascp-logs.timezone=+02:00`. Syslog lines (`Oct 25 00:02:20`) have no year: it is deduced from the modification date of the log file (the current date for the standard input), the log being before this date. So a log from December to January, analyzed in March, has its December lines in the previous year. Keep the modification date of the file when copying it (e.g. `cp -p`, `scp -p`).

Command `records` gives the log lines parsed into records, with the field names of the log lines, to filter them with `--out.query` (JMESPath):

| Record      | Log lines                                                                                       |
|-------------|-------------------------------------------------------------------------------------------------|
| `samples`   | `Receiver bl` or `Sender bl` line, with the `DS Qs` line that follows it in field `DS`.          |
| `sessions`  | `Session Start`, `Session Params`, `Session Stop` and `Session Statistics` lines of a session, and lines of the process about it (see below). |
| `transfers` | `Transfer Start` and `Transfer Stop` lines of a file.                                           |

A group of a log line becomes an object: for example, `rate t/m/c/n/vl/vr/r=...` becomes `rate.t`, `rate.m`, `rate.c`, etc.
Values are numbers when the log value is a number: rates in bps, durations in ms, s or µs, and percentages without `%`.
`Session Stop` and `Transfer Stop` have the fields of `Session Start` and `Transfer Start`, with their final values.
When several log files are read, field `log_file` gives the log file of each record.
Field `cookie` of `Session Params` is never output.

A session record also has the fields of these lines of the process (`ascp`), when the log has them:

| Field                                                          | Log line                                                                                              |
|----------------------------------------------------------------|-------------------------------------------------------------------------------------------------------|
| `fasp_version`, `license_max_rate`, `license_expires`          | `Initializing FASP version <version>, license expires on <date>, max rate=<N> Mbps, ...`: `license_max_rate` (bps) and `license_expires` are absent if the license is unlimited or has no expiry date. `account no.` and `license no.` are never output. |
| `pMTU`, `start_brtt`                                           | `Measured pMTU: <N> Bytes, start_brtt: <N> ms`.                                                        |
| `datagram_size`, `block_size`, `path_mtu`                      | `datagram size <N>B, block size <N>B, path MTU <N>B` (no `path_mtu` in old versions).                  |
| `peer_rate_params`                                             | List of `Peer requested rate params adopted` lines, in the order of the log: `time`, `target_rate`, `min_rate` and `transfer_policy` of each change. |

For example, samples where the calculated rate is lower than the target rate, and sessions with loss of control messages from the receiver:

```shell
ascli config ascp logs records samples /path/to/aspera-scp-transfer.log --out.query='[?rate.c < rate.t].{time: time, session: uuid, calculated: rate.c, network: rate.n, lost: bl2.l}'
ascli config ascp logs records sessions /path/to/folder --out.query='[?rcvr_ctl.lost_pct > `1`]'
```

Command `fields` gives the type and description (with unit) of each field of a kind of record (`samples`, `sessions` or `transfers`), with its path as used in `--out.query` (e.g. `rate.c`):

```shell
ascli config ascp logs fields samples
ascli config ascp logs fields sessions
ascli config ascp logs fields transfers
```

> [!NOTE]
> When transfer agent [`direct`](#agent-direct) is used, the list of files to transfer is provided to `ascp` using either `--file-list` or `--file-pair-list` and a temp file list, unless `--file-list` or `--file-pair-list` is already provided via `transfer` parameter `ascp_args`.
> To place source paths directly on the `ascp` command line instead of using a temp file, set `file_list` to `false` in `transfer`: `--transfer.file_list=false`.

In addition to standard methods described in section [File List](#list-of-files-for-transfers), it is also possible to specify the list of files using `transfer` parameter `ascp_args`:

```shell
--sources=@ts --transfer=@json:'{"ascp_args":["--file-list","myfilelist"]}'
```

> [!NOTE]
> File lists are shown here; similar options exist for file pair lists.

> [!NOTE]
> This method avoids the creation of a copy of the file list: if the standard options `--sources=@lines:@file:... --src-type=...` are used, then the file list is read and parsed, and a new file list is created in a temporary folder.

> [!NOTE]
> This method has limitations: it applies **only** to the [`direct`](#agent-direct) transfer agent (that is, local `ascp`) and not to Aspera on Cloud.

##### Agent: Direct: Management messages

By default, `ascli` gets notifications from `ascp` on its management port.
This can be disabled with parameter: `monitor=false` of `transfer`.

It is also possible to send messages to `ascp` using this management port.
A typical use is to change the target rate of a running transfer.

The communication is done through a JSON file that shall be created in `ascli`'s config folder as displayed with:

```shell
ascli config folder
```

The name of the file shall be: `send_<PID>`, where `<PID>` is the process ID of the running `ascli`.

If there is only one `ascli` running, one can get the PID like this:

```shell
ps -axo pid,command|grep ascli|grep -v grep|cut -f1 -d' '
```

Example to change the target rate:

```shell
echo '{"type":"RATE","rate":300000}' > ~/.aspera/ascli/send_67470
```

When `ascli` detects this file, it uses it during a transfer and then deletes it.
The file must be owned by the user that runs `ascli` (or `root`), and not be writable by any user: else it is ignored, with a warning (not checked on Windows).

> [!NOTE]
> The JSON's keys use **snake case**, that is, lower case with `_` as word separator.
> The list of message `type` values can be found in `aspera/ascp/management.rb`: `OPERATIONS`.
> The list of parameters is `PARAMETERS` (native names are capitalized, keys in the JSON file are in snake case).

##### Agent: Direct: `aspera.conf`: Virtual Links

This agent supports a local configuration file, `aspera.conf`, where Virtual links can be configured.

On a server (HSTS), the following commands can be used to set a global virtual link:

```shell
asconfigurator -x 'set_trunk_data;id,1;trunk_name,in;trunk_capacity,100000;trunk_on,true'
asconfigurator -x 'set_trunk_data;id,2;trunk_name,out;trunk_capacity,100000;trunk_on,true'
asconfigurator -x 'set_node_data;transfer_in_bandwidth_aggregate_trunk_id,1'
asconfigurator -x 'set_node_data;transfer_out_bandwidth_aggregate_trunk_id,2'
```

This command is not available on clients: instead, edit the file `aspera.conf` (its location is shown by `ascli config ascp info --fields=aspera_conf`) and modify the sections `default` and `trunks` like this for a global 100 Mbps virtual link (capacity is in kbps):

```xml
<?xml version='1.0' encoding='UTF-8'?>
<CONF version="2">
    <default>
        <transfer>
            <in>
                <bandwidth>
                    <aggregate>
                        <trunk_id>1</trunk_id>
                    </aggregate>
                </bandwidth>
            </in>
            <out>
                <bandwidth>
                    <aggregate>
                        <trunk_id>2</trunk_id>
                    </aggregate>
                </bandwidth>
            </out>
        </transfer>
    </default>
    <trunks>
        <trunk>
            <id>1</id>
            <name>in</name>
            <on>true</on>
            <capacity>
                <schedule format="ranges">100000</schedule>
            </capacity>
        </trunk>
        <trunk>
            <id>2</id>
            <name>out</name>
            <capacity>
                <schedule format="ranges">100000</schedule>
            </capacity>
            <on>true</on>
        </trunk>
    </trunks>
</CONF>
```

It is also possible to set a schedule with different time and days, for example for the value of `schedule`:

```text
start=08 end=19 days=mon,tue,wed,thu capacity=900000;1000000
```

##### Agent: Direct: `aspera.conf`: File name with special characters

By default, `ascp` replaces file system disallowed characters in transferred file names with `_`.
On Windows, it concerns: `* : | < > " ' ?`.

Replacing illegal characters in transferred file names is a built-in feature of Aspera transfers.
This behavior can be customized with the `aspera.conf` configuration file.
For example, to replace illegal character `|` with an underscore `_`:

1. First, locate the configuration file with:

```shell
ascli config ascp info --fields=aspera_conf
```

Typically, it is located at `$HOME/.aspera/sdk/aspera.conf`

1. Edit this file, and add the following line inside the XML section `CONF.default.file_system`:

```xml
        <replace_illegal_chars>_|</replace_illegal_chars>
```

The result should look like this:

```xml
<?xml version='1.0' encoding='UTF-8'?>
<CONF version="2">
<default>
    <file_system>
        <resume_suffix>.aspera-ckpt</resume_suffix>
        <partial_file_suffix>.partial</partial_file_suffix>
        <replace_illegal_chars>_|</replace_illegal_chars>
    </file_system>
</default>
</CONF>
```

According to the [documentation](https://www.ibm.com/docs/en/ahts/4.4.x?topic=reference-user-group-default-configurations), the parameter works as follows:

- The first character in the value is the replacement character.
- All other characters listed after it are the **illegal** ones to be replaced.

So in this example: `|` will be replaced with `_`.

If the mounted target file system is **Windows** but `ascli` runs on Linux, there are several additional illegal characters to handle.
In that case, set the parameter as shown below. XML special characters such as `<`, `>`, `"` and `'` must be escaped properly:

```xml
<replace_illegal_chars>_*:|&lt;&gt;&quot;&apos;?</replace_illegal_chars>
```

In this example:

- `_` is the replacement character.
- The list of characters that will be replaced is: `*:|<>"'?`

So, for example:

- `report|final?.txt` becomes `report_final_.txt`
- `data*backup"2025".csv` becomes `data_backup_2025_.csv`

#### Agent: Connect Client

> **Note:** IBM Aspera Connect will be deprecated in 2027.
> Use [IBM Aspera for Desktop](#agent-desktop-client) instead: `--transfer=desktop`.
> `ascli` displays a warning when the `connect` agent is used.

By specifying option: `--transfer=connect`, `ascli` will start transfers using the locally installed **IBM Aspera Connect Client**.

Parameters provided in option `transfer` are:

| Field | Type | Description |
| ------------ | ------------- | -------------------------------------------------------------------------------- |
| `remote_hosts` | `Array[String]` | Sets transfer spec parameter `remote_hosts`: addresses of the servers on which Connect starts the sessions of a multi-session transfer, in turn, instead of `remote_host`. Without `multi_session` in the transfer spec: one session per server. |

#### Agent: Desktop Client

By specifying option: `--transfer=desktop`, `ascli` will start transfers using the locally installed **IBM Aspera Desktop Client**.
There are no specific parameters for option `transfer`.

#### Agent: Node API

By specifying option: `--transfer=node`, `ascli` starts transfers in an Aspera Transfer Server using the Node API, either on a local or remote node.
This is especially useful for direct node-to-node transfers.

Parameters provided in option `transfer` are:

| Field | Type | Description |
| -------- | ------ | ------------------------------------------------------------- |
| `password` | `String` | Password, secret, or bearer token.<br/>Required. |
| `root_id` | `String` | Root file ID. Mandatory only when `password` is a bearer token. |
| `url` | `String` | URL of the Node API.<br/>Required. |
| `username` | `String` | Node API user or access key.<br/>Required. |

Like any other option, `transfer` can get its value from a pre-configured [Option Preset](#option-preset):

```shell
--transfer=@preset:<PRESET_NAME> --transfer.agent=node
```

It can also directly use the [Extended Value](#extended-value-syntax) syntax:

```shell
--transfer=@json:'{"agent":"node","url":"https://...","username":"<USERNAME>","password":"<PASSWORD>"}'
```

If `transfer` is not specified and a default node has been configured (name in `node` for section `default`) then this node is used by default.

If the `password` value begins with `Bearer` then the `username` is expected to be an access key and the parameter `root_id` is mandatory and specifies the file ID of the top folder to use on the node using this access key.
It can be either the access key's root file ID, or any authorized file ID underneath it.

#### Agent: HTTP Gateway

The Aspera HTTP Gateway is a service that allows sending and receiving files using HTTPS.

By specifying option: `--transfer=httpgw`, `ascli` will start transfers using the Aspera HTTP Gateway.

Parameters provided in option `transfer` are:

| Field | Type | Description |
| ----------------- | ------------ | -------------------------------------------------------------------------------- |
| `api_version` | `Enum[String]` | Force use of a specific API version.<br/>Allowed values: `v1`, `v2`.<br/>Default: `v2`. |
| `download_name` | `String` | Sets transfer spec parameter `download_name`: name of the downloaded `.zip` file, without extension. Not set: name of the first file, followed by the number of files if several. |
| `synchronous` | `Bool` | Wait for acknowledgment after each message.<br/>Default: `false`. |
| `upload_chunk_size` | `Integer` | Size in bytes of each upload chunk.<br/>Default: `64000`. |
| `url` | `String` | URL of the HTTP Gateway.<br/>Required. |
| `zip_required` | `Bool` | Sets transfer spec parameter `zip_required` of a download: `true`: the files are downloaded in a `.zip` file, even a single file. Not set: a `.zip` file for a folder or several files. |

Example:

```shell
ascli faspex5 packages receive 323 --transfer=httpgw --transfer.url=https://asperagw.example.com:9443/aspera/http-gwy
```

> [!NOTE]
> The gateway only supports transfers authorized with a token.
>
> For an upload, the gateway identifies a file by its name: two files with the same name (e.g. `a/file.txt` and `b/file.txt`) are refused.
> The files of a folder are named from this folder: `<FOLDER>/<FILE>`.

If the application, for example, AoC or Faspex 5, is configured to use the HTTP Gateway, then `ascli` will automatically use the gateway URL if `--transfer=httpgw` is specified, so `transfer` URL becomes optional.

#### Agent: Transfer Daemon

Another possibility is to use the Transfer Daemon (`transferd`).
Set option `transfer` to `transferd`.

Options for `transfer` are:

| Field | Type | Description |
| -------------------- | ------------- | -------------------------------------------------------------------------------- |
| `api_key` | `String` | API key of the daemon, sent in the metadata `api_key` of each call. For an existing daemon: required if it has `authentication` enabled in its configuration. For a daemon started by `ascli`: it is given `authentication` with this key, else with a random key if `stop` is `true`, else without authentication (warning): set it so that a daemon left running can be used only by the executions that know it. |
| `ascp_args` | `Array[String]` | List of native `ascp` command-line options, sent in transfer spec parameter `extra_opts`. One option per element, with its value attached: e.g. `-l100m`, `--policy=fair`, not `-l` then `100m`. An option is given once: `transferd` keeps one value per option, and gives them in any order, before the options of the transfer spec.<br/>Default: `[]`. |
| `ca_file` | `String` | Path to the certificate authority file (PEM) that signed the certificate of an existing daemon (`start` is `false`) that has `tls` enabled in its configuration. A self-signed certificate is its own authority. |
| `report_skipped_files` | `Bool` | Sets transfer spec parameter `report_skipped_files`: the daemon reports the files that `ascp` skips (management option `-Ms`). Not set: as in the transfer spec, else not reported. |
| `start` | `Bool` | Start a new daemon instance.<br/>Default: `true`. |
| `stop` | `Bool` | Stop the daemon when `ascli` exits.<br/>Default: `true`. |
| `timeout` | `Number` | Seconds to wait for the answer of an existing daemon, to the connection, then to the start of the transfer. Not the duration of the transfer. After a timeout at the start, the daemon may have started the transfer. Not set: no limit. |
| `url` | `String` | Address and port listened by the daemon (e.g. `:55002`). If port is `0`, the daemon listens on a random available port. If no address is given, `127.0.0.1` is used.<br/>Default: `:0`. |

> [!NOTE]
> If port zero is specified in the URL, then the daemon will listen on a random available port.
> `ascli` reads that port in the file that `transferd` (version 1.1.7 and later) writes in a folder of its own, next to its configuration file, else in its log.
> If no address is specified, then `127.0.0.1` is used.

A daemon started by `ascli` requires an API key, so that other users of the host cannot use it: the one of parameter `api_key`, else a random one.
A daemon left running (`stop` is `false`) never gets a random key, as the next executions could not know it: set parameter `api_key` (for all executions), else it has no authentication (a warning tells it).

The configuration file of a daemon started by `ascli` is readable only by the user.
Its files (configuration and logs `.out` and `.err`) are:

- For a daemon stopped on exit (`stop` is `true`): in the temporary folder, deleted when `ascli` stops the daemon, unless option `--temp.clean=no`.
  If the daemon does not start, then its logs are kept: the error gives them.
- For a daemon left running (`stop` is `false`): in folder `transferd/<ADDRESS>-<PORT>` of the configuration folder, with the PID of the daemon (file `transferd.pid`).
  Command `ascli transferd stop` stops it and deletes these files (see [Plugin: `transferd`](#plugin-transferd-transfer-daemon)).

For example, to use an external, already running `transferd`, use option:

```shell
--transfer=@json:'{"agent":"transferd","url":":55002","start":false,"stop":false}'
```

The gem `grpc` is not part of default dependencies, as it requires compilation of a native part.
So, to use the Transfer Daemon you should install this gem:

```shell
gem install grpc
```

If the execution complains about incompatible libraries, then force recompilation of the native part:

```shell
gem uninstall grpc

gem install grpc --platform ruby
```

On Windows the compilation may fail for various reasons (3.1.1):

<!-- spellchecker: disable -->

- `cannot find -lx64-ucrt-ruby310`

   &rarr; copy the file `[Ruby main dir]\lib\libx64-ucrt-ruby310.dll.a` to (remove the `dll` extension) `[Ruby main dir]\lib\libx64-ucrt-ruby310.a`
  
- `conflicting types for 'gettimeofday'`

  &rarr; edit the file `[Ruby main dir]/include/ruby-[version]/ruby/win32.h` and change the signature of `gettimeofday` to `gettimeofday(struct timeval *, void *)`, that is, change `struct timezone` to `void`

<!-- spellchecker: enable -->

#### Transfer Daemon as a system service

The Transfer Daemon (`transferd`) can run permanently as a `systemd` service, for applications that use an existing daemon (see [Agent: Transfer Daemon](#agent-transfer-daemon), `start` set to `false`).
`ascli` installs the SDK, writes the configuration file of the daemon (`/etc/transferd/transferd.json`) and the `systemd` unit, then enables and starts the service.

Commands are in `transferd service` (plugin [`transferd`](#plugin-transferd-transfer-daemon)):

| Command     | Action |
|-------------|--------|
| `spec`      | Show the schema of the configuration file of the daemon (`transferd.json`). Works on any system. |
| `install`   | Install the SDK if it is missing, then do `configure`. |
| `configure` | Merge the given configuration into the existing file, validate it, write the file and the unit, reload `systemd`, enable and restart the service, and wait until the daemon listens. |
| `status`    | Show the version, the state of the service, the endpoint and whether it listens. The API key is never shown. |
| `uninstall` | Stop and remove the service. With `purge` set to `true` in `service`, also remove the configuration file and the log folder. |
| `use`       | Switch to an installed version of the SDK and restart the service (see below). |
| `versions`  | List the installed versions of the SDK (see below). |

Except `spec` and `versions`, commands take the optional **last** positional argument `CONFIG`: a `Hash` ([Extended Value](#extended-value-syntax)) with two optional sections:

- `service`: how the service is installed.
- `config`: content of `transferd.json`.

```json
{
  "service": {
    "user": "asperadaemon"
  },
  "config": {
    "address": "127.0.0.1",
    "port": 55002,
    "log_directory": "/var/log/aspera-transferd",
    "workers": {"max_concurrent": 10},
    "authentication": {"enabled": true}
  }
}
```

Parameters of section `service`:

| Field | Type | Description |
| ----------- | ------------- | -------------------------------------------------------------------------------- |
| `after` | `Array[String]` | Units that shall be started before the daemon (`After=` in the unit).<br/>Default: `["network.target"]`. |
| `environment` | `Hash` | Environment variables set in the unit. None is set unless given here. `TRANSFERD_ADDRESS`, `TRANSFERD_PORT`, `TRANSFERD_MGMT_PORT` and `TRANSFERD_MGMT_ADDRESS` override the configuration file. |
| `group` | `String` | Group that runs the daemon. Defaults to the primary group of `user`. |
| `name` | `String` | Name of the service. The unit file is `<name>.service`.<br/>Default: `aspera-transferd`. |
| `purge` | `Bool` | Used by `uninstall`. Also remove the configuration file and the log folder.<br/>Default: `false`. |
| `unit_dir` | `String` | Folder where the unit file is created.<br/>Default: `/etc/systemd/system`. |
| `user` | `String` | Account that runs the daemon. It must exist, it is not created.<br/>Default: `asperadaemon`. |
| `version` | `String` | Version of the SDK to install, used by `install` when the SDK folder is named `current` (versions side by side). Defaults to the SDK version of this tool. |

Section `config` follows the JSON schema of the daemon, displayed with:

```shell
ascli transferd service spec
```

| Field | Type | Description |
| ---------------------------------------- | ------------- | -------------------------------------------------------------------------------- |
| `$schema` | `String` | Optional URI or path of this schema, used by editors for completion and validation. Ignored by transferd. |
| `address` | `String` | IP address or host name on which the gRPC API listens. Use 0.0.0.0 to listen on all IPv4 interfaces (for example in a container); when not listening on a loopback address, consider enabling tls and authentication. Overridden by environment variable TRANSFERD_ADDRESS, and by option --address (-a), which takes precedence.<br/>Default: `127.0.0.1`.<br/>Example: `127.0.0.1`. |
| `api_time_settings` | `Hash` | Keepalive and connection lifetime settings of the gRPC API server, in seconds. |
| `api_time_settings.max_conn_age` | `Integer` | Maximum lifetime of a client connection, with a random variation of +/-10%; the client must then reconnect. 0 or omitted: no limit.<br/>Default: `0`.<br/>Example: `3600`. |
| `api_time_settings.max_conn_age_grace` | `Integer` | Additional time given to ongoing calls once max_conn_age is reached, before the connection is forcibly closed. 0 or omitted: no limit.<br/>Default: `0`.<br/>Example: `10`. |
| `api_time_settings.max_conn_idle` | `Integer` | Time after which a client connection with no ongoing call is closed. 0 or omitted: 86400 (24 hours).<br/>Default: `86400`.<br/>Example: `120`. |
| `api_time_settings.time` | `Integer` | Time without activity from a client after which the server pings it to check that the connection is still alive. 0 or omitted: 7200 (2 hours).<br/>Default: `7200`.<br/>Example: `60`. |
| `api_time_settings.timeout` | `Integer` | Time the server waits for activity after a keepalive ping before closing the connection. 0 or omitted: 20.<br/>Default: `20`.<br/>Example: `3`. |
| `authentication` | `Hash` | API key authentication of clients of the gRPC API. |
| `authentication.api_key` | `String` | Value that clients must send in gRPC request metadata entry api_key. It is stored in clear text: restrict read access to this file.<br/>Example: `change-me-to-a-long-random-value`. |
| `authentication.enabled` | `Bool` | Requires every call to carry the API key; other calls are rejected with status UNAUTHENTICATED. api_key is then required.<br/>Default: `false`. |
| `fasp_management` | `Hash` | Management port on which the ascp processes started by transferd report transfer progress. |
| `fasp_management.address` | `String` | IP address on which the management server listens. Change it only when ascp must reach transferd through an interface other than loopback. Overridden by environment variable TRANSFERD_MGMT_ADDRESS, and by option --mgmtaddress (-A), which takes precedence.<br/>Default: `127.0.0.1`.<br/>Example: `127.0.0.1`. |
| `fasp_management.port` | `Integer` | TCP port of the management server. 0 or omitted: a free port is selected at startup. Overridden by environment variable TRANSFERD_MGMT_PORT, and by option --mgmtport (-P), which takes precedence.<br/>Default: `0`.<br/>Example: `23456`. |
| `fasp_management.promiscuous_mode_enabled` | `Bool` | When true, transferd also reports transfers of ascp processes that it did not start. So that those processes find the management port, transferd writes it in file transferd.<port>.optport of directory ../var/run/aspera, relative to the FASP runtime bin directory. Those ascp processes must use the same FASP runtime as transferd (see fasp_runtime).<br/>Default: `false`. |
| `fasp_runtime` | `Hash` | FASP runtime (ascp, async, license, aspera.conf) used for transfers. Omitted: the runtime embedded in the SDK is used. When this section is present, set use_embedded explicitly: if it is not true, user_defined is required. |
| `fasp_runtime.extra_config` | `Array[Hash]` | Extra command line options added to the executables started for transfers. Does not apply to async. |
| `fasp_runtime.extra_config[].command` | `String` | End of the path of the executable to which options are added, for example ascp (ascp.exe on Windows). Only the first matching entry is used.<br/>Required.<br/>Example: `ascp`. |
| `fasp_runtime.extra_config[].options` | `Array[String]` | Options added to the command line, one argument per item, before the transfer arguments.<br/>Example: `["--save-before-overwrite"]`. |
| `fasp_runtime.force_version` | `String` | Accepted for backward compatibility. Has no effect. |
| `fasp_runtime.log` | `Hash` | Default logging of ascp, for transfers whose request configuration does not set localLog or logLevel. Does not apply to async. |
| `fasp_runtime.log.dir` | `String` | Directory where ascp writes its log (ascp option -L). Empty or omitted: default location of ascp.<br/>Example: `/var/log/aspera`. |
| `fasp_runtime.log.level` | `Integer` | Level of detail of the ascp log: 0 for basic information (files transferred, transfer rate), 1 to 4 for increasingly detailed debug messages (ascp options -D to -DDDD).<br/>Default: `0`. |
| `fasp_runtime.use_embedded` | `Bool` | true: use the FASP runtime embedded in the SDK, and ignore user_defined. false: use the runtime located by user_defined. Omitted while the fasp_runtime section is present: false.<br/>Example: `true`. |
| `fasp_runtime.user_defined` | `Hash` | Location of a separately installed FASP runtime. Required when use_embedded is not true, ignored otherwise. Both directories must exist at startup. |
| `fasp_runtime.user_defined.bin` | `String` | Directory containing the ascp and async executables. A relative path is resolved from the working directory of transferd.<br/>Required.<br/>Example: `/opt/aspera/bin`. |
| `fasp_runtime.user_defined.etc` | `String` | Directory containing the license file aspera-license and the configuration file aspera.conf. A relative path is resolved from the working directory of transferd.<br/>Required.<br/>Example: `/opt/aspera/etc`. |
| `log_directory` | `String` | Directory of the transferd log file transferd.log (rotated at 10 MiB, 10 files kept). A relative path is resolved from the directory of the transferd executable. The directory is created if missing. Empty or omitted: logs are written to standard output.<br/>Example: `/var/log/aspera`. |
| `log_format` | `Enum[String]` | Format of the transferd log: text for human-readable lines, json for one JSON object per line. Any value other than text gives json.<br/>Allowed values: `text`, `json`.<br/>Default: `text`. |
| `log_level` | `Enum[String]` | Level of detail of the transferd log, from most (trace) to least (panic) verbose. Omitted or unrecognized value: info.<br/>Allowed values: `trace`, `debug`, `info`, `warning`, `error`, `fatal`, `panic`.<br/>Default: `info`. |
| `port` | `Integer` | TCP port on which the gRPC API listens. 0 or omitted: a free port is selected at startup; it is written in the log and in file transferd.<port>.optport of runtime_dir. The configuration file shipped with the SDK sets 55002. Overridden by environment variable TRANSFERD_PORT, and by option --port (-p), which takes precedence.<br/>Default: `0`.<br/>Example: `55002`. |
| `reflection` | `Bool` | Enables the gRPC server reflection service, so that tools such as `grpcurl` or `grpcui` can list and call the API without the transferd.proto file. Useful for debugging; leave disabled otherwise.<br/>Default: `false`. |
| `runtime_dir` | `String` | Directory for runtime files. When port is 0, transferd writes the selected port in file transferd.<port>.optport there. Created with owner-only permissions if missing. Omitted: ../var/run/aspera relative to the directory of the transferd executable.<br/>Example: `/var/run/aspera`. |
| `tls` | `Hash` | TLS for the gRPC API. When enabled, clients must connect using TLS. |
| `tls.certificate` | `String` | Path of the PEM server certificate file, which may include intermediate certificates. A relative path is resolved from the working directory of transferd.<br/>Example: `/etc/transferd/server.crt`. |
| `tls.enabled` | `Bool` | Enables TLS. certificate and key are then required.<br/>Default: `false`. |
| `tls.key` | `String` | Path of the PEM private key file matching certificate. A relative path is resolved from the working directory of transferd.<br/>Example: `/etc/transferd/server.key`. |
| `tls.min_tls_version` | `Enum[String]` | Minimum TLS version accepted from clients. Omitted or other value: TLSv12.<br/>Allowed values: `TLSv12`, `TLSv13`.<br/>Default: `TLSv12`. |
| `workers` | `Hash` | Transfer execution and retention. |
| `workers.max_concurrent` | `Integer` | Maximum number of transfers running at the same time. Additional transfers wait in a queue until a running one ends. 0 or omitted: 100.<br/>Default: `100`.<br/>Example: `10`. |
| `workers.transfer_cleaning_period` | `Integer` | Interval, in seconds, at which transferd removes ended transfers older than transfer_max_age. 0 or omitted: 3600 (1 hour).<br/>Default: `3600`. |
| `workers.transfer_max_age` | `Integer` | Time, in seconds, during which an ended transfer remains known to transferd (status queries, events) before it can be removed. Removal happens at the next cleaning, so a transfer may remain up to transfer_max_age + transfer_cleaning_period. 0 or omitted: 7200 (2 hours).<br/>Default: `7200`.<br/>Example: `86400`. |

The configuration is checked before anything is written:

- Keys not given keep their value in the existing `transferd.json` (deep merge), and a key set to `null` is removed.
- An unknown key, a value of a wrong type, or an inconsistent configuration (for example `tls.enabled` without `certificate` and `key`) is refused, with the name of the key and of the file if the faulty key is in the existing file.
  The daemon itself ignores unknown keys silently.
- The section `fasp_runtime` is computed from the SDK folder, and can be overridden.
- If `authentication.enabled` is `true` and no `api_key` is given, the key of the existing file is kept, else a random one is generated.
  The file is written in clear text with mode `0640`, owner `user:group`.
  To get the key from the [vault](#secret-vault), write `{"config":{"authentication":{"api_key":"@vault:transferd.api_key@"}}}` in an [Extended Value](#extended-value-syntax) `@json:@extend:'...'`.

Requirements:

- `systemd` on Linux only.
  On other systems, or without `systemctl`, commands fail with a message (only `spec` and `--dry-run` work everywhere).
- Run as `root`, except with `--dry-run=yes` (option is a boolean), which shows the actions and the files without any change, and `spec` and `versions`.
- The account (`asperadaemon` by default) is **not** created by `ascli`.
  If it does not exist, the command fails and shows the command to create it:
  `useradd --system --no-create-home --shell /usr/sbin/nologin asperadaemon`.
  This is the account used by other Aspera products on the same host, so that files have the same owner.
- If the version of the SDK installed is different from the version of the schema, then a warning is displayed (it is not an error).

Example:

```shell
sudo ascli transferd service install --sdk.folder=/opt/aspera/transferd/current @json:'{"config":{"port":55002,"authentication":{"enabled":true}}}'
```

```shell
ascli transferd service configure --dry-run=yes @json:'{"config":{"log_level":"debug"}}'
```

```shell
sudo ascli transferd service status
```

```shell
sudo ascli transferd service uninstall @json:'{"service":{"purge":true}}'
```

##### Versions side by side and rollback

If the SDK folder (`sdk.folder`) is named `current`, e.g. `--sdk.folder=/opt/aspera/transferd/current`, then `ascli` uses the layout `<prefix>/<version>` with a link `current` that points to the version in use:

```text
/opt/aspera/transferd/1.1.9
/opt/aspera/transferd/1.1.10
/opt/aspera/transferd/current -> 1.1.10
```

- `service install` installs the version given in `service.version` (default: version tested with this release of `ascli`) in `<prefix>/<version>`, and sets the link `current`.
  If the installation fails, then the link is set back to the previous version.
- The unit and `transferd.json` refer to `current`: switching the link and restarting the service is enough to change the version.
- `service versions` lists the installed versions and the one in use.
- `service use <VERSION>` switches the link and restarts the service.
  If the service does not start, then the link is set back to the previous version and the service is restarted.

Any other folder name is used as is, with no link.

### Transfer Specification

Some commands lead to file transfer (upload/download).
All parameters necessary for this transfer are described in a [**transfer-spec**](#transfer-specification) (Transfer Specification), such as:

- Server address
- Transfer username
- Credentials
- File list
- And so on

`ascli` builds the [**transfer-spec**](#transfer-specification) internally as a `Hash`.
It is not necessary to provide additional parameters on the command line for a transfer.

The [**transfer-spec**](#transfer-specification) of a command often comes from the server (for example `upload_setup` of the Node API, Faspex 5, or Aspera on Cloud).
`ascli` keeps only the parameters of the [Transfer Specification Reference](#transfer-specification-reference) that a server sets: a key that is not a parameter (for example `extra_opts`, which `transferd` reads), and a parameter restricted by the [security level](#security-level) (`ssh_args`, `use_system_ssh`, `ssh_private_key_path`, `wss_cert_auth_path`), are ignored with a warning, at all levels.
Only option `ts` sets them.
The [Node emulator](#node-emulator) refuses them in a transfer request of a client.
The parameters that act on the local host in the direction of the command are also ignored, with a warning, in the transfer spec of a server, and only option `ts` sets them:

- for an upload: `remove_after_transfer`, `remove_empty_directories`, `remove_empty_source_directory`, `remove_skipped`, `move_after_transfer`, `delete_source` (they remove or move the local files) and `source_root` (folder of the local files),
- for a download: `delete_before_transfer` (removes local files of the destination folder),
- for both: `proxy`, `fasp_proxy`, `http_fallback_proxy` (a proxy receives the proxy password of the local environment, for example `ASPERA_PROXY_PASS`).

A value `null` or `false` of the server has no effect: it is ignored without a warning.
The direction (`send` or `receive`) is the one of the command: a different direction in the transfer spec of the server, or in option `ts`, is refused.
The local files of an upload are the ones of the user (or of the command), never the `paths` of the server; the `paths` of the server are used for a download: they are its files.

It is possible to modify or add any of the supported [**transfer-spec**](#transfer-specification) parameters using the `ts` option.
The `ts` option accepts a `Hash` [Extended Value](#extended-value-syntax) containing one or several [**transfer-spec**](#transfer-specification) parameters.
Multiple `ts` options on command line are cumulative, and the `Hash` value is deeply merged.
To remove a (deep) key from transfer spec, set the value to `null`.

> [!NOTE]
> Default transfer spec values can be displayed with command:

```shell
ascli config ascp info --fields=ts --out.flat=no
```

It is possible to specify `ascp` options when the `transfer` option is set to [`direct`](#agent-direct) using `transfer` option parameter: `ascp_args`.
Example:

```shell
--transfer=@json:'{"ascp_args":["-l","100m"]}'
```

Or an equivalent (using dotted expression):

```shell
--transfer.ascp_args=@list:' -l 100m'
```

With agent [`transferd`](#agent-transfer-daemon), `ascp_args` is sent in transfer spec parameter `extra_opts`: one option per element, with its value attached, and an option once (e.g. `["-l100m"]`, not `["-l","100m"]`).

This is especially useful for `ascp` command line parameters not supported in the transfer spec.

The use of a [**transfer-spec**](#transfer-specification) instead of `ascp` command line arguments has the following advantages:

- It is common to all [Transfer Agents](#transfer-clients-agents)
- It does not depend on command line limitations (special characters, and so on)

#### Transfer Parameters

All standard [**transfer-spec**](#transfer-specification) parameters can be specified.
A [**transfer-spec**](#transfer-specification) can also be saved/overridden in the configuration file.

References:

- [Aspera Node API Documentation](https://developer.ibm.com/apis/catalog?search=%22aspera%20node%20api%22) &rarr; /opt/transfers
- [Aspera Transfer Daemon Documentation](https://developer.ibm.com/apis/catalog?search=%22aspera%20transfer%20sdk%22) &rarr; Guides &rarr; API Ref &rarr; Transfer Spec V1
- [Aspera Connect SDK](https://d3gcli72yxqn2z.cloudfront.net/connect/v4/asperaweb-4.js) &rarr; search `The parameters for starting a transfer.`

Parameters can be displayed with commands:

```shell
ascli config ascp spec
```

An optional parameter can be specified to display only the parameters supported by a specific transfer agent, or `overview` for one column per agent indicating which agents support each parameter:

```shell
ascli config ascp spec direct
ascli config ascp spec overview
ascli config ascp spec overview --fields=name,a,c,d,h,n,t
```

A JSON Schema can be generated with command:

```shell
ascli config ascp schema --format=jsonpp
```

An optional parameter can be specified to display the schema for a specific transfer agent:

```shell
ascli config ascp schema transferd --format=jsonpp
```

The description gives the supported agents, if not all, and the corresponding `ascp` argument or environment variable.

Values are given in the form described here, whatever the agent: `ascli` converts them for an agent that reads another form (e.g. `resume_policy` for `transferd`).
Parameters are also given with the names described here: `ascli` renames a parameter for an agent that reads another name, shown in the description (e.g. `overwrite` sent as `overwrite_policy` to `connect`).

A parameter that only one agent reads, and that the user sets, is a parameter of that agent in option `transfer`, which `ascli` sets in the transfer spec sent to the agent: e.g. `ascp_args` of [`transferd`](#agent-transfer-daemon) (sent as `extra_opts`), `remote_hosts` of [`connect`](#agent-connect-client), `zip_required` of [`httpgw`](#agent-http-gateway).

#### Transfer Specification Reference

| ID | Name |
| -- | --------- |
| A | Direct |
| C | Connect |
| D | Desktop |
| H | Httpgw |
| N | Node |
| T | Transferd |

| Field | Type | Description |
| ------------------------------ | ------------------ | -------------------------------------------------------------------------------- |
| `apply_local_docroot` | `Bool` | Apply local docroot to source paths.<br/>(A, T)<br/>(`--apply-local-docroot`) |
| `authentication` | `String` | Set to `token` for SSH bypass keys, else password asked if not provided.<br/>(C) |
| `cipher` | `Enum[String]` | In transit encryption algorithms.<br/>Allowed values: `none`, `aes-128`, `aes-192`, `aes-256`, `aes-128-cfb`, `aes-192-cfb`, `aes-256-cfb`, `aes-128-gcm`, `aes-192-gcm`, `aes-256-gcm`.<br/>Default: `none`.<br/>(`-c (conversion){enum}`) |
| `compression` | `String` | Compression method, e.g. `lz4` or `zlib` (`use_ascp4` only).<br/>(A, N)<br/>(special:`--compression={string}`) |
| `content_protection` | `Enum[String]` | Enable client-side content protection (CSEAR, encryption-at-rest).<br/>For uploads, set to `encrypt` to transfer encrypted files and store them on the server with the extension `.aspera-env`. (`aspera.conf` parameter `transfer_encryption_content_protection_extension`). To download and decrypt encrypted files, set to `decrypt`<br/>`content_protection_password` must be specified if this option is set.<br/>Agents `transferd` and `desktop` do not read it: when `content_protection_password` is set, they encrypt the files they send and decrypt the files they receive.<br/>Allowed values: `encrypt`, `decrypt`.<br/>(A, C, N)<br/>(`--file-crypt={enum}`) |
| `content_protection_password` | `String` | Password for encryption/decryption of transferred assets.<br/>(sent as `content_protection_passphrase` to C)<br/>(env:`ASPERA_SCP_FILEPASS`) |
| `cookie` | `String` | Metadata for transfer specified by application.<br/>(env:`ASPERA_SCP_COOKIE`) |
| `create_dir` | `Bool` | Create target directory if it doesn't already exist.<br/>If **all** the following conditions are met, then the `destination_root` specifies a filename instead of destination folder:<br/>- `create_dir` is `false`<br/>- A single source file is given on **command line**<br/>- The target folder specified by `destination_root` does not exist<br/>In all other cases, `destination_root` specifies a folder, and it is created if it does not already exist. I.e. if **any** of those conditions is met:<br/>- `create_dir` is `true`<br/>- Multiple source files are provided<br/>- List of source files are provided in a file (list or pair), default for Node API and `ascli`.<br/>- The target folder exists<br/>(`-d`) |
| `delete_before_transfer` | `Bool` | Before transfer, delete files that exist at the destination but not at the source.<br/>The source and destination arguments must be directories that have matching names.<br/>Objects on the destination that have the same name but different type or size as objects on the source are not deleted.<br/>(A, D, H, N, T)<br/>(`--delete-before-transfer`) |
| `delete_source` | `Bool` | Remove transferred source files after transfer success. Equivalent to `remove_after_transfer` + `remove_empty_directories` + `remove_empty_source_directory`. Take precedence over those.<br/>(A, D, H, N, T) |
| `destination_root` | `String` | Destination root directory.<br/>Required. |
| `destination_root_id` | `String` | The file ID of the destination root directory.<br/>Required when using Bearer token auth for the destination node.<br/>(N, T) |
| `dgram_size` | `Integer` | UDP datagram size in bytes.<br/>(A, C, N)<br/>(`-Z {integer}`) |
| `direction` | `Enum[String]` | Direction of transfer (on client side).<br/>Required.<br/>Allowed values: `send`, `receive`.<br/>(`--mode=(conversion){enum}`) |
| `exclude_newer_than` | `Integer, String` | Exclude files, but not directories, from the transfer if they are newer than this modification time: number of seconds since the epoch of the source file system (usually 1970-01-01), or, if negative, relative to the present time.<br/>e.g. `-86400` for newer than a day back.<br/>An integer, or a string of an integer.<br/>(A, D, H, N, T)<br/>(`--exclude-newer-than={integer\|string}`) |
| `exclude_older_than` | `Integer, String` | Exclude files, but not directories, from the transfer if they are older than this modification time: number of seconds since the epoch of the source file system (usually 1970-01-01), or, if negative, relative to the present time.<br/>e.g. `-86400` for older than a day back.<br/>An integer, or a string of an integer.<br/>(A, D, H, N, T)<br/>(`--exclude-older-than={integer\|string}`) |
| `fail_bad_filepass` | `Bool` | Fail on bad file decryption passphrase.<br/>(A, D, H, T)<br/>(`--fail-bad-filepass`) |
| `fasp_port` | `Integer` | Specifies fasp (UDP) port.<br/>Default: `33001`.<br/>(`-O {integer}`) |
| `fasp_proxy` | `Hash` | Proxy for communications between the remote server and the (local) client.<br/>(D, H, T) |
| `file_checksum` | `Enum[String]` | Enable checksum reporting for transferred files by specifying the hash to use.<br/>Allowed values: `sha-512`, `sha-384`, `sha-256`, `sha1`, `md5`, `none`.<br/>Default: `none`.<br/>(A, D, N, T)<br/>(`--file-checksum={enum}`) |
| `filters` | `Array[Hash]` | Rules that include or exclude source files and folders, applied in the order of the list: the first rule that matches a file or folder decides, and a file or folder that matches no rule is included. A rule has one key, `include` or `exclude`, whose value is a pattern (`ascp` options `-N` and `-E`). e.g. `[{"exclude":"*.tmp"}]`<br/>Agent `transferd` applies the `include` rules before the `exclude` rules, and agent `connect` the `exclude` rules before the `include` rules (sent as `exclude_patterns` and `include_patterns`): a list in another order is refused with these agents.<br/>(A, C, N, T) |
| `http_fallback` | `Enum[Bool, String]` | When `true`, attempts to perform an HTTP transfer if a FASP transfer cannot be performed. `force`: only with agent `direct`.<br/>Allowed values: `true`, `false`, `force`.<br/>(values sent to C, D, H, N, T: `force` as `true`)<br/>(`-y (conversion){enum}`) |
| `http_fallback_port` | `Integer` | Specifies HTTP port when no cipher is used.<br/>(special:`-t {integer}`) |
| `http_fallback_proxy` | `Hash` | HTTP proxy for HTTP fallback.<br/>(A, T) |
| `http_fallback_proxy.password` | `String` | Password to authenticate with the proxy.<br/>(A, T)<br/>(special:env:`ASPERA_SCP_PROXY_AUTH_PASSWORD`) |
| `http_fallback_proxy.url` | `String` | Address of the proxy, `host` or `host:port` (default port 80), without scheme.<br/>Required.<br/>(A, T)<br/>(special:`-x {string}`) |
| `http_fallback_proxy.username` | `String` | User name to authenticate with the proxy.<br/>(A, T)<br/>(special:env:`ASPERA_SCP_PROXY_AUTH_USER`) |
| `https_fallback_port` | `Integer` | Specifies HTTPS port when cipher is used. Agent `direct`: used instead of `http_fallback_port` unless `cipher` is `none`.<br/>(A, N, T)<br/>(special:`-t {integer}`) |
| `icos` | `Hash` | Configuration parameters for IBM Cloud Object Storage (ICOS).<br/>(T) |
| `keepalive` | `Bool` | The session is running in persistent session mode.<br/>(A)<br/>(`--keepalive`) |
| `lock_min_rate` | `Bool` | If `true`, the user cannot change the minimum rate during the transfer. Name used by Connect and by the Node API: `transferd` uses `lock_min_rate_kbps`.<br/>(C) |
| `lock_min_rate_kbps` | `Bool` | If `true`, lock the minimum transfer rate to the value set for min_rate_kbps.<br/>If `false`, users can adjust the transfer rate up to the value set for target_rate_cap_kbps. Connect uses `lock_min_rate`.<br/>(T) |
| `lock_rate_policy` | `Bool` | If `true`, lock the rate policy to the default value.<br/>(C, D, H, T) |
| `lock_target_rate` | `Bool` | If `true`, the user cannot change the target rate during the transfer. Name used by Connect and by the Node API: `transferd` uses `lock_target_rate_kbps`.<br/>(C, D, H) |
| `lock_target_rate_kbps` | `Bool` | If `true`, lock the target transfer rate to the default value set for `target_rate_kbps`.<br/>If `false`, users can adjust the transfer rate up to the value set for `target_rate_cap_kbps`. Connect uses `lock_target_rate`.<br/>(D, H, T) |
| `min_rate_cap_kbps` | `Integer` | The highest minimum rate that an incoming transfer can request, in kilobits per second.<br/>Client minimum rate requests that exceed the minimum rate cap are ignored.<br/>The default value of unlimited applies no cap to the minimum rate. (Default: 0)<br/>(T) |
| `min_rate_kbps` | `Integer` | Set the minimum transfer rate in kilobits per second.<br/>Default: `0`.<br/>(A, C, N, T)<br/>(`-m {integer}`) |
| `move_after_transfer` | `String` | Move source files to the specified `archive-dir` directory after they are transferred correctly.<br/>Available as of 3.8.0. Details in `ascp` manual.<br/>Requires write permissions on the source.<br/>If `src_base` is specified, files are moved to `archive-dir`/`path-relative-to-srcbase`.<br/>`archive-dir` must be in the same file system (or cloud storage account) as the source files being transferred.<br/>`archive-dir` is subject to the same docroot restrictions as source files.<br/>`move_after_transfer` and `remove_after_transfer` are mutually exclusive options.<br/>After files have been moved to the archive, the original source directory structure is left in place. Empty directories are not saved to `archive-dir`. To remove empty source directories after a successful move operation, also set `remove_empty_directories` to `true`. When using `remove_empty_directories`, empty directory removal examination starts at the `srcbase` and proceeds down any subdirectories. If no `srcbase` is used and a file path (as opposed to a directory path) is specified, then only the immediate parent directory is examined and removed if it is empty following the move of the source file.<br/>(A, D, H, N, T)<br/>(`--move-after-transfer={string}`) |
| `multi_session` | `Integer` | Use multi-session transfer. max 128.<br/>Each participant on one host needs an independent UDP (-O) port.<br/>Large files are split between sessions only when transferring with `resume_policy`=`none`.<br/>(special:`-C {integer}`) |
| `multi_session_threshold` | `Integer` | Split files across multiple `ascp` sessions if their size in bytes is greater than or equal to the specified value.<br/>(0=no file is split)<br/>(`--multi-session-threshold={integer}`) |
| `obfuscate_file_names` | `Bool` | HTTP Gateway obfuscates file names when set to `true`.<br/>(C, D, H) |
| `overwrite` | `Enum[String]` | Overwrite files at the destination with source files of the same name based  on the policy:<br/>- `always` : Always overwrite the file.<br/>- `never` : Never overwrite the file. If the destination contains partial files that are older or the same  as the source files and resume is enabled, the partial files resume transfer. Partial files with checksums or sizes that differ from the source files  are not overwritten.<br/>- `diff` : (default) Overwrite the file if it is different from the source,  depending on the compare method (default is size). If the destination is object storage, `diff` has the same effect as always. If resume is not enabled, partial files are overwritten if they are different  from the source, otherwise they are skipped. If resume is enabled, only partial files with different sizes or checksums  from the source are overwritten; otherwise, files resume.<br/>- `diff+older` : Overwrite the file if it is older and different from the source,  depending on the compare method (default is size). If resume is not enabled, partial files are overwritten if they are older  and different from the source, otherwise they are skipped. If resume is enabled, only partial files that are different and older than  the source are overwritten, otherwise they are resumed.<br/>- `older` : Overwrite the file if its timestamp is older than the source timestamp.<br/>If you set an overwrite policy of `diff` or `diff+older`, difference is determined  by the value set for `resume_policy`:<br/>`none` : The source and destination files are always considered different and  the destination file is always overwritten<br/>`attrs` : The source and destination files are compared based on file attributes<br/>`sparse_csum` : The source and destination files are compared based on sparse checksums, (currently file size)<br/>`full_csum` : The source and destination files are compared based on full checksums<br/>The HTTP Gateway ignores this parameter: it always overwrites.<br/>Allowed values: `never`, `always`, `diff`, `older`, `diff+older`.<br/>Default: `diff`.<br/>(A, C, D, N, T)<br/>(sent as `overwrite_policy` to C)<br/>(values sent to C: `never` as `none`)<br/>(`--overwrite={enum}`) |
| `password` | `String` | Password for local Windows user when transfer user associated with node API user is not the same as the one running `asperanoded`.<br/>Allows impersonating the transfer user and have access to resources (e.g. network shares).<br/>Windows only, node API only.<br/>(N) |
| `paths` | `Array` | Array of path to the source (required) and a path to the destination (optional).<br/>Required. |
| `precalculate_job_size` | `Bool` | Specifies whether to precalculate the job size.<br/>(A, D, H, N, T)<br/>(`--precalculate-job-size / --precalculate-disable`) |
| `preserve_access_time` | `Bool` | Preserve the source-file access timestamps at the destination.<br/>Because source access times are updated by the transfer operation, the timestamp that is preserved is the one just before to the transfer.<br/>(A, D, H, N, T)<br/>(`--preserve-access-time`) |
| `preserve_acls` | `Enum[String]` | Preserve access control lists. `native_clone`: Windows only.<br/>Allowed values: `none`, `native`, `native_clone`, `metafile`.<br/>Default: `none`.<br/>(A, N, T)<br/>(`--preserve-acls={enum}`) |
| `preserve_creation_time` | `Bool` | Preserve source-file creation timestamps at the destination.<br/>Only Windows systems retain information about creation time. If the destination is not a Windows computer, this option is ignored.<br/>(A, D, H, N, T)<br/>(`--preserve-creation-time`) |
| `preserve_extended_attrs` | `Enum[String]` | Preserve the extended attributes.<br/>Allowed values: `none`, `native`, `metafile`.<br/>Default: `none`.<br/>(A, D, H, N, T)<br/>(sent as `preserve_xattrs` to N)<br/>(`--preserve-xattrs={enum}`) |
| `preserve_file_owner_gid` | `Bool` | Preserve the group ID for a file owner.<br/>(`--preserve-file-owner-gid`) |
| `preserve_file_owner_uid` | `Bool` | Preserve the user ID for a file owner.<br/>(`--preserve-file-owner-uid`) |
| `preserve_modification_time` | `Bool` | Set the modification time, the last time a file or directory was modified (written), of a transferred file to the modification of the source file or directory.<br/>Preserve source-file modification timestamps at the destination.<br/>(A, D, H, N, T)<br/>(`--preserve-modification-time`) |
| `preserve_remote_acls` | `Enum[String]` | Preserve remote access control lists. `native_clone`: Windows only.<br/>Allowed values: `none`, `native`, `native_clone`, `metafile`.<br/>Default: `none`.<br/>(A, N, T)<br/>(sent as `remote_preserve_acls` to N)<br/>(`--remote-preserve-acls={enum}`) |
| `preserve_remote_extended_attrs` | `Enum[String]` | Preserve remote extended attributes.<br/>Allowed values: `none`, `native`, `metafile`.<br/>Default: `none`.<br/>(A, D, H, N, T)<br/>(sent as `remote_preserve_xattrs` to N)<br/>(`--remote-preserve-xattrs={enum}`) |
| `preserve_source_access_time` | `Bool` | Preserve the time logged for when the source file was accessed.<br/>(A, D, H, T)<br/>(`--preserve-source-access-time`) |
| `preserve_times` | `Bool` | Preserve file timestamps.<br/>(A, C, D, H, T)<br/>(`-p`) |
| `proxy` | `String` | Specify the address of the Aspera high-speed proxy server.<br/>`dnat(s)://[user[:password]@]server:port`<br/>Default ports for DNAT and DNATS protocols are 9091 and 9092.<br/>Password, if specified here, overrides the value of environment variable `ASPERA_PROXY_PASS`.<br/>(A, N, T)<br/>(`--proxy={string}`) |
| `rate_policy` | `Enum[String]` | The transfer rate policy to use when sharing bandwidth. Allowable values:<br/>- `high` : When sharing bandwidth, transfer at twice the rate of a transfer using a fair policy.<br/>- `fair` : (Default) Share bandwidth equally with other traffic.<br/>- `low` : Use only unused bandwidth.<br/>- `fixed` : Transfer at the target rate, regardless of the actual network capacity. Do not share bandwidth. Aspera recommends that you do not use this setting except under special circumstances,  otherwise the destination storage can be damaged.<br/>Allowed values: `low`, `fair`, `high`, `fixed`.<br/>(`--policy={enum}`) |
| `rate_policy_allowed` | `Enum[String]` | Specifies most aggressive rate policy that is allowed. Returned by node API.<br/>Allowed values: `low`, `fair`, `high`, `fixed`.<br/>(C) |
| `read_block_size` | `Integer` | Size, in bytes, of the blocks read from the source files.<br/>(A, C, N, T)<br/>(sent as `read_size` to C)<br/>(`-g {integer}`) |
| `read_threads` | `Integer` | Number of threads that read the source files (`use_ascp4` only).<br/>(A, N)<br/>(special:`--read-threads={integer}`) |
| `remote_access_key` | `String` | The access key ID of the access key that was used to construct the bearer token that is used to authenticate to the remote node.<br/>(D, H, N, T) |
| `remote_host` | `String` | IP or fully qualified domain name (FQDN) of the remote server.<br/>Required.<br/>(`--host={string}`) |
| `remote_password` | `String` | SSH session password.<br/>(env:`ASPERA_SCP_PASS`) |
| `remote_user` | `String` | Remote user. Default value is `xfer` on node or connect.<br/>Required.<br/>(`--user={string}`) |
| `remove_after_transfer` | `Bool` | Remove SRC files after transfer success.<br/>(`--remove-after-transfer`) |
| `remove_empty_directories` | `Bool` | Specifies whether to remove empty directories.<br/>(`--remove-empty-directories`) |
| `remove_empty_source_dir` | `Bool` | DEPRECATED: Use `remove_empty_source_directory`.<br/>Remove empty source subdirectories and remove the source directory itself, if empty. |
| `remove_empty_source_directory` | `Bool` | Remove empty source subdirectories and remove the source directory itself, if empty.<br/>(A, C, D, H, T)<br/>(sent as `remove_empty_source_dir` to D, H, T)<br/>(`--remove-empty-source-directory`) |
| `remove_skipped` | `Bool` | Must also have `remove_after_transfer` set to `true`. Defaults to `false`. If `true`, skipped files will be removed as well.<br/>(A, C, N, T)<br/>(`--remove-skipped`) |
| `resume_policy` | `Enum[String]` | If a transfer is interrupted or fails to finish, this policy directs the transfer to resume without retransferring the files. Allowable values:<br/>- `none` : Always re-transfer the entire file.<br/>- `attrs` : Compare file attributes and resume if they match, and re-transfer if they do not.<br/>- `sparse_csum` : Compare file attributes and the sparse file checksums; resume if they match, and re-transfer if they do not.<br/>- `full_csum` : Compare file attributes and the full file checksums; resume if they match, and re-transfer if they do not.<br/>Allowed values: `none`, `attrs`, `sparse_csum`, `full_csum`.<br/>Default: `faspmgr:none;other:sparse_csum`.<br/>(sent as `resume` to C)<br/>(values sent to C, D, H, T: `attrs` as `attributes`, `sparse_csum` as `sparse_checksum`, `full_csum` as `full_checksum`)<br/>(`-k (conversion){enum}`) |
| `save_before_overwrite` | `Bool` | If a transfer would result in an existing file <filename>.<ext> being overwritten, move that file to <filename>.yyyy.mm.dd.hh.mm.ss.index.<ext> (where index is set to 1 at the beginning of each new second and incremented for each file saved in this manner during the same second) in the same directory  before writing the new file.<br/>File attributes are maintained in the renamed file.<br/>(A, C, D, H, T)<br/>(`--save-before-overwrite`) |
| `skip_duplicate_check` | `Bool` | Don't check for duplicate files at the destination.<br/>(A, C, D, H, T)<br/>(sent as `skip_dir_traversal_dupes` to C)<br/>(`--skip-dir-traversal-dupes`) |
| `skip_special_files` | `Bool` | All assets other than files, directories and symbolic links are considered special. A transfer will fail if the user attempts to transfer special assets. If `true`, `ascp` skips special assets and proceeds with the transfer of all other assets.<br/>(A, D, H, T)<br/>(`--skip-special-files`) |
| `source_root` | `String` | Path to be prepended to each source path.<br/>This is either a conventional path or it can be a URI but only if there is no root defined.<br/>(`--source-prefix64=(conversion){string}`) |
| `source_root_id` | `String` | The file ID of the source root directory. Required when using Bearer token auth for the source node.<br/>(N, T) |
| `src_base` | `String` | Specify the prefix to be stripped off from each source object.<br/>The remaining portion of the source path is kept intact at the destination.<br/>Special care must be taken when used with cloud storage.<br/>(A, N, T)<br/>(`--src-base64=(conversion){string}`) |
| `src_base64` | `String` | The folder name below which the directory structure is preserved (base64 encoded).<br/>(A, D, H, T)<br/>(`--src-base64={string}`) |
| `ssh_args` | `Array` | Add arguments to the command-line arguments passed to the external ssh program (implies -SSH). The arguments are inserted before any key file(s) supplied to `ascp` and before the user/host arguments.<br/>(A, T)<br/>(special:`--ssh-arg={array}`) |
| `ssh_port` | `Integer` | Specifies SSH (TCP) port.<br/>Default: `direct:22, other:33001`.<br/>(`-P {integer}`) |
| `ssh_private_key` | `String` | Private key used for SSH authentication.<br/>Shall look like: -----BEGIN RSA PRIV4TE KEY-----&bsol;nMII...<br/>Note the JSON encoding: &bsol;n for newlines.<br/>(A, D, H, N, T)<br/>(env:`ASPERA_SCP_KEY`) |
| `ssh_private_key_passphrase` | `String` | The passphrase associated with the transfer user's SSH private key. Available as of 3.7.2.<br/>(A, D, H, N, T)<br/>(env:`ASPERA_SCP_PASS`) |
| `ssh_private_key_path` | `String` | Path to private key for SSH.<br/>(A, D, T)<br/>(`-i {string}`) |
| `sshfp` | `String` | Check it against server SSH host key fingerprint.<br/>(A, C, D, N, T)<br/>(sent as `ssh_fingerprint` to N, T)<br/>(`--check-sshfp={string}`) |
| `symlink_policy` | `Enum[String]` | Handle source side symbolic links. Refer to HSTS manual for more details.<br/>- `follow`: Follow a symbolic link and transfer the contents of the linked file or directory when the link target is in the user's docroot.<br/>- `copy`: Copy only the symbolic link. If a file with the same name exists at the destination, the symbolic link does not replace the file.<br/>- `skip`: Skip-symbolic links. The link or the file to which it points are not transferred.<br/>- `copy+force`: Copy only the symbolic link. If a file with the same name exists at the destination, the symbolic link replaces the file. If the file of the same name at the destination is a symbolic link to a directory, it is not replaced.<br/>Allowed values: `follow`, `copy`, `copy+force`, `skip`.<br/>Default: `follow`.<br/>(`--symbolic-links={enum}`) |
| `tags` | `Hash` | Metadata for transfer as JSON. Key `aspera` is reserved. Key `aspera.xfer_retry` specifies a "retry timeout" but is not actually used for node API initiated transfers.<br/>(`--tags64=(conversion){object}`) |
| `tags64` | `String` | Base64 string for `tags`.<br/>(A, D, H, T)<br/>(`--tags64={string}`) |
| `target_rate` | `String, Integer` | Pseudo-parameter: desired transfer rate in bps, with an optional unit suffix. Converted to `target_rate_kbps` (rounded down) before the transfer is started, overriding it if both are present. Also applies to `async` (sync). Accepted formats: integer (bps), or integer followed by `k`/`K` (x1000), `m`/`M` (x1000000), `g`/`G` (x1000000000). Examples: `100000000`, `100000k`, `100m`, `1g`. |
| `target_rate_cap_kbps` | `Integer` | Maximum target rate for incoming transfers, in kilobits per second. Returned by upload/download_setup node API.<br/>(C, D, H, T) |
| `target_rate_kbps` | `Integer` | Specifies desired speed for the transfer.<br/>(`-l {integer}`) |
| `title` | `String` | Title of the transfer.<br/>(C, D, H, N, T) |
| `token` | `String` | Authorization token. Type is Bearer, Basic or ATM.<br/>(env:`ASPERA_SCP_TOKEN`) |
| `use_ascp4` | `Bool` | Specify version of protocol. `ascp4` will be deprecated.<br/>Default: `false`.<br/>(A, N) |
| `use_ipv6` | `Bool` | Use IPv6.<br/>(A, C)<br/>(`-6`) |
| `use_system_ssh` | `Bool` | Use an external `ssh` program instead of the built-in `libssh2` implementation to establish the connection to the remote host. The desired `ssh` program must be in the environment's `PATH`.<br/>To enable debugging of the `ssh` process, supply `-DD` and `--ssh-arg=-vv` arguments to `ascp`.<br/>(A, T)<br/>(`-SSH`) |
| `write_block_size` | `Integer` | Size, in bytes, of the blocks written to the destination files.<br/>(A, C, N, T)<br/>(sent as `write_size` to C)<br/>(`-G {integer}`) |
| `write_threads` | `Integer` | Number of threads that write the destination files (`use_ascp4` only).<br/>(A, N)<br/>(special:`--write-threads={integer}`) |
| `wss_cert_auth_path` | `String` | Path of the file of the certificate authority (PEM) that verifies the certificate of the Web Socket service. Agent `direct`: by default, the trusted certificates of option `tls` (`trusted_certs`).<br/>(A, N, T)<br/>(special:`-i {string}`) |
| `wss_enabled` | `Bool` | Server has Web Socket service enabled. `transferd` accepts it, but does not connect with Web Socket.<br/>(A, C, N)<br/>(special:`--ws-connect`) |
| `wss_port` | `Integer` | TCP port used for Web Socket service feed.<br/>(A, C, N) |
| `xfer_max_retries` | `Integer` | Maximum number of retries, for node API initiated transfers. Shall not exceed `aspera.conf` parameter `transfer_manager_max_retries` (default 3).<br/>(N) |

#### Destination folder for transfers

The destination folder is set by `ascli` by default to:

- `.` for downloads
- `/` for uploads

It is specified by the [**transfer-spec**](#transfer-specification) parameter `destination_root`.
As such, it can be modified with option: `--ts=@json:'{"destination_root":"<PATH>"}'`.
The option `to_folder` provides an equivalent and convenient way to change this parameter:
`--to-folder=<PATH>`.

#### List of files for transfers

When uploading, downloading or sending files, the user must specify the list of files to transfer.

By default, the list of files to transfer is provided on the command line.

The list of (source) files to transfer is specified by ([Extended Value](#extended-value-syntax)) option `sources` (default: `@args`).
The list is either the list of source files, or a combined source/destination list (see below) depending on value of option `src_type` (default: `list`).

In `ascli`, all transfer parameters, including file list, are provided to the transfer agent in a [**transfer-spec**](#transfer-specification) so that execution of a transfer is independent of the transfer agent (direct, connect, node, transfer daemon...).
So, eventually, the list of files to transfer is provided to the transfer agent using the [**transfer-spec**](#transfer-specification) field: `"paths"` which is a list (array) of pairs of `"source"` (mandatory) and `"destination"` (optional).
The `sources` and `src_type` options provide convenient ways to populate the transfer spec with the source file list.

Possible values for option `sources` are:

- `@args` : (default) the list of files (or file pair) is directly provided on the command line (after commands): unused arguments (not starting with `-`) are considered as source files.

> [!IMPORTANT]
> When using `@:` to build a command parameter and `--sources=@args` (default),
> the `END` marker is required between the `@:` block and the file list.
> See [Positional Arguments with Dot-path](#positional-arguments-with-dot-path).

**Example**:

  ```shell
  ascli server upload ~/mysample.file secondfile
  ```

  This is the same as (with default values):

  ```shell
  ascli server upload --sources=@args --src-type=list ~/mysample.file secondfile
  ```

- An [Extended Value](#extended-value-syntax) with type **`Array` of `String`**

> [!TIP]
> An [Extended Value](#extended-value-syntax) can be tested with the command `config echo`

  Examples:

- Using [Extended Value](#extended-value-syntax)

    Create the file list:

    ```shell
    echo ~/mysample.file > myfilelist.txt
    echo secondfile >> myfilelist.txt
    ```

    Use the file list: one path per line:

    ```shell
    --sources=@lines:@file:myfilelist.txt
    ```

- Using JSON array

    ```shell
    --sources=@json:'["file1","file2"]'
    ```

- Using STDIN, one path per line

    ```shell
    --sources=@lines:@stdin:
    ```

- Using Ruby code (one path per line in file)

    ```ruby
    --sources=@ruby:'File.read("myfilelist.txt").split("\n")'
    ```

- `@ts` : the user provides the list of files directly in the `paths` field of transfer spec (option `ts`).
Examples:

  - Using transfer spec

  ```shell
  --sources=@ts --ts=@json:'{"paths":[{"source":"file1"},{"source":"file2"}]}'
  ```

The option `src_type` allows specifying if the list specified in option `sources` is a simple file list or if it is a file pair list.

> [!NOTE]
> Option `src_type` is not used if option `sources` is set to `@ts`

Supported values for `src_type` are:

- `list` : (default) the path of destination is the same as source and each entry is a source file path
- `pair` : the first element is the first source, the second element is the first destination, and so on.

Example: Source file `200KB.1` is renamed `sample1` on destination:

```shell
ascli server upload --src-type=pair ~/Documents/Samples/200KB.1 /Upload/sample1
```

#### Source directory structure on destination

This section is not specific to `ascli`: it describes `ascp` behavior.

The transfer destination is normally expected to designate a destination folder.

But there is one exception: The destination specifies the new item name when the following are met:

- There is a single source item (file or folder)
- Transfer spec `create_dir` is not set to `true` (`ascp` option `-d` not provided)
- Destination is not an existing folder
- The `dirname` of destination is an existing folder

For this reason, it is recommended to set `create_dir` to `true` for consistent behavior between single and multiple item transfers; this is the default in `ascli`.

If a simple source file list is provided (no `destination` in `paths`, that is, no `file_pair_list` provided), the destination folder is used as destination folder for each source file, and source file folder names are not preserved.

The inner structure of source items that are folders is preserved on destination.

A leading `/` on destination is ignored (relative to docroot) unless docroot is not set (relative to home).

In the following table source folder `d3` contains 2 files: `f1` and `d4/f2`.

| Source files    | Destination | Folders on Dest.  | `create_dir` | Destination Files           |
|-----------------|-----|-----|------|-----------------------------------|
| `f1`            | `d/f`       | -                 | false        | Error: `d` does not exist.  |
| `f1`            | `d/f`       | `d`               | false        | `d/f` (renamed)             |
| `f1`            | `d/f/.`     | `d`               | false        | `d/f` (renamed)             |
| `f1`            | `d/f`       | `d/f`             | false        | `d/f/f1`                    |
| `f1` `f2`       | `d`         | `d`               | false        | `d/f1` `d/f2`               |
| `d3`            | `d`         | -                 | false        | `d/f1` `d/f2` (renamed)     |
| `f1`            | `d`         | -                 | true         | `d/f1`                      |
| `f1` `f2`       | `d`         | -                 | true         | `d/f1` `d/f2`               |
| `d1/f1` `d2/f2` | `d`         | -                 | true         | `d/f1` `d/f2`               |
| `d3`            | `d`         | -                 | true         | `d/d3/f1` `d/d3/d4/f2`      |

If a file pair list is provided, then it is possible to rename or specify a different destination folder for each source (relative to the destination).

If transfer spec has a `src_base`, it has the side effect that the simple source file list is considered as a file pair list, and so the lower structure of source folders is preserved on destination.

| Source files      | Destination | `src_base` | Destination Files           |
|-------------------|-------------|------------|-----------------------------|
| `d1/d2/f2` `d1/d3/f3` | `d`     | `d1`       | `d/d2/f2` `d/d3/f3`         |

Advanced Example: Send files `./file1` and `./folder2/files2` to server (for example, `/Upload`) and keep the original file names and folders, that is, send `file1` to `/Upload/file1` and `files2` to `/Upload/folder2/files2`.

- If files are specified as `./file1 ./folder2/files2`,

  then destination will be: `/Upload/file1 /Upload/files2`

- One possibility is to specify a file pair list: `--src-type=pair file1 file1 folder2/files2 folder2/files2`
- Another possibility is to specify a source base (transfer spec parameter `src_base`): `--ts.src_base=$PWD $PWD/file1 $PWD/folder2/files2`

  The `.` path cannot be used as a source base.

- Similarly, create a temporary soft link (Linux): `ln -s . tmp_base` and use `--ts.src_base=tmp_base tmp_base/file1 tmp_base/folder2/files2`
- One can also similarly use `--sources=@ts` and specify the list of files in the `paths` field of transfer spec with both `source` and `destination` for each file.

#### Multi-session transfer

Multi session, that is, starting a transfer of a file set using multiple sessions (one `ascp` process per session) is supported on `direct` and `node` agents, not yet on connect.

- `--transfer=node`

```shell
--ts=@json:'{"multi_session":10,"multi_session_threshold":1}'
```

Multi-session is directly supported by the node daemon.

- `--transfer=direct`

```shell
--ts=@json:'{"multi_session":5,"multi_session_threshold":1,"resume_policy":"none"}'
```

> [!NOTE]
> `resume_policy` set to `attrs` may cause problems: `none` or `sparse_csum` shall be preferred.

`ascli` starts multiple `ascp` for Multi-session using `direct` agent.

When multi-session is used, one separate UDP port is used per session (refer to `ascp` manual page).

#### Content protection

Content protection (Client-Side Encryption at Rest, CSEAR) ensures that files remain encrypted while stored on the server.
With CSEAR, the client encrypts files during upload and decrypts files during download, using a passphrase known only to the users sharing the files.

- Upload: Files are encrypted on the client side before being sent to the server.
- Download: Files are decrypted on the client side as they are retrieved from the server.

At all times, files remain encrypted on the server; encryption and decryption occur exclusively on the client side.

Activating CSEAR consists of setting transfer spec parameters:

- `content_protection` : activate encryption (`encrypt` for upload) or decryption (`decrypt` for download)
- `content_protection_password` : the passphrase to be used.

Example: parameter to download a Faspex package and decrypt on the fly

```shell
--ts=@json:'{"content_protection":"decrypt","content_protection_password":"<PASSWORD>"}'
```

> [!NOTE]
> Faspex 5 requires package parameter `ear_enabled` set to `true` for CSEAR.
> In that case the transfer spec parameter `content_protection` is automatically set.
> `content_protection_password` is then required in all cases.

#### Transfer Spec Examples

- Change target rate

```shell
--ts=@json:'{"target_rate_kbps":500000}'
```

- Override the FASP SSH port to a specific TCP port:

```shell
--ts=@json:'{"ssh_port":33002}'
```

- Force HTTP fallback mode (agent `direct`; the other agents use HTTP only if FASP fails):

```shell
--ts=@json:'{"http_fallback":"force"}'
```

- Activate progress when not activated by default on server

```shell
--ts=@json:'{"precalculate_job_size":true}'
```

- Exclude the files `*.tmp`, except `keep.tmp` (the first rule that matches decides):

```shell
--ts=@json:'{"filters":[{"include":"keep.tmp"},{"exclude":"*.tmp"}]}'
```

### Transfer progress bar

File transfer operations are monitored, and a progress bar is displayed on the standard error if option `progress_bar` (`Bool`) is set to `yes` (default if the standard error is a terminal).
So, the progress bar is displayed even if the output of the command is redirected to a file.

The same progress bar is used for any type of transfer: using `ascp`, server to server, using HTTPS, and so on.

It shows the elapsed time, the percentage, the rate in megabits per second (`Mbps`, 1,000,000 bits per second, averaged over the last 5 seconds) and the estimated remaining time.
As long as the total size is not known (for example, when the job size is not pre-calculated), the transferred size is shown instead of the percentage.
For multi-session transfers, sessions are aggregated, and the number of running sessions is shown in brackets.
Files already at destination (resumed transfer) count in the progress, but not in the rate.
If the transfer fails, the progress bar stops at the reached progress, and shows `failed`.
Log lines are displayed above the progress bar.

Agent `direct` can display the native progress bar of `ascp` instead (see [`direct`](#agent-direct)).

### Scheduler

`ascli` does not include a built-in scheduler.
Automated execution should therefore rely on operating system facilities.

Two common execution modes are supported:

- Scheduled execution: run `ascli` commands periodically.

- Daemon/service mode: run `ascli` continuously as a server.

#### Creating a wrapping script

Before configuring scheduling or services, it is often useful to create a wrapper script that prepares the environment and optionally enforces execution limits.

This script may:

- Configure environment variables (PATH, Ruby, and so on)

- Enforce a maximum runtime

- Centralize command options

**Example** (Linux)

```shell
#!/bin/bash
# Load the Ruby environment if required
# Forward arguments to ascli and ensure it does not exceed 30 min execution
exec timeout 30m ascli "${@}"
```

Save as:

```shell
/home/xfer/bin/ascli_tool
```

Then, make it executable.

#### Windows: Scheduler

Windows provides the [Task Scheduler](https://docs.microsoft.com/en-us/windows/win32/taskschd/task-scheduler-start-page).

Tasks can be configured using:

- [`schtasks.exe`](https://learn.microsoft.com/en-us/windows-server/administration/windows-commands/schtasks-create)

- PowerShell module [`ScheduledTasks`](https://learn.microsoft.com/en-us/powershell/module/scheduledtasks)

- `taskschd.msc` (UI)

By default, Windows Task Scheduler prevents overlapping executions.

#### Linux: `systemd` Timer

Most modern Linux distributions use `systemd` which provides scheduling via [`timer`](https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html) units.
Define a name for the job, for example: `ascli_job` as `<NAME>` below.

1. Create the service

    `/etc/systemd/system/<NAME>.service`

    ```ini
    [Unit]
    Description=Run ascli preview scan

    [Service]
    Type=oneshot
    ExecStart=/home/xfer/bin/ascli_tool preview scan --log.type=syslog --out.level=error
    User=xfer
    Group=xfer
    ```

1. Create the timer (same base name)

    `/etc/systemd/system/<NAME>.timer`

    ```ini
    [Unit]
    Description=Hourly execution of <NAME>

    [Timer]
    OnCalendar=hourly
    AccuracySec=1min
    Persistent=true

    [Install]
    WantedBy=timers.target
    ```

1. Enable the timer

    ```shell
    sudo systemctl daemon-reload
    sudo systemctl enable --now <NAME>.timer
    ```

Check status:

```shell
systemctl status <NAME>.timer
```

```shell
systemctl list-timers | grep <NAME>
```

Run service once to test:

```shell
sudo systemctl start <NAME>.service
```

#### Linux: `cron` Scheduler

Unix-like systems also provide [`cron`](https://www.man7.org/linux/man-pages/man5/crontab.5.html).

Example of `crontab` for user `xfer`.

```shell
crontab<<EOF
0    * * * *  /home/xfer/bin/ascli_tool preview scan --log.type=syslog --out.level=error
2-59 * * * *  /home/xfer/bin/ascli_tool preview trevents --log.type=syslog --out.level=error
EOF
```

Linux also provides `anacron` for daily or hourly jobs that must run even if the system was previously offline.

> [!NOTE]
> Logging options are specified directly in the `cron` entry so command output remains visible when running the command manually.

#### macOS: `launchd`

macOS schedules jobs with [`launchd`](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/ScheduledJobs.html) (`cron` is still available, but deprecated).
A job is a property list file:

- `~/Library/LaunchAgents`: the job runs as the user, only while this user is logged in.
- `/Library/LaunchDaemons`: the job runs even if no user is logged in, as the user given by key `UserName` (file owned by `root`, mode `644`).

Define a label for the job, in reverse domain notation, for example: `com.example.ascli_job` as `<NAME>` below.

1. Create the job

    `~/Library/LaunchAgents/<NAME>.plist`

    ```xml
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
      <key>Label</key>
      <string><NAME></string>
      <key>ProgramArguments</key>
      <array>
        <string>/Users/xfer/bin/ascli_tool</string>
        <string>preview</string>
        <string>scan</string>
        <string>--out.level=error</string>
      </array>
      <key>StartInterval</key>
      <integer>3600</integer>
      <key>StandardOutPath</key>
      <string>/Users/xfer/Library/Logs/<NAME>.log</string>
      <key>StandardErrorPath</key>
      <string>/Users/xfer/Library/Logs/<NAME>.log</string>
    </dict>
    </plist>
    ```

1. Load the job

    ```shell
    plutil -lint ~/Library/LaunchAgents/<NAME>.plist
    launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/<NAME>.plist
    ```

    For a job in `/Library/LaunchDaemons`: `sudo launchctl bootstrap system /Library/LaunchDaemons/<NAME>.plist`

Check status:

```shell
launchctl print gui/$(id -u)/<NAME>
```

Run the job once to test:

```shell
launchctl kickstart gui/$(id -u)/<NAME>
```

Unload the job (before a modification of the file, then load it again):

```shell
launchctl bootout gui/$(id -u)/<NAME>
```

- `launchd` does not expand `~` and uses a minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`): give absolute paths, and use a [wrapping script](#creating-a-wrapping-script) (or key `EnvironmentVariables`) to find Ruby and `ascli`.
- `StartInterval` gives the period in seconds. To run at a given time, use `StartCalendarInterval` instead (for example `Minute` `0`: at the beginning of each hour): a run missed while the computer was asleep is executed when it wakes up.
- A job that runs continuously ([daemon mode](#running-as-system-service-daemon-mode)) uses keys `RunAtLoad` and `KeepAlive` set to `true` instead of `StartInterval`.

#### Running as system service (Daemon mode)

Some commands run continuously (for example, listening on a network port).
In this case, it is recommended to run `ascli` as a system service.

On Linux this is typically done using [`systemd`](https://systemd.io/).

For example, below `<NAME>` is `ascli_svc`.

A [wrapping script](#creating-a-wrapping-script), again, is convenient: `/usr/local/bin/start_<NAME>.sh`:

Service definition at `/etc/systemd/system/<NAME>.service`:

```ini
[Unit]
Description=My ascli daemon
After=network.target

[Service]
ExecStart=/usr/local/bin/start_<NAME>.sh
Restart=on-failure
RestartSec=15
User=xfer
# Optional, specify a working directory
# WorkingDirectory=/path/to/working/dir
# Optional, redirect output
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
```

Enable and start:

```shell
sudo systemctl daemon-reload
sudo systemctl enable --now <NAME>.service
systemctl status <NAME>.service
journalctl -u <NAME>.service
```

#### Preventing Concurrent Execution

When running scheduled jobs, it may be necessary to ensure that only one instance of `ascli` runs at a time.

This avoids situations such as:

- Multiple instances accumulating and overloading the system

- Duplicate transfers

- Duplicate `preview` outputs

##### Option: `lock`

`ascli` provides a built-in locking mechanism with the composite option `lock` (use `--lock=help` to display this schema):

| Field | Type | Description |
| ----- | ------- | -------------------------------------------------------------------------------- |
| `file` | `String` | File locked while the command runs (created if needed, not deleted): a second instance cannot lock it. Shared by containers that mount the same volume of the same host. |
| `port` | `Integer` | Local TCP port opened (`127.0.0.1`) while the command runs: a second instance cannot open it. Not shared by containers: each one has its own network. |

A plain value is the `port`, for example: `--lock=12345`.
Option `lock_port` is deprecated: use `--lock.port` (an option preset with `lock_port` still works).
At [Security Level](#security-level) `medium` and `high`, the locks are those of the configuration or of the environment (`ASCLI_LOCK`): option `lock` is refused on the command line.

If another instance holds a lock, the command is not executed: a warning is displayed, and the exit code is 0, so that a scheduler does not report an error.
The locks are released when the command ends, also if the process is killed.

- `port`: a local TCP server port is opened while the command runs. If the port is already in use, another instance holds the lock.
- `file`: the file is locked while the command runs, with the lock of the operating system (Ruby `File#flock`: `flock` on Linux and macOS, `LockFileEx` on Windows). The file is created if needed, and is not deleted at the end: another instance may have it open.

> [!NOTE]
> When using `ascli` in containers, `port` only works within the same container: each container has its own network namespace.
> Use `file`, with a file in a volume shared by the containers.
> A lock file is reliable on a local file system (also a volume shared by containers of the same host), not always on a network file system (NFS).

Example: Test `ascli` locking by running this command in two separate terminals within 30 seconds:

```shell
ascli config echo @ruby:'sleep 30' --lock.port=12345
```

- The first instance will sleep for 30 seconds.

- The second instance will exit immediately with:

```text
WARN -- : Another instance is already running (Address already in use - bind(2) for "127.0.0.1" port 12345).
```

The same with a lock file: `--lock.file=/tmp/ascli_test.lock`.

##### OS-based concurrency protection

Operating system schedulers also provide protection against overlapping runs.

- Windows Task Scheduler prevents concurrent runs by default.
- macOS `launchd` does not start a job while it is still running.
- Linux `cron` can leverage [`flock`](https://man.cx/flock%281%29) to achieve the same effect:

```shell
/usr/bin/flock -w 0 /var/cron.lock ascli ...
```

- `systemd` avoids overlaps when scheduling a `Type=oneshot` service.

```ini
[Unit]
Description=My ascli daemon
...

[Service]
ExecStart=/usr/local/bin/start_<NAME>.sh
Type=oneshot
RemainAfterExit=yes
...
```

> [!NOTE]
> Systemd timers can schedule this service and ensure no overlapping runs occur.

### "Proven&ccedil;al"

`ascp`, the underlying executable implementing Aspera file transfer using FASP, has a capability to not only access the local file system (using system's `open`,`read`,`write`,`close` primitives), but also to do the same operations on other data storage such as S3, Hadoop and others.
This mechanism is called **PVCL** (from **Proven&ccedil;al**, a restaurant located in Sophia Antipolis).
Several **PVCL** adapters are available, one is embedded in `ascp`, the others are provided in shared libraries and must be activated.

The list of supported **PVCL** adapters can be retrieved with command:

```shell
ascli config ascp info --fields=@re:'^pvcl'
```

```text
process v1
shares v1
noded v1
faux v1
file v1
stdio v1
stdio-tar v1
```

The output shows the adapters: `process`, `shares`, `noded`, `faux`, `file`, `stdio`, `stdio-tar`.

Those adapters can be used wherever a file path is used in `ascp` including configuration.
They act as a **pseudo drive**.

The simplified format is:

```shell
<ADAPTER>:///<SUB_FILE_PATH>?<ARG1>=<VAL1>&...
```

One of the adapters, used in this manual, for testing, is `faux`.
It is a pseudo file system allowing generation of file data without actual storage (on source or destination).

Other PVCL modules exist and are implemented in shared libraries.
Those libraries are available only on HSTS.
To activate a PVCL library, place the corresponding shared library in the same folder as `ascp`.

Example:

```shell
cp /opt/aspera/lib/pvcl/libpvcl_cloud.so $(ascli config ascp info --fields=root)
```

Then check available modules as shown previously (`ascp info`).

### `faux:` for testing

This adapter can be used to simulate a file or a directory.
This is a feature of `ascp`, not `ascli`.
The following is an extract of the man page of `ascp`.

To discard data at the destination, the destination argument is set to `faux://`.

> [!IMPORTANT]
> A `faux:` URL, as source or destination, is used as is only on a side where no docroot applies.
> Where a docroot applies, `ascp` builds the storage URL by prepending the docroot to the path given by the client, so a URL cannot be given:
>
> - Server side: the transfer user has a docroot, or the transfer uses an access key (its storage root plays the role of the docroot).
>   This is the case on most servers, and with `node` and `shares`.
> - Client side: no docroot applies, unless the local docroot is applied with `--ts.apply_local_docroot=true` (added automatically when the Node API starts a transfer).
>
> Then, a `faux://` destination fails with `Destination cannot be URI if docroot defined`, and a `faux:` source with `No such file or directory`.
> With `node` and `shares`, the Node API (`files/upload_setup`) first checks that the destination folder exists, so the error is `Path not found`.
>
> So, `--to-folder=faux://` works for a download, and for an upload only if the transfer user on the server has no docroot, or an empty one.
> The source and the destination can both be `faux:`, to test the network with no disk I/O on either side, when no docroot applies on either side.
>
> When a docroot applies at the destination, give a real destination folder and the `ascp` option `--no-write` (not listed by `ascp -h`), with the `direct` agent: `--transfer.ascp_args.0=--no-write`.
> The data is transferred but not written: each file is created at the destination with a size of 0.
> This works for upload and download.

To send uninitialized data in place of an actual source file, the source file is replaced with an argument of the form:

```shell
faux:///filename?filesize
```

Where:

- `filename` is the name that will be assigned to the file on the destination
- `filesize` is the number of bytes that will be sent (in decimal).

> [!NOTE]
> Characters `?` and `&` are shell special characters (wildcard and background), so `faux` file specification on command line should be protected (using quotes or `\`).
> If not, the shell may give error: `no matches found` or equivalent.

For all sizes, a suffix can be added (case-insensitive) to the size: k, m, g, t, p, e (values are powers of 2, for example, 1M is 2<sup>20</sup>, that is, 1 mebibyte, not megabyte).
The maximum allowed value is 8\*2<sup>60</sup>.
Extremely large `faux` file sizes (petabyte range and above) will likely fail due to lack of destination storage unless destination is `faux://`.

To send uninitialized data in place of a source directory, the source argument is replaced with an argument of the form:

```shell
faux:///dirname?<ARG1>=<VAL1>&...
```

Where:

- `dirname` is the folder name and can contain `/` to specify a subfolder.
- Supported arguments are:

| Name     | Type   | Description                                                    |
|----------|--------|----------------------------------------------------------------|
| count    | int    | Number of files<br/>Mandatory |
| file     | string | Basename for files<br/>Default: `file` |
| size     | int    | Size of first file.<br/>Default: 0 |
| inc      | int    | Increment applied to determine next file size<br/>Default: 0 |
| seq      | enum   | Sequence in determining next file size<br/>Values: `random`, `sequential`<br/>Default: `sequential` |
| buf_init | enum   | How source data is initialized<br/>Option `none` is not allowed for downloads.<br/>Values:`none`, `zero`, `random`<br/>Default:`zero` |

The sequence parameter is applied as follows:

- If `seq` is `random` then each file size is:

  - `size +/- (inc * rand())`
  - Where rand is a random number between 0 and 1
  - File size must not be negative; `inc` is set to `size` if it is greater than `size`.
  - Similarly, overall file size must be less than 8\*2<sup>60</sup>.
  If size + inc is greater, inc will be reduced to limit size + inc to 7\*2<sup>60</sup>.

- If `seq` is `sequential` then each file size is:

  - `size + ((file_index - 1) * inc)`
  - Where first file is index 1
  - So file1 is `size` bytes, file2 is `size + inc` bytes, file3 is `size + inc * 2` bytes, and so on
  - As with `random`, `inc` will be adjusted if `size + (count * inc)` is not less than 8\*2<sup>60</sup>.

Filenames generated are of the form: `<FILE>_<00000 ... count>_<FILESIZE>`

Examples:

- Upload 20 gibibytes of generated data to file `myfile` in directory `/Upload`

```shell
ascli server upload faux:///myfile\?20g --to-folder=/Upload
```

- Upload a file /tmp/sample but do not save results to disk (the transfer user has no docroot on the server)

```shell
ascli server upload /tmp/sample --to-folder=faux://
```

- Upload 1 gibibyte of generated data and discard it at the destination: network only, no disk I/O on either side (the transfer user has no docroot on the server)

```shell
ascli server upload 'faux:///myfile?1g' --to-folder=faux://
```

- Upload 1 gibibyte of generated data to `/Upload` without writing it to disk on the server, also when the transfer user has a docroot (file `myfile` is created with size 0)

```shell
ascli server upload 'faux:///myfile?1g' --to-folder=/Upload --transfer.ascp_args.0=--no-write
```

- Download file `/Upload/myfile` but do not save it on the local disk

```shell
ascli server download /Upload/myfile --to-folder=faux://
```

- Upload a faux directory `mydir` containing 1 million files, sequentially with sizes ranging from 0 to 2 Mebibyte - 2 bytes, with the base name of each file being `testfile` to /Upload

```shell
ascli server upload "faux:///mydir?file=testfile&count=1m&size=0&inc=2&seq=sequential" --to-folder=/Upload
```

- Upload a faux directory `mydir` containing 1000 files, of size 1 byte, with the base name of each file being `testfile` to /Upload

```shell
ascli server upload "faux:///mydir?file=testfile&count=1000&size=1" --to-folder=/Upload
```

### `file:` for growing files

A growing file is a file that another program is still writing during the transfer, for example a live recording, a log file, or a stream capture.
The built-in `file` PVCL adapter of `ascp` transfers such a file: `ascp` sends the data as the file grows, and completes the transfer when the file stops changing.
This is a feature of `ascp`, not `ascli`.

For more information, see the [HSTS `ascp` command reference](https://www.ibm.com/docs/en/ahts/4.4.x?topic=line-ascp-command-reference).

#### Syntax of the `file:` URI

To transfer a growing file, specify the source file as a `file:` URI that contains the `grow` parameter:

```shell
file:///<PATH>?grow=<WAIT_TIME>[&<PARAMETER>=<VALUE>...]
```

The path of the file follows the prefix `file:///`:

| Path     | Example URI                        | File                             |
|----------|------------------------------------|----------------------------------|
| Relative | `file:///live.log?grow=60`         | `live.log` in the current folder |
| Absolute | `file:////var/log/app.log?grow=60` | `/var/log/app.log`               |

An absolute path starts with `/`, so the URI of an absolute path contains four slashes.

The URI supports the following parameters:

| Parameter       | Description |
|-----------------|----------------------------------------------------------------|
| `grow`          | Wait time, in seconds: the transfer completes when the file does not change during this time.<br/>Required.<br/>If the value is not a number, for example `grow=default`, the wait time is 10 seconds. |
| `wait_start`    | Start of the wait time:<br/>- `mtime`: the last modification time of the file.<br/>- `null_read`: the time when `ascp` reaches the end of the file, that is, when a read of the file returns no data.<br/>Default: `mtime` |
| `confirm_stop`  | If `true`, the program that writes the file confirms the end of the file. See [Confirming the end of a growing file](#confirming-the-end-of-a-growing-file).<br/>Ignored if `wait_start` is `null_read`.<br/>Default: `false` |
| `max_grow_size` | Maximum size of the file, in bytes.<br/>Accepts the suffixes `k`, `m`, `g`, `t`, `p`, and `e` (powers of 1024).<br/>Default: 2<sup>63</sup> - 1 bytes, or the maximum file size of the file system if lower. |

> [!IMPORTANT]
> The growing file must be on a native file system, that is, a file system that the operating system accesses directly.

> [!TIP]
> On the command line, enclose the URI in single quotes: the characters `?` and `&` have a special meaning for the shell.

#### Completion of the transfer

`ascp` sends the data as the program writes it.
When `ascp` has sent all the data that the file contains, it starts to count the wait time.
If the file grows during the wait time, `ascp` sends the new data and starts to count the wait time again.
When the wait time ends without a change to the file, the transfer completes.

As a result:

- The command completes after the wait time that follows the last write.
  For example, with `grow=120`, the command completes about 2 minutes after the program stops writing.
- If the program pauses for longer than the wait time, the transfer completes before the end of the file, and the destination file is incomplete.
  Set a wait time that is longer than the longest pause of the program.

To complete the transfer without waiting, use `confirm_stop`.

#### Confirming the end of a growing file

With `confirm_stop=true`, the program that writes the file signals the end of the file, so the transfer does not wait.

1. Start the transfer with `confirm_stop=true` and a wait time that is longer than the longest pause of the program:

   ```shell
   ascli server upload live.log --ts.source_root='file:///?grow=600&confirm_stop=true' --to-folder=/Upload
   ```

2. When the program finishes writing the file, set the modification time of the file to a time earlier than the wait time.
   For example:

   ```shell
   touch -t 200001010000 live.log
   ```

   The transfer completes immediately.

> [!IMPORTANT]
> With `confirm_stop=true`, if the wait time ends before the program sets the modification time, `ascp` considers the file invalid and the transfer fails.

To report an error in the file, with or without `confirm_stop`, the program sets the modification time of the file to 0, that is, `1970-01-01 00:00:00 UTC`.
`ascp` then fails the transfer of the file.
For example:

```shell
TZ=UTC touch -t 197001010000 live.log
```

#### Uploading a growing file

`ascp` activates the growing file mode only if it finds the `grow` parameter in one of the following locations:

- The first source on its command line.
- The source prefix: `ascp` option `--source-prefix`, set by transfer spec parameter `source_root`.
- The docroot of the transfer user, on the server.

`ascp` does not look for the `grow` parameter in a file list.
By default, the [`direct`](#agent-direct) agent provides the sources to `ascp` in a file list.
As a result, if you specify a `file:` URI as a source with the default options, the transfer fails with the error `Session initiation failed, fail to set pvcl`.

Use one of the following methods.
The examples use the [`direct`](#agent-direct) agent.

- **Set the URI as source prefix** (recommended)

  Set transfer spec parameter `source_root` to a `file:` URI that contains the folder of the files and the parameters.
  Specify the sources as paths relative to this folder.
  `ascp` inserts each source path before the parameters: for example, `file:////var/log?grow=120` and `app.log` give `file:////var/log/app.log?grow=120`.
  All the files of the transfer use the same parameters.

  To upload `live.log` from the current folder:

  ```shell
  ascli server upload live.log --ts.source_root='file:///?grow=120' --to-folder=/Upload
  ```

  To upload `/var/log/app.log`:

  ```shell
  ascli server upload app.log --ts.source_root='file:////var/log?grow=120' --to-folder=/Upload
  ```

- **Set the URI as source on the command line**

  Set transfer parameter `file_list` to `false`, so that `ascli` places the source on the `ascp` command line instead of in a file list.
  Use this method for a single file.

  ```shell
  ascli server upload 'file:///live.log?grow=120' --to-folder=/Upload --transfer.file_list=false
  ```

> [!TIP]
> To display the native progress bar of `ascp` instead of the progress bar of `ascli`, add `--transfer.quiet=false`.

#### Downloading a growing file

For a download, the growing file is on the server.
The transfer user on the server usually has a docroot, and the server does not resolve a `file:` URI from the client in this docroot: the transfer fails with the error `No such file or directory`.
Instead, the server administrator sets the parameters in the docroot of the transfer user.
For example, on the server:

```shell
asconfigurator -x 'set_user_data;user_name,xfer_live;absolute,file:////data/live?grow=120'
```

Then, the client downloads the file with a path relative to the docroot, as for any other file:

```shell
ascli server download live.log --to-folder=.
```

All the transfers of this user are then growing file transfers, so use a dedicated transfer user.
This method also applies to transfers that use a token, for example with the Node API or Aspera on Cloud: for a download with a token, `ascp` does not accept a `file:` URI as source prefix.

If the transfer user has no docroot and the transfer does not use a token, you can also use the upload methods, with absolute paths on the server.

### Usage

```text
ascli -h
NAME
        ascli -- a command line tool for Aspera Applications (v4.32.0.pre)

SYNOPSIS
        ascli [GLOBAL_OPTIONS] <command> [OPTIONS] [ARGS]

DESCRIPTION
        Use Aspera application to perform operations on command line.
        Documentation and examples: https://rubygems.org/gems/aspera-cli
        execute: ascli conf doc
        or visit: https://ibm.biz/ascli-doc
        source repo: https://github.com/IBM/aspera-cli
        AI assistants: ascli config commands, https://ibm.github.io/aspera-cli/llms.txt

ENVIRONMENT VARIABLES
        Any option can be set as an environment variable, refer to the manual

COMMANDS
        To list first level commands, execute: ascli
        Note that commands can be written shortened (provided it is unique).

OPTIONS
        Options begin with a '-' (minus), and value is provided on command line.
        A key of an option of type HASH is set with --<option>.<key>=<value>, e.g. --out.query=<EXPRESSION>.
        Its keys are shown with --<option>=help, and most of them are listed below the option.
        Special values are supported beginning with special prefix @pfx:, where pfx is one of:
        val, base64, csvt, date, env, file, uri, json, lines, list, none, path, re, ruby, s, secret, stdin, yaml, zlib, extend, preset, vault
        Durations: a number of seconds, or with units w, d, h, m, s, ms, us (e.g. 1h30m), or 1d 02:00:00
        Dates: @date:<DATE> gives <DATE> in UTC, ISO 8601. <DATE> is a date (e.g. 2026-11-27 10:00:00),
        or now, today, yesterday, tomorrow, optionally followed by -<DURATION> or +<DURATION> (e.g. now-24h)

ARGS
        Some commands require mandatory arguments, e.g. a path.

EXIT STATUS
        0    Success
        1    Other error
        2    Command line error: unknown command or option, invalid or missing argument
        3    Authentication or authorization failure: SSH, HTTP 401 or 403, OAuth grant
        4    Resource not found, or several resources match the identifier, HTTP 404
        5    Transfer failure
        6    Network or TLS failure: name resolution, connection, timeout, certificate
        7    Other error returned by a remote API
        130  Interrupted by user (Ctrl-C)

OPTIONS: global
    --out=HASH                                  Output rendering options
      --out.format=ENUM                         Output format
      --out.level=info|data|error               Output verbosity level (which information to display)
      --out.file=VALUE                          Destination file for results (use `-` for stdout)
      --out.fields=VALUE                        Comma-separated list of fields to display, or a special value: `ALL` for all fields, `DEF` for default fields
      --out.select=VALUE                        Select only matching items from a list: `Hash` of field/value, or Ruby lambda (`@ruby:`) returning `true` for items to keep
      --out.query=VALUE                         JMESPath expression (or Ruby lambda) applied to the result, before `select` and `fields`
      --out.table=HASH                          Terminal table rendering options
      --out.flat=yes|no                         Display deep hash values as additional top-level keys
      --out.secrets=yes|no                      Show secrets in command output
      --out.colors=yes|no                       Use ANSI colors and styles in terminal output and logs
      --out.utf8=yes|no                         Use Unicode characters in terminal output (e.g. table borders, check marks, hidden secrets), else ASCII replacements
      --out.img=HASH                            Options for displaying images and thumbnails in the terminal
    --format=ENUM                               Output format (also: --out.format)
    --fields=LIST                               Comma separated list of: fields, or ALL, or DEF (also: --out.fields)
    --select=HASH                               Select only some items in lists: column, value (also: --out.select)
-h, --help                                      Show this message
    --show-config                               Display parameters used for the provided action
-v, --version                                   Display version
    --ui=HASH                                   User interface
      --ui.mode=ENUM                            Where URLs are opened and secrets are entered, terminal or browser
      --ui.web_auth=port|paste                  How the result of a web login (`--auth=web`, SSO) is received
      --ui.hidden_silent=yes|no                 Secrets typed or pasted on a terminal are read without any feedback (no echo, no mark), as `getpass`
      --ui.command=LIST                         Command that opens a URL, instead of the system default
      --ui.interactive=yes|no                   Ask the user for missing mandatory options and arguments (e.g. a password), instead of failing
      --ui.ask_optional=yes|no                  With `interactive`: also ask for optional options that are not set
    --invalid-characters=VALUE                  Replacement character and invalid filename characters
    --log-level=ENUM                            Log level (also: --log.level)
    --log=HASH                                  Logging options
      --log.level=ENUM                          Minimum log level displayed
      --log.type=stderr|stdout|syslog           Log output destination
      --log.format=default|caller|standard      Log line formatter
      --log.secrets=yes|no                      Show passwords and secrets in logs
    --security=HASH                             Security restrictions
      --security.level=low|medium|high          Restriction of the access to local resources
      --security.allowed_paths=LIST             With level `medium`: files and folders that `@file:` can read
      --security.writable_paths=LIST            With levels `medium` and `high`: folders where files can be written (downloaded files, results of `config download`), none by default
    --lock=HASH                                 Prevent dual execution of a command, e.g. in cron
      --lock.port=INT                           Local TCP port opened (`127.0.0.1`) while the command runs: a second instance cannot open it
      --lock.file=VALUE                         File locked while the command runs (created if needed, not deleted): a second instance cannot lock it
    --once-only=yes|no                          Process only new items (some commands)
    --dry-run=yes|no                            Do not perform changes, only show what would be done
    --temp=HASH                                 Temporary files
      --temp.folder=VALUE                       Folder for temporary files, e.g. certificate for WSS transfers, logs of `transferd`
      --temp.clean=yes|no                       Delete temporary files created by the command when it ends
      --temp.expiry=VALUE                       Age after which file lists of `ascp` left by previous commands (e.g. interrupted) are deleted, when a command starts
    --pid-file=VALUE                            Write process identifier to file, delete on exit
    --parser=none|json|ruby|yaml                Default parser for structured parameters and options
    --home=VALUE                                Home folder for tool
    --config-file=VALUE                         Path to YAML file with preset configuration (DEF: config.yaml in folder of option home, @none: no configuration file)
-N, --no-default                                Do not load the default presets (section default): global and of plugin
    --secret=VALUE                              Secret for access keys
    --vault=HASH                                Secret vault configuration
    --vault-password=VALUE                      Vault password
    --progress-bar=yes|no                       Display progress bar
    --sql=VALUE                                 SQL suffix appended to sqlite3 queries for admin subcommands (e.g. WHERE clause)
    --ascp-logs=HASH                            Ascp: log analysis
      --ascp-logs.period=INT                    Snapshot period, in minutes
      --ascp-logs.zero_bytes=yes|no             Include sessions without transferred bytes
      --ascp-logs.mtu=INT                       MTU, when not found in logs
      --ascp-logs.resolve=yes|no                Resolve peer addresses to host names
      --ascp-logs.timezone=VALUE                Time zone of the log lines (`UTC` or `+HH:MM`), to read a log from another time zone
      --ascp-logs.health_minutes=INT            Window in minutes to report transfer errors and low efficiency
      --ascp-logs.remote_max_size=INT           Maximum total size in bytes of the log files read from a server (`server logs`)
      --ascp-logs.thresholds=HASH               Diagnostic thresholds
-P, --preset=VALUE                              Load the named option preset from current config file
    --version-check-days=INT                    Period in days to check new version (zero to disable)
    --plugin=HASH                               Plugins: folders where they are looked up, and markets
      --plugin.folder=VALUE                     Folders where additional plugins are looked up: a plugin of a folder later in the list has priority over one of the same name of a folder before it, and of the gem
      --plugin.market=HASH                      Markets of plugins, by name (lower case letters, digits, `_`): Git repositories of a GitHub host, folders, or archives (packs)
    --sdk=HASH                                  Transfer SDK: where `ascp` and `transferd` are installed from, and where they are
      --sdk.url=VALUE                           URL of the archive of the Transfer SDK to install, e.g. `file:///<PATH>` for an air-gapped installation
      --sdk.locations=VALUE                     URLs of the list of archives of the Transfer SDK, for each version and platform, tried in order
      --sdk.folder=VALUE                        Folder of the Transfer SDK (`ascp`, `transferd`, keys, `aspera.conf`): where it is installed, and where `ascp` is found
    --smtp=HASH                                 SMTP email server configuration
      --smtp.server=VALUE                       SMTP server address
      --smtp.tls=yes|no                         Enable `STARTTLS` (port 587)
      --smtp.ssl=yes|no                         Enable `TLS/SSL` (port 465)
      --smtp.port=INT                           Port for the SMTP service
      --smtp.domain=VALUE                       Email domain of the user
      --smtp.username=VALUE                     User to authenticate on the SMTP server
      --smtp.password=VALUE                     Password for the above `username`
      --smtp.auth=login|plain|cram_md5|xoauth2  Login method of `username` on the SMTP server: with `password`, or with an OAuth token for `xoauth2` (see `oauth`)
      --smtp.oauth=HASH                         For `auth` `xoauth2`: parameters of the OAuth token creator
      --smtp.from_email=VALUE                   Sender address (used in `From:` header and as reply-to)
      --smtp.from_name=VALUE                    Display name of the sender
    --notify=HASH                               Email notifications, sent with the server of option `smtp`: status of transfers, events of some commands (e.g. `aoc admin analytics transfers`)
      --notify.to=VALUE                         Recipient of notifications
      --notify.template=VALUE                   ERB template of the email, with its headers, instead of the default template of the command
    --cache-tokens=yes|no                       Save and reuse OAuth tokens
    --expand-mounts=yes|no                      Commands: list commands of sub-trees provided by another plugin
    --tls=HASH                                  Validation of the certificates of servers (TLS): for REST calls and HTTP Gateway, and for transfers of `ascp` over WSS (agent `direct`)
      --tls.insecure=yes|no                     Do not validate any certificate
      --tls.ignore=VALUE                        URLs whose certificate is not validated, e.g. `https://<ADDRESS>:<PORT>`: only the address and the port are used
      --tls.warn=yes|no                         Warn when a certificate is not validated (once for each address and port)
      --tls.trusted_certs=VALUE                 Trusted certificates, instead of the default store of the system
    --http=HASH                                 HTTP/S connection parameters for REST calls and HTTP Gateway (not `ascp` WSS)
      --http.read_timeout=VALUE                 Maximum time in seconds to wait for data to be read from the server
      --http.write_timeout=VALUE                Maximum time in seconds to wait for data to be written to the server
      --http.open_timeout=VALUE                 Maximum time in seconds to wait for a connection to be established
      --http.keep_alive_timeout=VALUE           Maximum time in seconds to keep an idle persistent connection open
      --http.ssl_options=LIST                   List of OpenSSL option flags to set on the HTTP session (e.g. `IGNORE_UNEXPECTED_EOF`), or integer that replaces all flags
      --http.proxy=HASH                         Proxy of the HTTP/S connections, by URL or PAC script, and its credentials
      --http.proxy.url=VALUE                    URL of the proxy, without credentials (see `username` and `password`), e.g. `http://proxy.example.com:3128`
      --http.proxy.pac=VALUE                    Proxy auto-configuration script (PAC), JavaScript code with function `FindProxyForURL`
      --http.proxy.username=VALUE               User name for the proxy (`url`, or the one returned by `pac`)
      --http.proxy.password=VALUE               Password for the proxy (`url`, or the one returned by `pac`)
      --http.ca_file=VALUE                      File with the CA certificates that verify the certificate of the server (HTTPS)
      --http.verify_mode=VALUE                  OpenSSL verify mode of the server certificate, e.g. `none` to disable validation
      --http.user_agent=VALUE                   Value sent in the `User-Agent` HTTP request header
      --http.download_partial_suffix=VALUE      File suffix appended to the target filename while a download is in progress, without folder separator
      --http.retry_on_error=yes|no              Retry the request on any HTTP error response or network error (e.g. no response in `read_timeout` for a method not in `retry_on_timeout`)
      --http.retry_on_timeout=VALUE             Retry the request on connection timeout, and on no response in `read_timeout` if its HTTP method is in the list
      --http.retry_on_unavailable=yes|no        Retry the request on HTTP 503 Service Unavailable
      --http.retry_on_rate_limit=yes|no         Retry the request on HTTP 429 Too Many Requests, after the delay given by the server (`Retry-After`)
      --http.retry_max=INT                      Maximum number of retry attempts
      --http.retry_sleep=VALUE                  Delay in seconds between retry attempts, unless the server gives one (`Retry-After`)
      --http.token_cache_max_age=VALUE          Age after which a cached OAuth token is discarded, when the end of its validity is not known
      --http.token_refresh_threshold=VALUE      Remaining token lifetime in seconds below which the token is proactively refreshed
      --http.token_refresh_max_age=VALUE        Age in seconds (since it was obtained) above which the token is proactively refreshed, `0` for no limit
      --http.jwt_accepted_offset_sec=VALUE      Tolerance of clock difference with the server: a generated JWT is valid since this duration in the past (`nbf`)
      --http.jwt_expiry_offset_sec=VALUE        Validity of a generated JWT, used to request a token
    --query=HASH                                Query parameters sent to the API by some commands (list/delete), not a filter of the output (see --out.query)
    --bulk=yes|no                               Bulk operation (only some)
    --bfail=yes|no                              Bulk operation error handling
    --poll=HASH                                 Repeat a read-only command
      --poll.interval=VALUE                     Time to wait after a run, before the next one
      --poll.max=INT                            Maximum number of runs
      --poll.timeout=VALUE                      Maximum time since the start of the first run
      --poll.until=VALUE                        JMESPath expression: polling stops when it is true
      --poll.show=change|each|last              Which results are displayed
      --poll.errors=fail|retry                  What an error of a run does (e.g. an API error, an entity not found yet)
    --ts=HASH                                   Override transfer spec values (parameters: --ts=help, or the manual)
    --to-folder=VALUE                           Destination folder for transferred files
    --sources=VALUE                             How list of transferred files is provided (@args,@ts,Array)
    --src-type=list|pair                        Type of file list
    --transfer=HASH                             Transfer agent type, or agent parameters with optional agent key
      --transfer.agent=VALUE                    Name of the transfer agent
      --transfer.asynchronous=yes|no            Return after the start of the transfer, with the identifier of the job, instead of waiting for its end (see `config agents jobs`)

PLUGINS
    alee            Aspera License Entitlement Engine
    aoc             Aspera on Cloud
    ats             Aspera Transfer Service
    console         Console
    cos             IBM Cloud Object Storage
    faspex5         Faspex v5
    faspio          faspio Gateway
    httpgw          HTTP Gateway
    mcp             Model Context Protocol Server
    node            HSTS Node API
    orchestrator    Orchestrator
    preview         Preview
    server          HSTS Fasp/SSH
    shares          Shares
    transferd       Transfer Daemon


```

### Bulk creation and deletion of resources

Bulk creation and deletion of resources are possible using option `bulk` (`yes`,`no`(default)).
In that case, the operation expects an `Array` of `Hash` instead of a simple `Hash` using the [Extended Value](#extended-value-syntax) syntax.
This option is available only for some resources: if you need it, try and see if the entities you create or delete support this option.

### Plugins

`ascli` uses a plugin mechanism.
The first level command (just after `ascli` on the command line) is the name of the concerned plugin which will execute the command.
Each plugin usually represents commands sent to a specific application.
Available plugins can be found using command:

```shell
ascli config plugins list
```

```text
╭────────┬─────────┬─────────┬────────┬───────────┬────────┬────────╮
│ plugin │ version │ source  │ market │ status    │ detect │ wizard │
╞════════╪═════════╪═════════╪════════╪═══════════╪════════╪════════╡
│ node   │ <null>  │ builtin │ <null> │ available │ ✓      │ ✓      │
│ shares │ <null>  │ builtin │ <null> │ available │ ✓      │ ✓      │
│ slack  │ 1.0.0   │ market  │ public │ available │        │        │
│ my_app │ 1.0.0   │ local   │ <null> │ available │        │        │
...
╰────────┴─────────┴─────────┴────────┴───────────┴────────┴────────╯
```

- Column `source` tells how the plugin is managed: `builtin` for a plugin of the gem, `market` for a plugin installed from a market (see [Plugin markets](#plugin-markets): `update`, `verify` and `uninstall` apply to it only), and `local` for another plugin of a folder of option `plugin.folder` (e.g. a clone of a market, updated with `git`).
- Column `market` is the market of the plugin: for a plugin installed from a market, the name of the market declared in option `plugin.market` when it was installed; for a local plugin, the `name` in the index `market.yaml` of its plugin folder, if the folder is a clone of a market (the name the market gives itself, normally the one it is declared with); empty for a plugin of the gem.
- Column `version` is the version of a bundle released apart from the gem (field `version` of its manifest).
- Column `status` is `available`, or the reason why the plugin cannot be used (e.g. `missing gem <gem>`).
- A plugin of a folder of option `plugin.folder` replaces a plugin of the same name of a folder with less priority, or of the gem: the plugin replaced is also listed, with status `replaced by <FOLDER>`.
- Bundles of a plugin folder without commands (e.g. a dependency of other plugins) are listed too.
- The path of each plugin is shown with `--fields=DEF,path`. Only the built-in plugins: `--select.source=builtin`; the plugins of a market: `--select.market=<MARKET>`.

Details of one plugin (source, version, form, capabilities, dependencies, gems, security level):

```shell
ascli config plugins show node
```

Most plugins will take the URL option: `url` to identify their location.

REST APIs of Aspera legacy applications (Aspera Node, Shares, Console, Orchestrator) use simple username/password authentication: HTTP Basic Authentication using options: `username` and `password`.

Aspera on Cloud and Faspex 5 rely on OAuth.

Plugins are looked up in the folder of the gem (built-in plugins), and in the folders of option `plugin`, key `folder` (list):

- By default (`DEF`): folder `plugins` of the configuration folder (option `home`).
- Folders given replace the default, which can still be included with the special value `DEF`: `--plugin.folder=@json:["DEF","<FOLDER>"]`. A plugin of a folder later in the list has priority over one of the same name.
- A single folder can be given as a string: `--plugin.folder=<FOLDER>`.
- `--plugin.folder=@json:[]`: no folder other than the one of the gem.
- Option `plugin_folder` is deprecated: its value is used as key `folder` of option `plugin`, when it is not set (e.g. option `plugin_folder` in a preset, and `--plugin.folder` on the command line: the latter is used).
- Permissions (not on Windows), as `ssh` checks the files of keys: a folder of option `plugin.folder` that the group or others can write, or that another user than the current one or `root` owns, is not used, with a warning. The same for a plugin in it (its file, or the folder of a bundle and all its content): the plugin is unavailable (status of `config plugins list`). The message gives the command to fix it, e.g. `chmod -R go-w <FOLDER>`.
- Gems of plugins (field `gems` of a manifest): folder `gems/<RUBY_ABI>` of the configuration folder (e.g. `~/.aspera/ascli/gems/3.4.0`, one folder for each version of Ruby, as for native extensions), added to the gem path at start, at security level `low` (as the plugins of option `plugin.folder`), with the same check of permissions. A missing gem gives the command that installs it there, with the Ruby that runs `ascli`, e.g. `/usr/bin/ruby /usr/bin/gem install --install-dir ~/.aspera/ascli/gems/3.4.0 <GEM>`. This works with the portable packages and the container (keep the configuration folder in a volume). With Bundler, only the gems of the `Gemfile` can be loaded.

The folders of option `plugin.folder` (with the markets: key `market`):

```shell
ascli --show-config --fields=plugin
```

You can create the skeleton of a new plugin, a bundle (see [Writing a plugin bundle](#writing-a-plugin-bundle)) with its manifest, its commands and a spec, like this (in folder `plugins` of the configuration folder without folder argument; an existing folder is refused):

```shell
ascli config plugins create foo .
```

```text
Created ./foo: plugin.yaml, commands.rb, spec/foo_spec.rb
```

```shell
ascli --plugin.folder=. foo example
```

The spec runs the command `example` of the plugin with the test kit of the gem (`aspera/cli/test_kit`, with RSpec): `rspec foo/spec`.

#### Writing a plugin

A plugin is, in a plugin folder (option `plugin.folder`, by default folder `plugins` of the configuration folder), either a Ruby file (this section), or a folder with a manifest, for a plugin with several files, a transfer agent or schemas (see [Writing a plugin bundle](#writing-a-plugin-bundle)).

- **Name**: the file name is the plugin name, which is the first command, e.g. file `my_app.rb` for command `my_app`.
  The file defines class `Aspera::Cli::Plugins::<Class>`, the name in CamelCase (`MyApp`), subclass of `Base` (`aspera/cli/plugins/base`).
  For common options, the class includes one of these modules (`include <Module>`):
  - `BasicAuth` (`aspera/cli/plugins/basic_auth`): options `url`, `username`, `password`, method `basic_auth_api` returns a REST client with HTTP Basic authentication.
  - `Oauth` (`aspera/cli/plugins/oauth`): options of `BasicAuth`, and `auth` (default `jwt`), `client_id`, `client_secret`, `redirect_uri`, `private_key`, `passphrase`.
  The description of these options is generic: `describe_option :url, 'URL of My App, e.g. https://myapp.example.com'` gives the plugin its own, shown by `--help` and `config options`.
- **Requires**: the plugin requires the files of the gem that it uses, e.g. `require 'aspera/cli/plugins/base'` (the `lib` folder of the gem is in the Ruby load path).
  Built-in plugins load only what they use: a class or module of the gem (for example `Plugins::Oauth`, `Rest::Client`) may not be loaded yet when the plugin is read (`NameError: uninitialized constant`).
- **Options**: `option :<name>, description: '...'` (optional: `default:`, `allowed:` a type or a list of values), value read with `options.get_option(:<name>)` (`mandatory: true` to require it).
  `use_options <Module>` adds the options of a module, e.g. `use_options OauthWebOptions` (`client_id`, `client_secret`, `redirect_uri`) for the OAuth web flow only, without the other options of `Oauth`.
  In the help, the options of `use_options` and of an included module (`BasicAuth`, `Oauth`) are listed in the order of these lines in the class.
  The options of a run share one name space: an option that `ascli` also declares (`ascli -h`), or a plugin mounted on the plugin, must have the same definition (type, allowed values, default, schema, security level), else the plugin cannot be loaded: `config plugins list` gives the reason. The description can differ.
- **Commands**: `command :<name>, description: '...'`, inside `commands_under :<name> do ... end` for sub-commands.
  Positional arguments: `arguments: [{name: :<name>, description: '...'}]` (optional: `mandatory: false`, `default:`, `type: Hash`, `multiple: true`).
  An argument that is a local path adds `complete: :file` (or `:folder`) for shell completion, and then `access:` so the path is checked against the [Security Level](#security-level): `:read` (the command reads it), `:write` (the command writes it), or `:none` (not a local path read or written by `ascli`, for example a remote path, or a path given to another program).
  With `access: :read`, `stdin: true` makes `-` (and `@stdin:stream`) the standard input, read by the action: the action receives an `Aspera::StandardInput` (`read` gives the content, `to_s` is `-`) instead of a path (refused in MCP server mode); without it, `-` is a path like any other.
  `read_only: true` for a command that changes nothing (allowed with option `poll`).
- **Actions**: the method `action_<command path>`, e.g. `action_item_show` for `item show`, receives the arguments as keyword arguments (and `**` for others).
  It returns a result, displayed according to option `format`: `Result::SingleObject.new(<Hash>)`, `Result::ObjectList.new(<Array of Hash>)`, `Result::Status.new('<text>')`, `Result::Nothing.new`.
- **REST**: `Rest::Client.new(base_url:, auth:)` (`aspera/rest`), methods `read`, `create`, `update`, `delete` (JSON), and `call` for other cases:
  - `auth`: `{type: :basic, username:, password:}`, or `{type: :oauth2, grant_method: :web, client_id:, ...}` (see `lib/aspera/oauth/client`).
    Parameters `path_authorize` and `path_token` are paths from `base_url`, or absolute URLs, when the token is created on another host than the authorization page.
    Parameter `token_field` is the field of the token in the answer (default `access_token`), or a dot-separated path of a nested field, e.g. `authed_user.access_token` for a Slack user token.
  - `pace`: minimum seconds between the starts of two requests to the host of `base_url`, for all the clients of the process with a pace, e.g. for a site used with the session of a user: `Rest::Client.new(base_url:, pace: options.get_option(:pace))`, with an option `pace` of the plugin (`option :pace, allowed: Float, default: 1.0`).
    HTTP 429 is retried by the client (see `retry_on_rate_limit` in [HTTP socket parameters](#http-socket-parameters)).
  - Raw body, e.g. binary, sent as is: `call(operation: 'PUT', body: <String or IO>, headers: {'Content-Type' => '<MIME_TYPE>'})`.
    An `IO` (e.g. `File.open(path, 'rb')`) is streamed from its current position, without loading the file in memory.
- **Errors**: raise `Cli::BadArgument` (wrong argument or option) or `Cli::Error`.
  For any other error, the location in the plugin (file and line) is logged at level `info`.
- **Security**: a plugin is code: plugins from other folders than the gem are loaded at [Security Level](#security-level) `low` only.

Example: plugin `my_app` for a REST API with Basic authentication: `my_app info`, `my_app item list`, `my_app item show <ID>`.

```ruby
# Plugin `my_app`, file `my_app.rb` in a plugin folder, class `MyApp`
# Files of the gem used by the plugin (its `lib` folder is in the load path)
require 'aspera/cli/plugins/basic_auth'

module Aspera
  module Cli
    module Plugins
      class MyApp < Base
        # Options `url`, `username` and `password`, method `basic_auth_api`
        include BasicAuth

        application_name 'My Application'
        option :page_size, description: 'Number of items per page', allowed: Integer, default: 100

        command :info, description: 'Show application information', read_only: true
        commands_under :item, description: 'Manage items' do
          command :list, description: 'List items', read_only: true
          command :show, description: 'Show an item', arguments: [{name: :id, description: 'Item identifier'}], read_only: true
        end

        # Command `info`
        def action_info(**) = Result::SingleObject.new(api.read('info'))

        # Command `item list`
        def action_item_list(**) = Result::ObjectList.new(api.read('items', {limit: options.get_option(:page_size)}))

        # Command `item show <ID>`, with arguments as keyword arguments
        def action_item_show(id:, **) = Result::SingleObject.new(api.read("items/#{id}"))

        private

        # REST client of the application, with Basic authentication
        def api = @api ||= basic_auth_api
      end
    end
  end
end
```

```shell
ascli --plugin.folder=<FOLDER> my_app item list --url=https://app.example.com/api --username=<USERNAME> --password=<PASSWORD> --page-size=10
```

#### Writing a plugin bundle

A bundle is a folder `<name>/` of a plugin folder, with a manifest `plugin.yaml`: the built-in plugins (`aoc`, `node`, `transferd`, ...) are bundles, in `lib/aspera/plugins/<name>/` of the gem.
A single file stays the simplest form, for a plugin that has commands only.
A plugin outside the gem uses only the public plugin API of `ascli`, with its own version: see [Plugin API](PLUGIN_API.md) (elements, rules of the version, test kit).
The manifest is data: reading it never runs code of the bundle, and `config plugins list` and `config plugins show <NAME>` show the plugin, also when it is unavailable (invalid manifest, missing dependency), with the reason.

```text
<PLUGIN_FOLDER>/my_app/
  plugin.yaml     manifest
  commands.rb     class Aspera::Plugins::MyApp::Commands: top level command `my_app`
  <other>.rb      other files, declared in the manifest if the manifest loads them
  schemas/        schemas (JSON or YAML), declared in the manifest
```

- **Names**: the name of the folder is the name of the plugin, and the field `name` of the manifest: lower case letters, digits and `_`, starting with a letter.
  A file `<file>.rb` of the bundle defines the constant `Aspera::Plugins::<Name>::<Const>`, where `<Name>` is the name in CamelCase (`MyApp`): `commands.rb` defines `Commands`, a subclass of `Cli::Plugins::Base`, as a single file, with `include Cli::Plugins::BasicAuth` or `Oauth` for the common options.
  Constants in the manifest (`class`, `module`) are relative to `Aspera::Plugins::<Name>`, file names to the folder of the bundle (no `..`, no hidden file).
- **Same name**: for a name that is both a file `<name>.rb` and a folder `<name>/` of the same plugin folder, the bundle is used, with a warning.
- **Requires**: as for a single file, the code requires the files of the gem that it uses.
  The code is loaded when the plugin is used (command, agent, service), not when it is listed.
- **Options**: as for a single file.
  `option <NAME>, before: <OTHER>` places an option before another one in the help, also an option of a module mounted on another plugin (e.g. before `smtp` of `config`).
  An option placed `before:` an unknown option, or in a cycle of `before:`, goes at the end, with a warning in the log: the other options and the commands work.

Manifest `plugin.yaml` (schema `lib/aspera/plugin.schema.yaml`: no other field than these, at each level):

| Field | Default | Content |
| --- | --- | --- |
| `name` | (mandatory) | Name of the plugin, same as the folder |
| `title` | (mandatory) | Name of the product, in the lists and in the instructions of `mcp server` |
| `version` | none | Version of the plugin (`<MAJOR>.<MINOR>.<PATCH>`), for a bundle released apart from the gem (required in a market, see [Plugin markets](#plugin-markets)) |
| `engine` | none | Requirement on the version of the plugin API of `ascli`, as for a gem, e.g. `~> 1.0` (required in a market). Not met: the bundle is unavailable |
| `description` | none | One line about the plugin, for the lists and the search of markets |
| `families` | `[]` | Families of plugins of its market that it belongs to (installed together) |
| `keywords` | `[]` | Words found by `config plugins market search`, besides the name, title and description |
| `replaces` | `[]` | Former names of the plugin (renamed, or moved from another market: `<MARKET>/<NAME>`): an installed plugin of such a name is shown as superseded |
| `mcp` | none | Section added to the instructions of `mcp server` for the AI client, about the use of the plugin (e.g. development guides). `%{<POINT>}` is replaced by the list of the entries of the extension point `<POINT>`: the field `name` of each entry, with the title of its bundle, so the schema of an extension point used this way requires `name`. For a plugin installed from a market, only if the market is `trusted` |
| `depends` | `[]` | Bundles that this one uses: `<NAME>`, `<MARKET>/<NAME>` (bundle of another market), or `{name: <NAME>, version: <REQUIREMENT>}` (not for a built-in plugin: it is released with `ascli`, it has no version, require the plugin API with `engine`). If one is missing, unavailable, or of a version that does not meet the requirement, this bundle is unavailable |
| `gems` | `[]` | Optional gems required by the code, checked when the code is loaded: the error gives the command that installs them in the gem folder of `ascli` (see [Plugins](#plugins)) |
| `commands` | `false` | `true`: `commands.rb` defines `Commands`, the top level command `<name>` |
| `schemas` | `[]` | Schemas added to the registry: `key` (unique), `file`, `owned` (default `false`: schema of a vendor API, not used to check values), `source` (`url`, `version` of a downloaded schema, used by `rake tools:openapi`) |
| `extension_points` | `[]` | Points that other bundles extend: `name`, `schema` (file: schema of one entry) |
| `extensions` | `{}` | Entries for the extension points of other bundles, by name of point: `file` and `class` of the code, and the fields defined by the schema of the point |
| `mounts` | `[]` | Modules added to the commands of another plugin: `target` (plugin name), `file`, `module` |
| `services` | `[]` | Objects shared through the context, created on first use: `name`, `file`, `class` |

A bundle can add a transfer agent: the built-in bundle `xfer` declares the extension point `agent`. An entry has `name` (value of option `transfer`), `short` (one letter, unique), `file`, `class` (subclass of `Aspera::Agent::Base`) and `options_schema` (schema file of the parameters of the agent):

```yaml
name: my_agent
title: My transfer agent
depends:
  - xfer
extensions:
  agent:
    - name: my_agent
      short: m
      file: agent.rb
      class: Agent
      options_schema: schemas/agent_options.yaml
```

Example: bundle `my_app`, the same plugin as above, in folder `<PLUGIN_FOLDER>/my_app/`.

File `plugin.yaml`:

```yaml
name: my_app
title: My Application
commands: true
mcp: >-
  Use `my_app` to manage the items of My Application.
```

File `commands.rb`:

```ruby
# Files of the gem used by the plugin (its `lib` folder is in the load path)
require 'aspera/cli/plugins/base'
require 'aspera/cli/plugins/basic_auth'

module Aspera
  module Plugins
    module MyApp
      # Top level command `my_app`
      class Commands < Cli::Plugins::Base
        # Options `url`, `username` and `password`, method `basic_auth_api`
        include Cli::Plugins::BasicAuth

        application_name 'My Application'
        option :page_size, description: 'Number of items per page', allowed: Integer, default: 100

        command :info, description: 'Show application information', read_only: true
        commands_under :item, description: 'Manage items' do
          command :list, description: 'List items', read_only: true
          command :show, description: 'Show an item', arguments: [{name: :id, description: 'Item identifier'}], read_only: true
        end

        # Command `info`
        def action_info(**) = Cli::Result::SingleObject.new(api.read('info'))

        # Command `item list`
        def action_item_list(**) = Cli::Result::ObjectList.new(api.read('items', {limit: options.get_option(:page_size)}))

        # Command `item show <ID>`, with arguments as keyword arguments
        def action_item_show(id:, **) = Cli::Result::SingleObject.new(api.read("items/#{id}"))

        private

        # REST client of the application, with Basic authentication
        def api = @api ||= basic_auth_api
      end
    end
  end
end
```

```shell
ascli --plugin.folder=<FOLDER> config plugins show my_app
ascli --plugin.folder=<FOLDER> my_app item list --url=https://app.example.com/api --username=<USERNAME> --password=<PASSWORD> --page-size=10
```

### Plugin markets

A market of plugins gives plugins released apart from the gem: plugins of other services, plugins of an organization.
It is a Git repository of a GitHub host (github.com, or GitHub Enterprise Server), a folder (e.g. a clone of the repository), or an archive (a pack, for a host without access to the markets), with bundles (see [Writing a plugin bundle](#writing-a-plugin-bundle)) next to an index `market.yaml`.
Each version of a plugin declares the versions of the plugin API of `ascli` that it supports (field `engine`): the newest compatible version is installed.
The plugin API changes less often than `ascli`: its minor version increases when something is added, its major version when something is removed or changed.

No market is declared by default: no host is contacted without a declaration.

#### Declaring markets

Markets are declared in option `plugin`, key `market`, by name (lower case letters, digits, `_`), e.g. in the global default preset:

```yaml
plugin:
  folder:
    - DEF
  market:
    public:
      url: https://github.com/<OWNER>/<REPO>
      trusted: true
    company:
      url: https://<HOST>/<OWNER>/<REPO>
      ref: main
      path: plugins
      token: '@env:<VARIABLE>'
    offline:
      url: file:///~/<PATH>/pack.tgz
      sha256: <SHA256>
```

One key can be set on the command line, e.g. `--plugin.market.public.url=https://github.com/<OWNER>/<REPO>`.

| Key | Content |
| --- | --- |
| `url` | Kind of market: `https://<HOST>/<OWNER>/<REPO>`: repository of github.com (API `https://api.github.com`) or of GitHub Enterprise Server (API `https://<HOST>/api/v3`). `https:` URL that ends with `.tgz` or `.tar.gz`, or path or `file:` URL of a file: archive. Path or `file:` URL of a folder: folder. A path can start with `~/` (home folder), see [URL of a Local File](#url-of-a-local-file) |
| `ref` | GitHub: branch, tag or commit. Default: the branch `engine-<MAJOR>` of the major version of the plugin API, if the repository has it, else its default branch |
| `path` | GitHub or folder: folder of the bundles and of `market.yaml` in the repository |
| `token` | GitHub: token with read access to the contents of the repository (private repository, higher rate limit). Sent only to the API of its host, hidden in logs. Use a reference to a secret (`@vault:`, `@env:`) |
| `api_url` | GitHub: URL of the API, if not the usual one |
| `sha256` | Archive: SHA-256 of the archive, checked before it is read |
| `trusted` | `true`: the sections `mcp` of the manifests of its plugins go to the instructions of `mcp server` (text written in the prompt of the AI). Default: `false` |

Answers of the API of GitHub are kept in the cache of `ascli` with their ETag (a request answered "not modified" does not count in the rate limit, with a token).
A token refused (HTTP 401) gives where to create a new one, a rate limit reached gives when it resets.

#### Finding plugins

```shell
ascli config plugins market list
ascli config plugins market browse
ascli config plugins market browse <MARKET>
ascli config plugins market search <WORD>
ascli config plugins market show <MARKET>/<PLUGIN>
ascli config plugins family list
```

- `market list`: the declared markets, their number of plugins, and why a market cannot be read, or is for another plugin API.
- `market browse`: the plugins of one market, or of all; column `compatible`: a version of the plugin can be loaded by this `ascli`; column `installed`: version installed (or `builtin`, `local`). A market not declared can be browsed by its URL or path, at security level `low` only, without token.
- `market search <WORDS>`: plugins whose name, title, description or keywords contain all the words.
- `market show`: the manifest of the plugin, read from the market without installation, and its documentation (`SKILL.md` of the bundle, else `README.md`).
- A command whose first word is not a plugin, but a plugin of a declared market, gives the command that installs it (from what is known without network: cache of GitHub, local markets).

#### Installing plugins

```shell
ascli config plugins install <PLUGIN>
ascli config plugins install <MARKET>/<PLUGIN> <FOLDER>
ascli config plugins family install <FAMILY>
ascli config plugins outdated
ascli config plugins update
ascli config plugins verify
ascli config plugins uninstall <PLUGIN>
```

- `install <PLUGIN> [<FOLDER>]`: the plugin and its dependencies (in the same market, or in the market named by the dependency), in folder `plugins` of the configuration folder by default (a folder not in option `plugin.folder` gives a warning). A plugin in several markets is named `<MARKET>/<PLUGIN>`. A dependency already present in a version that meets the requirement is kept. With option `dry_run`, the plan only.
- Refused: a plugin not compatible with the plugin API (no version of it), a version withdrawn from the market, the name of a built-in plugin, a plugin of the same name in another plugin folder, a bundle of the same name not installed from a market (it is not changed), or installed from another market.
- The bundle is copied (no hidden file, no symbolic link) to a temporary folder of the plugin folder, with its receipt `.origin.yaml` (market, URL, ref, commit, version, date, SHA-256 of each file), then put in place: never a half-installed plugin. Two installations in the same folder at the same time: the second one waits.
- `family install <FAMILY>`: all the plugins of a family of a market, and their dependencies: all or nothing.
- Gems of the plugins (field `gems`): not installed by `ascli`; the command that installs them in the gem folder of `ascli` is given (see [Plugins](#plugins)).
- `config plugins list` gives `market` in column `source` for each plugin installed from a market, and its market in column `market`; `config plugins show <NAME>` its market, URL, commit and date of installation.
- `outdated`: newer versions in the markets (or why they cannot be installed), installed versions withdrawn, plugins superseded by a renamed one. `update [<PLUGIN>]`: the newest compatible versions; restart the processes of `ascli` that last (e.g. `mcp server`): Ruby loads the code of a plugin once. A plugin whose files were changed since its installation (see `verify`) is also updated: its former folder is kept with a hidden name, given in a warning. A market that cannot be read is reported, and the plugins of the other markets are updated. The plugins of markets on the network are also checked periodically, as the version of the gem (option `version_check_days`).
- `verify`: files changed since the installation.
- `uninstall <PLUGIN>`: only a plugin installed from a market, not needed by another plugin. What it leaves is listed, not removed: default preset, its options in presets, references to the vault, entries of the cache.

Lock file: the same versions on another host, or in a pack:

```shell
ascli config plugins export <LOCK_FILE>
ascli config plugins import <LOCK_FILE>
```

`export` writes the plugins installed from markets, with their version, commit, and the SHA-256 of their files. `import` installs these versions, and refuses a plugin whose files differ.

#### Security of markets

| Action | Security level |
| --- | --- |
| `market list`, `browse`, `search`, `show`, `family list`, `outdated`, `verify`, `export`, on declared markets | All levels |
| `market browse` of a market given by its URL or path | `low` |
| `install`, `family install`, `update`, `uninstall`, `import`, `market pack`, `market index`, `market doc` | `low` (code is installed, or files written) |
| Keys `folder` and `market` of option `plugin`, deprecated option `plugin_folder` | `low` (at levels `medium` and `high`, only the values of the configuration are used) |

- Installing a plugin runs code of a third party with the rights of the user: declare only markets that you trust.
- A dependency in another market is installed only if the manifest names the market (`<MARKET>/<NAME>`); the name of a built-in plugin is refused.
- The `SKILL.md` of a plugin linked in the skills of an AI client (e.g. `~/.claude/skills`) is read by that client, not by `ascli`: check it as code.

#### Air gap: Pack of plugins

On a host with access to the markets, write a pack: plugins, families (`family:<FAMILY>`), the versions of a lock file (`lock:<FILE>`), with their dependencies and the `.gem` files of their gems, for the plugin API of the target host (`engine:<VERSION>`, default: this one):

```shell
ascli config plugins market pack <PACK_PATH> <PLUGIN> family:<FAMILY> engine:<VERSION>
```

The SHA-256 of the pack is printed. The pack is a market: on the host without network, declare it (`url: file:///<PATH>`, `sha256: <SHA256>`) and use the same commands. The installation gives the command that installs the gems from the pack, without network. See also [Installing in an air-gapped environment](#installing-in-an-air-gapped-environment).
A container image can install plugins of a pack at build time (`ascli config plugins install ...` in the `Containerfile`).

#### Writing a market

A market is a Git repository (or a folder) with the bundles at its root, or in a folder (key `path` of its declaration), next to `market.yaml`:

```yaml
name: public                   # used by the bundles of other markets: depends: [public/<NAME>]
title: Public plugins
owner: <OWNER>
engine: '>= 1.0'               # optional: plugin API of the engines that the market supports
families:
  - name: collaboration
    title: Collaboration
    description: Chat and meetings
yanked:                        # versions withdrawn: never installed, reported when installed
  - name: chat
    version: 1.2.0
    reason: security issue
plugins: []                    # generated: config plugins market index
```

- Each bundle has `version` and `engine` in its manifest, and `families` declared in `market.yaml`.
- `plugins` is generated from the manifests (the rest of the file, comments included, is kept), and checked by the CI of the market:

  ```shell
  ascli config plugins market index <FOLDER>
  ascli config plugins market index <FOLDER> check
  ```

- The `README.md` of a bundle, for the people who find the plugin in the repository, can have a generated reference: version, commands, options with their default values.
  It is written between these two lines, the rest of the file is written by hand; a bundle whose `README.md` does not have them is left as it is:

  ```markdown
  <!-- BEGIN GENERATED: do not edit -->
  <!-- END GENERATED -->
  ```

  ```shell
  ascli config plugins market doc <FOLDER>
  ascli config plugins market doc <FOLDER> check
  ```

  The code of the bundles that have these lines is loaded: the folder must be in option `plugin.folder`, as the folders of the bundles that they need, and their gems must be installed.
- Checked by `market index`: valid manifests, `version` and `engine` present, dependencies in the market (or `<MARKET>/<NAME>`), families declared, no symbolic link in a bundle, no file tracked by Git LFS nor marked `export-ignore` (an archive of GitHub would not give them). Hidden files of a bundle are not installed.
- Older versions: tags `<NAME>-v<VERSION>` of the repository; the index lists them (`versions`, with their commit), the newest compatible one is installed. A branch `engine-<MAJOR>` keeps the plugins of an older plugin API: it is the default ref of the engines of that major version.
- The specs of the bundles (folder `spec/`, with the test kit) and the index are checked against `ascli` with `rake test:market[<FOLDER or GIT_URL>]` of its repository.
- Developer documentation: [Plugin API](PLUGIN_API.md).

### Plugins vs Transfer Agents

Plugins typically represent a specific remote application on which `ascli` can operate, while transfer agents are the underlying components that handle the actual data transfer.

A given remote application can sometimes be both a plugin and a transfer agent.
For example: `node` and `httpgw` are both plugins and transfer agents.

A plugin is invoked as the first positional argument in a command line.
A Transfer Agent is used by setting the option `transfer` (for example, `--transfer=node`).

### Command line parsing, Special Characters

`ascli` is typically executed in a shell, either interactively or in a script.
`ascli` receives its arguments on the command line.
The way arguments are parsed and provided to `ascli` depends on the operating system and shell.

#### Shell parsing for Unix-like systems: Linux, macOS, AIX

Linux command line parsing is well-defined:
It is fully documented in the shell's documentation.

On Unix-like environments, this is typically a POSIX-like shell (`bash`, `zsh`, `ksh`, `sh`).
A c-shell (`csh`, `tcsh`) or other shell can also be used.
In this environment, the shell parses the command line, possibly replacing variables, and so on.
See [bash shell operation](https://www.gnu.org/software/bash/manual/bash.html#Shell-Operation).
The shell builds the list of arguments and then `fork`/`exec` Ruby with that list.
Ruby receives the list of command line arguments from the shell and gives it to `ascli`.
Special character handling (quotes, spaces, env vars, ...) is handled by the shell for any command executed.

#### Shell parsing for Windows

On Windows, command line parsing first depends on the shell used (see next sections).
MS Windows command line parsing differs from Unix-like systems because Windows does not provide a list of arguments to the executable (Ruby): it provides the whole command line as a single string, but the shell may interpret some special characters.

So command line parsing is not handled by the shell (`cmd.exe`), not handled by the operating system, but it is handled by the executable (Ruby).
Typically, Windows executables use the [Microsoft library for this parsing](https://learn.microsoft.com/en-us/cpp/cpp/main-function-command-line-args).

As far as `ascli` is concerned: the executable is Ruby.
It has its own parsing algorithm, close to a Linux shell parsing.

Thankfully, `ascli` provides a command to check the value of an argument after parsing: `config echo`.
One can also run `ascli` with option `--log-level=debug` to display the command line after parsing.

It is also possible to display arguments received by Ruby using this command:

```batchfile
C:> ruby -e 'puts ARGV' "Hello World" 1 2
```

```text
Hello World
1
2
```

> [!NOTE]
> Use `pp` instead of `puts` to display as Ruby `Array`.

Once the shell has dealt with the command line "special" characters for it, the shell calls Windows' `CreateProcess` with the whole command line as a single string.
(Unlike Unix-like systems where the command line is split into arguments by the shell.)

It's up to the program to split arguments:

- [Windows: How Command Line Parameters Are Parsed](https://daviddeley.com/autohotkey/parameters/parameters.htm#RUBY)
- [Understand Quoting and Escaping of Windows Command Line Arguments](https://web.archive.org/web/20190316094059/http://www.windowsinspired.com/understanding-the-command-line-string-and-arguments-received-by-a-windows-program/)

`ascli` is a Ruby program, so Ruby parses the command line (received with `GetCommandLineW`) into arguments and provides them to the Ruby code (`$0` and `ARGV`).
Ruby vaguely follows the Microsoft C/C++ parameter parsing rules.
(See `w32_cmdvector` in Ruby source [`win32.c`](https://github.com/ruby/ruby/blob/master/win32/win32.c#L1766)):

- Space characters: split arguments (space, tab, newline)
- Backslash: `\` escapes a single special character
- Globbing characters: `*?[]{}` for file globbing
- Double quotes: `"`
- Single quotes: `'`

#### Shell parsing for Windows: `cmd.exe`

The following examples give the same result on Windows using `cmd.exe`:

- Single quote protects the double quote

  ```batchfile
  ascli config echo @json:'{"url":"https://..."}'
  ```

- Triple double quotes are replaced with a single double quote

  ```batchfile
  ascli config echo @json:{"""url""":"""https://..."""}
  ```

- Double quote is escaped with backslash within double quotes

  ```batchfile
  ascli config echo @json:"{\"url\":\"https://...\"}"
  ```

`cmd.exe` handles some special characters: `^"<>|%&`.
It handles I/O redirection (`<>|`), shell variables (`%`), and multiple commands (`&`).
Eventually, all those special characters are removed from the command line unless escaped with `^` or `"`.
`"` are kept and given to the program.

#### Shell parsing for Windows: PowerShell

For PowerShell, the behavior depends on the version (5.1, 7.3+).

A difficulty is that PowerShell parses the command line for its own use and manages special characters, but then it passes the command line to the program (Ruby) as a single string, possibly without the special characters.
If not using PowerShell features (for example, variables), one can use the "stop-parsing" token `--%`.

Details can be found here:

- [Passing arguments with quotes](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_parsing#passing-arguments-that-contain-quote-characters)

- [Quoting rules](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_quoting_rules)

##### PowerShell 5

- Check your PowerShell version:

```powershell
$psversiontable.psversion.Major
```

```text
5
```

The following examples give the same result on Windows using PowerShell 5:

```text
╭───────┬───────╮
│ field │ value │
╞═══════╪═══════╡
│ x     │ true  │
│ k     │ v     │
╰───────┴───────╯
```

- Use PowerShell argument `--%` to place PowerShell in "stop-parsing" mode.

```powershell
ascli config echo  --% @json:'{"k":"v","x":true}'
```

- Triple double quotes are replaced with a single double quote in normal mode:

```powershell
ascli config echo @json:'{"""k""":"""v""","""x""":true}'
```

- To insert PowerShell variables in the JSON string, one can do:

```powershell
$var="v"
ascli config echo  $('@json:{"""k""":"""' + $var + '""","""x""":true}')
```

##### PowerShell 7

- Check your PowerShell version:

```powershell
$psversiontable.psversion.Major
```

```text
7
```

The following examples give the same result on Windows using PowerShell 7:

- Use PowerShell argument `--%` to place PowerShell in "stop-parsing" mode.

```powershell
ascli config echo  --% @json:{"k":"v","x":true}
```

- Single quote protects double quote in normal mode:

```powershell
ascli config echo @json:'{"k":"v","x":true}'
```

- To insert PowerShell variables in the JSON string, one can do:

```powershell
$var="v"
ascli config echo  $('@json:{"k":"' + $var + '","x":true}')
```

- Use PowerShell structure and then convert to JSON string:

```powershell
$var="v"
ascli config echo "@json:$(@{ k = $var; x = $true } | ConvertTo-Json -Compress)"
```

##### PowerShell: Use the output as objects

`ascli` can already filter and format its result without any other tool: options `--out.select`, `--out.fields` and `--out.query` (JMESPath), and `--out.format` (`json`, `csv`, ...).
For example (PowerShell 5: quote the `@json:` argument as shown above):

```powershell
ascli config echo @json:'[{"name":"a","size":1},{"name":"b","size":5}]' --out.query='[?size > `2`].{name: name, size: size}' --out.format=json
```

A Windows user may still prefer to process the result with PowerShell, for example to use cmdlets or to combine it with other PowerShell data.
A PowerShell pipe carries text from a native command: select JSON output, and convert it with `ConvertFrom-Json` to get objects that can be filtered with `Where-Object` and `Select-Object`.
Option `--out.level=data` removes the messages that are not part of the result, so that the output is valid JSON.
The parentheses around the conversion make the pipeline receive one object per element in PowerShell 5 and 7.

```powershell
(ascli config echo @json:'[{"name":"a","size":1},{"name":"b","size":5}]' --out.format=json --out.level=data | ConvertFrom-Json) | Where-Object size -gt 2 | Select-Object name, size
```

```text
name size
---- ----
b       5
```

For PowerShell 5, use one of the [quoting methods](#powershell-5) for the argument of `@json:`.

#### Extended Value (JSON, Ruby, ...)

Some values provided to `ascli` (options, **Command Parameters**) are expected to be [Extended Values](#extended-value-syntax), that is, not a simple `String`, but a composite structure (`Hash`, `Array`).

For small structures with a few keys, the [dot-path](#dot-path-notation) `key.subkey=value` notation (using `@:` to collect positional arguments, or `--opt.key=value` directly for options) is often the most convenient: it requires no quoting and reads naturally on the command line.
For larger or more complex structures (deep nesting, arrays of hashes, values copied from API documentation), the `@json:` modifier is typically a better fit.
`@json:` expects a [JSON](https://www.json.org/) value; note that `"` is used to enclose a `String` in JSON, which may be difficult to specify in shells: enclose the whole argument in single quotes to avoid this.

Any option or **Command Parameter** expecting a `Hash` value accepts the special value `help` to display its schema.
See [Schema Discovery with `help`](#schema-discovery-with-help).

#### Using a shell variable, parsed by shell, in an Extended Value

To be evaluated by the shell, the shell variable must not be in single quotes.
Enclose the variable in double quotes so that it results in a single argument for `ascli` even if its value contains spaces: `bash` splits the result of an unquoted variable expansion into several words (`zsh` does not, by default).

> [!NOTE]
> We use a simple shell variable in this example.
> It does not need to be exported as an environment variable.

```shell
MYVAR="Hello World"
ascli config echo @json:'{"title":"'"$MYVAR"'"}' --format=json
ascli config echo "@json:{\"title\":\"$MYVAR\"}" --format=json
```

```json
{"title":"Hello World"}
```

#### Double quote in strings in command line

Double quote is a shell special character.
Like any shell special character, it can be protected either by preceding with a backslash or by enclosing in a single quote.

```shell
ascli config echo \"
ascli config echo '"'
```

```text
"
```

Double quote in JSON is a little tricky because `"` is special both for the shell and JSON.
Both shell and JSON syntax allow protecting `"`, but only the shell allows protection using single quote.

```shell
ascli config echo @json:'"\""' --format=text
ascli config echo @json:\"\\\"\" --format=text
ascli config echo @ruby:\'\"\' --format=text
```

```text
"
```

Here a single quote or a backslash protects the double quote to avoid shell processing, and then an additional `\` is added to protect the `"` for JSON.
But as `\` is also shell special, then it is protected by another `\`.
  
#### Shell and JSON or Ruby special characters in Extended Value

Construction of values with special characters is done like this:

- First select a syntax to represent the [Extended Value](#extended-value-syntax), for example, JSON or Ruby

- Write the expression using this syntax, for example, using JSON:

```json
{"title":"Test \" ' & \\"}
```

Or, using Ruby:

```ruby
{"title"=>"Test \" ' & \\"}
{'title'=>%q{Test " ' & \\}}
```

Both `"` and `\` are special characters for JSON and Ruby and can be protected with `\` (unless Ruby's extended single quote notation `%q` is used).
  
- Then, since the value will be evaluated by shell, any shell special characters must be protected, either using preceding `\` for each character to protect, or by enclosing in single quote:

```shell
ascli config echo @json:{\"title\":\"Test\ \\\"\ \'\ \&\ \\\\\"} --format=json
ascli config echo @json:'{"title":"Test \" '\'' & \\"}' --format=json
ascli config echo @ruby:"{'title'=>%q{Test \" ' & \\\\}}" --format=json
```

```json
{"title":"Test \" ' & \\"}
```

#### Reading special characters interactively

If `ascli` is used interactively (a user typing on terminal), values can be entered by the user:

```shell
ascli config echo @ruby:"{'title'=>gets.chomp}" --format=json
```

`gets` is Ruby's method of terminal input (terminated by `\n`), and `chomp` removes the trailing `\n`.

#### Command line arguments from a file

If you need to provide a list of command line arguments from lines that are in a file, on Linux you can use the `xargs` command:

```shell
xargs -a lines.txt -d \\n ascli config echo
```

This is equivalent to execution of:

```shell
ascli config echo [line1] [line2] [line3] ...
```

If there are spaces in the lines, those are not taken as separator, as we provide option `-d \\n` to `xargs`.

#### Extended value using special characters read from environment variables or files

Using a text editor or shell: create a file `title.txt` (and env var) that contains exactly the text required: `Test " ' & \` :

```shell
export MYTITLE='Test " '\'' & \'
echo -n $MYTITLE > title.txt
```

Using those values will not require any escaping of characters since values do not go through shell or JSON parsing.

If the value is to be assigned directly to an option of ascli, then you can directly use the content of the file or env var using the `@file:` or `@env:` readers:

```shell
ascli config echo @file:title.txt --format=text
ascli config echo @env:MYTITLE --format=text
```

```text
Test " ' & \
```

If the value to be used is in a more complex structure, then the `@ruby:` modifier can be used: it allows any Ruby code in expression, including reading from file or env var.
In those cases, there is no character to protect because values are not parsed by the shell, or JSON or even Ruby.

```shell
ascli config echo @ruby:"{'title'=>File.read('title.txt')}" --format=json
ascli config echo @ruby:"{'title'=>ENV['MYTITLE']}" --format=json
```

```json
{"title":"Test \" ' & \\"}
```

## Plugin: `aoc`: IBM Aspera on Cloud

The `aoc` plugin enables integration with IBM Aspera on Cloud.
Because the Aspera on Cloud API requires **OAuth 2.0** for authentication, HTTP Basic authentication is **not** supported.

> [!NOTE]
> This plugin is also used for Aspera Enterprise Web Apps (AEWA).

### AoC configuration: Using Wizard

`ascli` includes an interactive configuration [wizard](#wizard) to simplify the OAuth setup.
While manual configuration is possible, using the wizard is the recommended method for most deployments.

#### Prerequisites

To complete the setup, you must have:

- **The URL or organization name** of your Aspera on Cloud instance:

  - `_your_organization_`
  - `_your_organization_.ibmaspera.com`
  - `https://_your_organization_.ibmaspera.com`

- **User Credentials**: Access to the Aspera on Cloud web interface to update your Public Key.

#### Wizard Invocation

The wizard accepts an optional argument, a `Hash` with keys:

- `url`: The organization name or the full FQDN.

- `plugin`: Specify `aoc` to bypass automatic application detection.

- `preset`: Name of the preset to create.

If the URL is omitted, the wizard will prompt for it interactively.

#### Example: Standard Configuration

During the process, the wizard generates or identifies a PEM-formatted Public Key.
You must copy this key (including the `BEGIN` and `END` headers) and paste it into the **Public Key** field in the Aspera on Cloud UI.
Once saved in the UI, return to the terminal and press Enter.

> [!IMPORTANT]
> In the following example, replace `https://<ORG_NAME>.ibmaspera.com` with your actual organization URL.
> `(User)` represents the user menu on the top right of the page.

```console
$ ascli config wizard
Using: Aspera on Cloud at https://<ORG_NAME>.ibmaspera.com
Private RSA key, e.g. @file:<path> (leave empty to generate):
option: private_key>
Using existing key:
/home/john/.aspera/ascli/<PKEY_NAME>.pem
Please Log in as user john@example.com at: https://<ORG_NAME>.ibmaspera.com
Navigate to: (User) → Account Settings → Profile → Public Key
Check or update the value to (including BEGIN/END lines):
-----BEGIN PUBLIC KEY-----
MIICIjANBg....
....
....kCAwEAAQ==
-----END PUBLIC KEY-----
Once updated or validated, press [Enter].

Using global client_id.
Preparing preset: aoc<ORG_NAME>ibmaspera_com_john_example_com
Setting config preset as default for aoc
You can test with:
ascli aoc user profile show
Saving config file.
```

#### Advanced Options

- **Custom Client Identification**:
  By default, `ascli` uses a pre-registered global client ID.
  To create and use an organization-specific integration, give the option `--use-generic-client=no` of plugin `aoc` to the wizard command.

- **Direct Plugin Targeting**: To limit detection to the `aoc` plugin and skip discovery, provide both the URL and plugin name:

  ```shell
  ascli config wizard @: url=<ORG_NAME> plugin=aoc
  ```

#### Verifying the Configuration

Upon successful completion, the wizard creates a configuration preset and assigns it as the default for the `aoc` plugin.

To verify the current configuration presets, execute:

```shell
ascli config preset list
```

To test the connection and display your profile information:

```shell
ascli aoc user profile show
```

### AoC configuration: Using manual setup

> [!NOTE]
> If you used the wizard (recommended): skip this section.

#### AoC manual configuration: Details

IBM Aspera on Cloud (AoC) supports several OAuth 2.0 authentication mechanisms to secure API interactions.
The method used is determined by the `auth` option.

Supported Authentication Methods:

| Method         | `auth` | Description |
|----------------|--------|-------------|
| JSON Web Token | `jwt`  | **Recommended**. Uses a private RSA key for secure, headless authentication.<br/>Ideal for automation and scripts. |
| Web-based      | `web`  | Redirects the user to a browser for interactive login.<br/>Suitable for manual operations on local workstations. |
| URL Token      | -      | Facilitates authentication for external users via public link tokens. |

`ascli` automatically manages the lifecycle of Bearer tokens.
Once a token is generated, it is cached in the local configuration folder (see [OAuth token cache](#oauth-token-cache)).
The tool reuses valid tokens and automatically triggers a refresh or regeneration when they expire, according to the expiration policy defined by the AoC administrator.

#### API Client Registration

> [!NOTE]
> The pre-registered `client_id` (default, and used by the wizard) supports only `auth=jwt`: in that case, skip this and do not set `client_id` and `client_secret` in next section.
> For `auth=web`, register an API client as below, and set its `client_id`, `client_secret` and a `redirect_uri` equal to one of its **Redirect URIs**.

You can use a specific OAuth API `client_id`.
The first step is to declare `ascli` in Aspera on Cloud using the admin interface.

([AoC documentation: Registering an API Client](https://ibmaspera.com/help/admin/organization/registering_an_api_client)).

To register with web-based authentication (auth=web):

- Open a web browser, log in to your instance: for example, `https://<ORG_NAME>.ibmaspera.com/`
  (use your actual AoC instance URL)
- Go to (Apps) &rarr; Admin &rarr; Organization &rarr; Integrations
- Click **Create New**
  - **Client Name**: `ascli`
  - **Redirect URIs**: `http://localhost:12345`
  - **Origins**: `localhost`
  - Uncheck **Prompt users to allow client to access**
  - Leave the JWT part for now
- **Save**

> [!NOTE]
> For web based authentication, `ascli` listens on a local port (for example, specified by the `redirect_uri` parameter, in this example: `12345`), and the browser will provide the OAuth code there.
> See [Web login flow](#web-login-flow).
> For `ascli`, HTTP is required, and `12345` is the default port.
> The host of `redirect_uri` shall be loopback: `localhost`, an address of `127.0.0.0/8`, or `[::1]`.

Once the client is registered, a **Client ID** and **Secret** are created; these values are used in the next step.

#### Configuration for Aspera on Cloud

If you did not use the wizard, you can also manually create an [Option Preset](#option-preset) for `ascli` in its configuration file.

Create an [Option Preset](#option-preset) called `<AOC_ORG>` using `ask` for interactive input (client info from previous step):

```shell
ascli config preset ask <AOC_ORG> url client_id client_secret
option: url> https://<ORG_NAME>.ibmaspera.com/
option: client_id> <CLIENT_ID>
option: client_secret> <CLIENT_SECRET>
updated: <AOC_ORG>
```

> [!NOTE]
> In above example, replace `https://<ORG_NAME>.ibmaspera.com` with your actual AoC URL.

(This can also be done in one line using the command `config preset set <AOC_ORG> @: url=...`)

Define this [Option Preset](#option-preset) as default configuration for the `aoc` plugin:

```shell
ascli config preset set default aoc <AOC_ORG>
```

> [!NOTE]
> Default `auth` is `jwt` (see next section).
> For web authentication, also set `auth=web` and `redirect_uri=http://localhost:12345` (the value registered in the API client):
>
> ```shell
> ascli config preset set <AOC_ORG> @: auth=web redirect_uri=http://localhost:12345
> ```

If the browser shows: _Add the redirect URI for your API client in the admin application of IBM Aspera on Cloud and make sure it matches 'redirect_uri' query parameter exactly_, then either:

- no `client_id` is set: the pre-registered client does not support `auth=web`, or
- `redirect_uri` is not exactly one of the **Redirect URIs** of the API client: scheme (`http` or `https`), host (`localhost` or `127.0.0.1`), port, and trailing `/` shall be identical.

#### Authentication with private key

For browser-less, private key-based authentication, use the following steps.

To use JSON Web Token (JWT) for Aspera on Cloud API client authentication,
a [private/public key pair](#private-key) must be used.

##### API Client JWT activation

If you are not using the built-in client_id and secret, JWT needs to be authorized in Aspera on Cloud.
This can be done in two ways:

- Graphically

  - Open a web browser, log in to your instance: `https://<ORG_NAME>.ibmaspera.com/`
    (Use your actual AoC instance URL)
  - Go to Apps &rarr; Admin &rarr; Organization &rarr; Integrations
  - Click the previously created application
  - Select tab: **JSON Web Token Auth**
  - Modify options if necessary, for instance: activate both options in section **Settings**
  - **Save**

- Using command line

```shell
ascli aoc admin client list
```

```text
Items: 4/4
╭────────────┬─────────────────────╮
│ id         │ name                │
╞════════════╪═════════════════════╡
│ oXPUyJ7JpQ │ ALM                 │
│ <ID> │ web_client         │
│ TDNl2bLZqw │ jwt_client          │
│ VTh92i5OfQ │ iPaaS               │
╰────────────┴─────────────────────╯
```

```shell
ascli aoc admin client modify <ID> @json:'{"jwt_grant_enabled":true,"explicit_authorization_required":false}'
```

```text
modified
```

#### User key registration

The public key must be assigned to your user.
This can be done in two ways as follows.

##### Graphically

Open the previously generated public key located here: `$HOME/.aspera/ascli/<PKEY_NAME>.pub`

- Open a web browser, log in to your instance: `https://<ORG_NAME>.ibmaspera.com/`
  (Use your actual AoC instance URL)
- Click the user icon (top right)
- Select **Account Settings**
- Paste the Public Key PEM value in the **Public Key** section
- Click **Submit**

##### Using command line

```shell
ascli aoc admin user list
```

```text
╭─────────┬────────────────┬────────────────────╮
│ id      │ name           │ email              │
╞═════════╪════════════════╪════════════════════╡
│ 1234567 │ John Doe       │ john@example.com   │
│ 7654321 │ Alice Saprich  │ alice@example.com  │
│ 1234321 │ Sponge Bob     │ bob@example.com    │
╰─────────┴────────────────┴────────────────────╯
```

```shell
ascli aoc user profile modify @: public_key=@file:~/.aspera/ascli/<PKEY_NAME>.pub
```

```text
modified
```

> [!TIP]
> The `ascli aoc user profile show` command can be used to verify modifications.

#### [Option Preset](#option-preset) modification for JWT

To activate default use of JWT authentication for `ascli` using the [Option Preset](#option-preset), do the following:

- Change auth method to JWT
- Provide location of private key
- Provide username to login as (OAuth **subject**)

Execute:

```shell
ascli config preset set <AOC_ORG> @: auth=jwt private_key=@val:@file:~/.aspera/ascli/<PKEY_NAME> username=someuser@example.com
```

> [!NOTE]
> The private key argument represents the actual PEM string.
> To read the content from a file, use the `@file:` prefix.
> But if the `@file:` argument is used as is, it will read the file and set in the configuration file.
> So, to keep the `@file:` tag in the configuration file, the `@val:` prefix is added.

After this last step, commands do not require web login anymore.

#### AoC bootstrap authentication

For quick access using an existing browser session, use `--auth=boot`.

- Open a Web browser and log in to your AoC instance
- Open the browser developer tools
- In **Network**, select any request to `api.ibmaspera.com`.
- In **Headers**, right-click the `Cookie` Request Header and select **Copy Value**

Alternatively:

- Go to the **Application** tab &rarr; **Cookies**
- Copy the full cookie string, all values on one line, separated by `"; "` (semi-colon + space).

For a simpler use, configure a preset with the `url` option, and optionally `username`.
(If the username is not provided, then the subject from the token is used, else both must match.)

Use the cookie string as the value of option `password`; an environment variable is convenient, as the value is temporary anyway:

```shell
export ASCLI_PASSWORD="...; aoc.token=...; aoc.refresh=...; ..."

ascli aoc user profile show --auth=boot
```

> [!NOTE]
> The cookie string contains `aoc.token` (bearer JWT, mandatory) and `aoc.refresh` (refresh token, optional).
> Only those two are used.
> On first use, the tokens are cached locally.
> Subsequent calls reuse the cache and refresh automatically: the `password` option is used only to get the `username` unless the option `username` is already provided.

#### Public and private links

AoC gives the possibility to generate public links for both the `Files` and `Packages` modules.
Public links embed the authorization of access.
Provide the public link using option `url` alone.

In addition, the `Files` application supports private links.
Private links require the user to authenticate.
So, provide the same options as for regular authentication, and provide the private link using option `url`.

A user may not be part of any workspace, but still have access to shared folders (using private links).
In that case, it is possible to list those shared folders by using a value for option `workspace` equal to `@none:` or `@json:null` or `@ruby:nil`.

#### AoC: First Use

Once client has been registered and [Option Preset](#option-preset) created: `ascli` can be used:

```shell
ascli aoc files browse /
```

```text
Current Workspace: Default Workspace (default)
empty
```

### Calling AoC APIs from command line

The command `ascli aoc bearer_token` generates an OAuth token to call AoC APIs as user (scope `user:all`).
The command `ascli aoc admin bearer_token` generates a token with scope `admin:all`, required by administration APIs, such as `group_memberships`.
This can be useful when a command is not yet available.
The token is a secret: it is hidden in the output, unless option `--out.secrets=yes` is used.

Example: list members of groups, with the name of group and member (option `-g` of `curl`: the brackets of `embed[]` are not a URL range):

```shell
curl -s -g -H "Authorization: $(ascli aoc admin bearer_token --out.secrets=yes)" 'https://api.ibmaspera.com/api/v1/group_memberships?embed[]=group&embed[]=member'|jq -r '.[]|(.group.name + " -> " + .member.name)'
```

The same with `ascli` (a parameter with several values is given as an array, with `[]` in its name):

```shell
ascli aoc admin group_membership list --query=@json:'{"embed[]":["group","member"]}' --fields=group.name,member.name
```

It is also possible to get the bearer token for node, as user or as admin using:

```shell
ascli aoc files bearer_token_node /
```

```shell
ascli aoc admin node bearer_token <NODE_ID>
```

### Administration

The `admin` command allows several administrative tasks (and requires admin privilege).

It allows actions (create, update, delete) on **resources**: users, groups, nodes, workspaces, and so on, with the `admin <RESOURCE_TYPE>` commands.

#### Listing resources

The command `aoc admin <TYPE> list` lists all entities of given type.
It uses paging and multiple requests if necessary.

The option `query` can be optionally used.
It expects a `Hash` using [Extended Value](#extended-value-syntax) syntax.
For a single filter key, the dot-path option form is the most direct (for example, `--query.sort=name`).
For multiple keys or values copied from API documentation, `--query=@json:{...}` is more suitable.
Values are directly sent to the API call and used as a filter on server side.

The following parameters are supported:

| Parameter | Source | Description                                        |
|-----------|--------|----------------------------------------------------|
| `q`       | Native | A filter on name of resource.<br/>(case-insensitive, matches if value is contained in name) |
| `sort`    | Native | Name of fields to sort results, prefix with `-` for reverse order. |
| `page`    | Native | Do not use.<br/>Managed by `ascli`. |
| `per_page`| Native | Do not use.<br/>Managed by `ascli`. |
| `max`     | `ascli` | Maximum number of items to retrieve. |
| `pmax`    | `ascli` | Maximum number of pages to request.  |
| other     | Native | Other specific parameters depending on resource type. |

> [!NOTE]
> Both `max` and `pmax` are processed by `ascli` (see [option `--query`](#option---query-parameters-of-the-api)).
> `ascli` will return all values using paging if not provided.
> `page` and `per_page` are normally added by `ascli` to build successive API calls to get all values if there are more than 1000
> (AoC allows a maximum page size of 1000).
> Other parameters depend on the type of resource (refer to AoC API) and are directly sent as parameters to the `GET` request on API.

> [!TIP]
> Use `--query=help` to display the full list of supported query parameters for any `list` command.
> For example: `ascli aoc admin user list --query=help`

> [!TIP]
> Options `--out.query` and `--out.select` can also be used to further refine selection, refer to [Filtering results](#filtering-results).

Examples:

- List users with `laurent` in name:

```shell
ascli aoc admin user list --query.q=laurent
```

- List users who logged in before a date:

```shell
ascli aoc admin user list --query.q='last_login_at:<2018-05-28'
```

- List external users and sort in reverse alphabetical order using name:

```shell
ascli aoc admin user list --query=@json:'{"member_of_any_workspace":false,"sort":"-name"}'
```

#### Selecting a resource

Resources are identified by a unique `id` and a unique `name` (case-insensitive).

To execute an action on a specific resource, select it using one of those methods:

- **recommended**: give the ID directly on the command line **after the action**: `aoc admin node show 123`
- Give another unique field, such as the name, using the [percent selector](#percent-selector) **after the action**: `aoc admin node show %name:abc`

The value must be the whole name, without regard to case.
A part of the name does not select the resource: the error gives the names that contain it (the first ones).
For a user, `%name:` accepts the name or the email, and `%email:` only the email.

#### Creating a resource

New resources (users, groups, workspaces, and so on) can be created using a command like:

```shell
ascli aoc admin <RESOURCE_TYPE> create @json:'{<...parameters...>}'
```

Some API endpoints are described in [IBM API Hub](https://developer.ibm.com/apis/catalog?search=%22aspera%20on%20cloud%20api%22).
Not all endpoints are documented there.

Nevertheless, it is possible to infer the structure of the creation payload by dumping an existing resource and using the same parameters for creation.

```shell
ascli aoc admin group show 12345 --format=json
```

```json
{"created_at":"2018-07-24T21:46:39.000Z","description":null,"id":"12345","manager":false,"name":"A8Demo WS1","owner":false,"queued_operation_count":0,"running_operation_count":0,"stopped_operation_count":0,"updated_at":"2018-07-24T21:46:39.000Z","saml_group":false,"saml_group_dn":null,"system_group":true,"system_group_type":"workspace_members"}
```

Remove the parameters that are set by the system (`id`, `created_at`, `updated_at`), and optional ones.

And then craft your command:

```shell
ascli aoc admin group create @json:'{"wrong":"param"}'
```

If the command returns an error, for example:

```text
ERRR Rest: found unpermitted parameter: :wrong (unpermitted_parameters)
request_id: 2a487dbc-bc5c-41ab-86c8-3b9972dfd4c4
POST https://api.ibmaspera.com/api/v1/groups: 422 Unprocessable Entity
```

Remove the offending parameters and try again.

> [!NOTE]
> Some properties that are shown in the web UI, such as membership, are not listed directly in the resource, but instead another resource is created to link a user and its group: `group_membership`, or the owners and managers of a group: `group_permission`

#### Access Key secrets

To access some administrative actions on **nodes** (in fact, access keys), the associated secret may be required.
The secret is provided using the `secret` option.
For example, in a command like:

```shell
ascli aoc admin node do <NODE_ID> v3 info
```

It is also possible to store secrets in the [secret vault](#secret-vault) and then automatically find the related secret using the [config finder](#configuration-finder).

The secret is sent to the URL of the node, given by Aspera on Cloud.
At [Security Level](#security-level) `medium` and `high` (for example, `mcp server`), a secret read from the configuration is refused for a node whose URL is not in the configuration: use `--secret=PRESET` with a preset that has the URL of the node, its access key as `username`, and the secret as `password`.
The token of the transfers holds the secret: when the node has a transfer endpoint on another host (`transfer_url`), add that host to the preset of the node (`ts.remote_host`), see [Configuration Finder](#configuration-finder).
`files transfer push|pull` sends the token of the server node to the other node: its URL must be in the configuration.

#### Activity

The activity app can be queried with:

```shell
ascli aoc admin analytics transfers organizations
```

It supports filters and can send notifications using `notify.to`.
A template is defined using `notify.template`:

`mytemplate.erb`:

```yaml
From: <%=from_name%> <<%=from_email%>>
To: <<%=ev['user_email']%>>
Subject: <%=ev['files_completed']%> files received

Dear <%=ev[:user_email.to_s]%>,
We received <%=ev['files_completed']%> files for a total of <%=ev['transferred_bytes']%> bytes, starting with file:
<%=ev['content']%>

Thank you.
```

The environment provided contains the following additional variable:

- `ev` : all details on the transfer event

Example:

```shell
ascli aoc admin analytics transfers organizations --once-only=yes --lock.port=12345 --query=@json:'{"status":"completed","direction":"receive"}' --notify.to=active --notify.template=@file:mytemplate.erb
```

Options:

- `once_only`: keep track of the last date it was called, so that the next call gets only new events
- `query`: filter (on API call)
- `notify.to`, `notify.template`: send an email as specified by the template; the template can be placed in a file with the `@file:` modifier.

> [!NOTE]
> This must not be executed in less than 5 minutes because the analytics interface accepts only a period of time between 5 minutes and 6 months.
> The period is `[date of previous execution]..[now]`.

#### Using ATS

See the section **Examples** of [ATS](#plugin-ats-ibm-aspera-transfer-service) and substitute command `ats` with `aoc admin ats`.

#### Files with type `link`

Aspera on Cloud Shared folders are implemented through a special type of file: `link`.
A `link` is the equivalent of a symbolic link on a file system: it points to another folder (not file).

Listing a link (as the last element of the path) shows information on the link itself, not the content of the folder it points to.
To list the target folder content, add a `/` at the end of the path.

Example:

```shell
ascli aoc files browse the_link
```

```text
Current Workspace: Default (default)
╭──────────┬──────┬────────────────┬──────┬──────────────────────┬──────────────╮
│ name     │ type │ recursive_size │ size │ modified_time        │ access_level │
╞══════════╪══════╪════════════════╪══════╪══════════════════════╪══════════════╡
│ the_link │ link │                │      │ 2021-04-28T09:17:14Z │ edit         │
╰──────────┴──────┴────────────────┴──────┴──────────────────────┴──────────────╯
```

```shell
ascli aoc files browse the_link/
```

```text
Current Workspace: Default (default)
╭─────────────┬──────┬────────────────┬──────┬──────────────────────┬──────────────╮
│ name        │ type │ recursive_size │ size │ modified_time        │ access_level │
╞═════════════╪══════╪════════════════╪══════╪══════════════════════╪══════════════╡
│ file_inside │ file │                │      │ 2021-04-26T09:00:00Z │ edit         │
╰─────────────┴──────┴────────────────┴──────┴──────────────────────┴──────────────╯
```

#### Example: Bulk creation of users

```shell
ascli aoc admin user create --bulk=yes @json:'[{"email":"dummyuser1@example.com"},{"email":"dummyuser2@example.com"}]'
```

```text
╭───────┬─────────╮
│ id    │ status  │
╞═══════╪═════════╡
│ 98398 │ created │
│ 98399 │ created │
╰───────┴─────────╯
```

#### Example: Find with filter and delete

```shell
ascli aoc admin user list --query.q=dummyuser --fields=id,email
```

```text
╭───────┬────────────────────────╮
│ id    │ email                  │
╞═══════╪════════════════════════╡
│ 98398 │ dummyuser1@example.com │
│ 98399 │ dummyuser2@example.com │
╰───────┴────────────────────────╯
```

```shell
ascli aoc admin user list --query.q=dummyuser --fields=id --out.level=data --format=csv | ascli aoc admin user delete @lines:@stdin: --bulk=yes
```

```text
╭───────┬─────────╮
│ id    │ status  │
╞═══════╪═════════╡
│ 98398 │ deleted │
│ 98399 │ deleted │
╰───────┴─────────╯
```

#### Example: Find deactivated users for more than 2 years

```shell
ascli aoc admin user list --query=@json:@extend:'{"deactivated":true,"q":"last_login_at:<@date:now-730d@"}'
```

To delete them use the same method as before.

#### Example: Display current user's workspaces

```shell
ascli aoc user workspaces list
```

```text
╭────────┬─────────────────────────╮
│ id     │ name                    │
╞════════╪═════════════════════════╡
│ 45073  │ Engineering             │
│ 145222 │ Marketing               │
│ 149207 │ Sales                   │
│ 149699 │ Secret Project          │
╰────────┴─────────────────────────╯
```

#### User client settings

The `aoc user settings` sub-command manages persistent client-side settings stored server-side in AoC.

```shell
ascli aoc user settings list
ascli aoc user settings show <ID>
ascli aoc user settings modify <ID> @json:'{"value":"..."}'
```

> [!NOTE]
> The AoC API endpoint `client_settings` filters entries by two implicit criteria:
>
> - **User identity**: derived from the OAuth bearer token (the authenticated user).
> - **Application identity**: derived from the `client_id` used during authentication.
>
> This means that settings stored by one client application (for example, the AoC web UI) are not visible to another (for example, `ascli` using a different `client_id`).
> By default, `ascli` uses the pre-registered global `client_id` (see option `--use-generic-client` of plugin `aoc`).

#### Example: Create a sub access key in a `node`

Creation of a sub-access key is like creation of an access key, with the following differences: authentication to the Node API is made with an access key (the master access key), and only the path parameter is provided, relative to the storage root of the master key (`id` and `secret` are optional).

```shell
ascli aoc admin node do %name:'<NODE_NAME>' v3 access_keys create @: storage.path=/folder1
```

#### Example: Display transfer events (ops/transfer)

```shell
ascli aoc admin node do <NODE_ID> v3 transfer list --query.q='*' --query.max=5
```

Examples of query:

```json
{"q":"type(file_upload OR file_delete OR file_download OR file_rename OR folder_create OR folder_delete OR folder_share OR folder_share_via_public_link)","sort":"-date"}
```

```json
{"tag":"aspera.files.package_id=LA8OU3p8w"}
```

#### Example: Display node events (events)

```shell
ascli aoc admin node do <NODE_ID> v3 events
```

#### Example: Display members of a workspace

```shell
ascli aoc admin workspace_membership list --fields=member_type,manager,member.email --query=@json:'{"embed":"member","inherited":false,"workspace_id":11363,"sort":"name"}'
```

```text
╭─────────────┬─────────┬──────────────────────────╮
│ member_type │ manager │ member.email             │
╞═════════════╪═════════╪══════════════════════════╡
│ user        │ true    │ john.curtis@email.com    │
│ user        │ false   │ someuser@example.com     │
│ user        │ false   │ jean.dupont@me.com       │
│ user        │ false   │ another.user@example.com │
│ group       │ false   │                          │
│ user        │ false   │ aspera.user@gmail.com    │
╰─────────────┴─────────┴──────────────────────────╯
```

Other query parameters:

```json
{"workspace_membership_through":true,"include_indirect":true}
```

#### Example: Add all members of a workspace to another workspace

a- Get ID of first workspace

```shell
WS1='First Workspace'
WS1ID=$(ascli aoc admin workspace list --query=@json:'{"q":"'"$WS1"'"}' --select=@json:'{"name":"'"$WS1"'"}' --fields=id --format=csv)
```

b- Get ID of second workspace

```shell
WS2='Second Workspace'
WS2ID=$(ascli aoc admin workspace list --query=@json:'{"q":"'"$WS2"'"}' --select=@json:'{"name":"'"$WS2"'"}' --fields=id --format=csv)
```

c- Extract membership information

```shell
ascli aoc admin workspace_membership list --fields=manager,member_id,member_type,workspace_id --query=@json:'{"workspace_id":'"$WS1ID"'}' --format=jsonpp --out.file=ws1_members.json
```

d- Convert to creation data for second workspace:

```shell
grep -Eve '(direct|effective_manager|_count|storage|"id")' ws1_members.json|sed '/workspace_id/ s/"'"$WS1ID"'"/"'"$WS2ID"'"/g' > ws2_members.json
```

Or, using `jq`:

```shell
jq '[.[] | {member_type,member_id,workspace_id,manager,workspace_id:"'"$WS2ID"'"}]' ws1_members.json > ws2_members.json
```

e- Add members to second workspace

```shell
ascli aoc admin workspace_membership create --bulk=yes @json:@file:ws2_members.json
```

#### Example: Get users who did not log in since a date

```shell
ascli aoc admin user list --fields=email --query=@json:'{"q":"last_login_at:<2018-05-28"}'
```

```text
╭──────────────────────────╮
│ email                    │
╞══════════════════════════╡
│ John.curtis@acme.com     │
│ Jean.Dupont@tropfort.com │
╰──────────────────────────╯
```

#### Example: List **Limited** users

```shell
ascli aoc admin user list --fields=email --select=@json:'{"member_of_any_workspace":false}'
```

#### Example: Create a group, add to workspace and add user to group

- Create the group and take note of `id`

```shell
ascli aoc admin group create @json:'{"name":"group 1","description":"<DESCRIPTION>"}'
```

Group: `<GROUP_ID>`

- Get the workspace ID

```shell
ascli aoc admin workspace show %name:"<WORKSPACE_NAME>" --fields=id
```

Or (similar, but may return several entries, as it is a simple search):

```shell
ascli aoc admin workspace list --query.q="<WORKSPACE_NAME>" --fields=id
```

Workspace: <WORKSPACE_ID>

- Add group to workspace

```shell
ascli aoc admin workspace_membership create @json:'{"workspace_id":<WORKSPACE_ID>,"member_type":"group","member_id":<GROUP_ID>}'
```

- Get a user's ID

```shell
ascli aoc admin user list --query=@json:'{"q":"manu.macron@example.com"}' --fields=id --format=csv --out.level=data
```

User: <USER_ID>

- Add user to group

```shell
ascli aoc admin group_membership create @json:'{"group_id":<GROUP_ID>,"member_type":"user","member_id":<USER_ID>}'
```

#### Example: Owners and managers of a group

An owner or a manager of a group can manage its members, an owner can also modify or delete the group.
A `group_permission` gives the level `owner` or `manager` on a group to a user or a group (`entity_type` and `entity_id`).
Organization administrators are owners of all groups, without `group_permission`.

- List the owners and managers of a group (tab **Managers** of the group in the web UI)

```shell
ascli aoc admin group_permission list --query=@json:'{"group_id":<GROUP_ID>,"embed[]":["entity"],"sort":"entity_name"}' --fields=id,level,entity_type,entity.name
```

- Make a user manager of a group

```shell
ascli aoc admin group_permission create @json:'{"group_id":<GROUP_ID>,"entity_type":"user","entity_id":<USER_ID>,"level":"manager"}'
```

- Change the level of a permission (only the level can be changed)

```shell
ascli aoc admin group_permission modify <PERMISSION_ID> @json:'{"level":"owner"}'
```

- Revoke a permission

```shell
ascli aoc admin group_permission delete <PERMISSION_ID>
```

#### Example: Perform a multi Gbps transfer between two remote shared folders

In this example, a user has access to a workspace where two shared folders are located on different sites, for example, different cloud regions.

First, set up the environment (skip if already done), see [AoC configuration: Using Wizard](#aoc-configuration-using-wizard):

```shell
ascli config wizard @: url=https://sedemo.ibmaspera.com plugin=aoc preset=aoc_sedemo --username=someuser@example.com
```

This creates the option preset `aoc_sedemo` to allow seamless command line access and sets it as default for Aspera on Cloud.

Then, create two shared folders located in two regions, in your files home, in a workspace.

Then, transfer between those:

```shell
ascli -Paoc_sedemo aoc files transfer push 'IBM Cloud SJ' --to-folder='AWS Singapore' 100GB.file --ts=@json:'{"target_rate_kbps":1000000,"multi_session":10,"multi_session_threshold":1}'
```

#### Example: Delete all registration keys

```shell
ascli aoc admin client_registration_token list --fields=id --format=csv|ascli aoc admin client_registration_token delete @lines:@stdin: --bulk=yes
```

```text
╭─────┬─────────╮
│ id  │ status  │
╞═════╪═════════╡
│ 99  │ deleted │
│ 100 │ deleted │
│ 101 │ deleted │
│ 102 │ deleted │
╰─────┴─────────╯
```

#### Example: Create a tethered Node

Follow these steps to configure a new HSTS and link it to your existing Aspera on Cloud (AoC) organization.

- Retrieve the Organization Public Key

  First, obtain the organization's public key.
  This key is used to verify bearer tokens generated by your organization.
  This key remains constant for the lifetime of your Organization.

```shell
ascli aoc admin organization show --fields=oauth_token_verification_key --out.secrets=yes --out.file=mypubkey.pem
```

  It can also be retrieved from an existing node:

```shell
ascli aoc admin node do %name:'<NODE_NAME>' v3 access_keys show self --fields=token_verification_key --out.secrets=yes --out.file=mypubkey.pem
```

- Create an Access Key on the Self-Managed HSTS

  Create the local credentials on your High-Speed Transfer Server (HSTS).

> [!TIP]
> In this command, "master node credentials" allowing access key creation are used.
> The `id` and `secret` parameters are optional.
> If you omit them, you must add `--out.secrets=yes` to the command.
> Record the generated secret immediately; it cannot be retrieved later, only reset.

```shell
ascli node access_keys create @: id=<ACCESS_KEY_ID> secret=<SECRET> storage.type=local storage.path=/data/aoc token_verification_key=@file:mypubkey.pem
```

- Register the Node in AoC

  Now, register the physical server as a node object within the Aspera on Cloud administration interface.

```shell
ascli aoc admin node create @: url=https://aspera.example.com access_key=<ACCESS_KEY_ID> name=testnode1
```

- Configure Access Key Permissions

  Assign the necessary permissions to the root file ID for your new access key.
  This ensures the system and node owner have the correct authorization.

> [!TIP]
> The following two commands are executed using access key credentials.
> If the node is configured for admin user, then add options: `--username=<ACCESS_KEY_ID> --password=<SECRET>`.

```shell
ascli node access_keys do self permission / create @: access_type=user access_id='F4 System'
```

```shell
ascli node access_keys do self permission / create @: access_type=user access_id=NODE_OWNER
```

- Optional next steps

  To register an Aspera Event Journal (AEJ) as described in the HSTS manual, refer to:

  - [Create a registration key for a tethered node](#example-create-registration-key-to-register-a-tethered-node)

  - [The Aspera HSTS Operations GitHub repository](https://github.com/laurent-martin/aspera-hsts-operations/blob/main/README.md#create-a-node-registration-token).

#### Example: Create registration key to register a tethered node

The following command will create and display a secret token to register a self-managed Aspera Transfer Server:

```shell
ascli aoc admin client_registration_token create @json:'{"data":{"name":"laurentnode","client_subject_scopes":["alee","aejd"],"client_subject_enabled":true}}' --fields=token --out.secrets=yes
```

#### Example: Create an ATS Node

AoC nodes are composed of two related entities:

- An access key created on the Transfer Server (HSTS/ATS)
- A `node` resource in the AoC application.

The web UI allows creation of both entities in one shot.
For more flexibility, `ascli` allows this in two separate steps.

> [!NOTE]
> When selecting **Use existing access key** in the web UI, this skips access key creation (first step).

So, for example, the creation of a node using ATS in IBM Cloud looks like (see other example in this manual):

- Create the access key on ATS

The creation options are the ones of ATS API, refer to the [section on ATS](#ats-access-key-creation-parameters) for more details and examples.

```shell
ascli aoc admin ats access_key create @json:'{"storage":{"type":"ibm-s3","bucket":"mybucket","credentials":{"access_key_id":"<ACCESS_KEY_ID>","secret_access_key":"<SECRET>"},"path":"/"}}' --cloud=softlayer --region=eu-de
```

Once executed, the access key `id` and `secret`, randomly generated by the Node API, are displayed.

> [!NOTE]
> Once returned by the API, the secret will not be available anymore, so store it securely.
> ATS secrets can only be reset by asking IBM support.

- Create the AoC node resource

First, retrieve the ATS node address:

```shell
ascli aoc admin ats cluster show --cloud=softlayer --region=eu-de --fields=transfer_setup_url --format=csv
```

Then use the returned address for the `url` key to create the AoC Node resource:

```shell
ascli aoc admin node create @json:'{"name":"myname","access_key":"<ACCESS_KEY>","ats_access_key":true,"ats_storage_type":"ibm-s3","url":"https://ats-sl-fra-all.aspera.io"}'
```

Creation of a node with a self-managed node is similar, but the command `aoc admin ats access_key create` is replaced with `node access_keys create` on the private node itself.

#### Example: Deactivate an application in a workspace

This is a two-step procedure:

1. Find the application ID in the workspace:

   ```shell
   ascli aoc admin workspace show <WORKSPACE_ID> --query.include_aspera_apps=true --fields=packages_app.id
   ```

   Or, alternatively:

   ```shell
   ascli aoc admin application instance list --query.aspera_app_type=packages --query.workspace_id=<WORKSPACE_ID> --fields=id --out.level=data
   ```

   This displays the <APP_ID>.

2. Deactivate the application:

   ```shell
   ascli aoc admin application instance packages modify <APP_ID> @: enabled=false inherit_organization_app_settings=false
   ```

### List of files to transfer

Source files are provided as a list with the `sources` option.
By default, the list of files is provided on the command line.
See [File list](#list-of-files-for-transfers).

### Packages app

The Aspera on Cloud **Packages** app lets you assemble copies of any number of files and folders into a digital "package" and send the package to others, pretty much like a web-mail application.

> [!NOTE]
> All `aoc packages` commands operate in a workspace context. The workspace is inferred
> automatically when a default workspace is configured in the application. If no default is
> set, provide one explicitly with `--workspace=NAME`. List available workspaces with
> `ascli aoc user workspaces list`.

#### Send a Package

General syntax:

```shell
ascli aoc packages send <PACKAGE_EXTENDED_VALUE> <OPTIONS> <FILE_LIST>
```

Package creation parameters are sent as a **Command Parameter**.
See the AoC package creation API, or display an existing package in JSON to list attributes.

List allowed shared inbox destinations with:

```shell
ascli aoc packages shared_inboxes list
```

Use fields: `recipients` and/or `bcc_recipients` to provide the list of recipients: **user** or **shared inbox**:

- Provide either IDs as expected by API: `"recipients":[{"type":"dropbox","id":"<SHBOX_ID>"}]`
- or names only: `"recipients":["The Dest"]`.

ascli will resolve the list of email addresses and dropbox names to the expected type/ID list.
The lookup is case-insensitive, on the whole email (or name) of a user, or the whole name of a shared inbox: a part of it is not enough.

If a user recipient (email) is not already registered (no contact has exactly this email) and the workspace allows external users, then the package is sent to an external user, and:

- If the option `new_user_option` is `--new-user-option.package_contact=true` (**default**), then a public link is sent and the external user does not need to create an account.
- If the option `new_user_option` is `@json:{}`, then external users are invited to join the workspace.

##### Example: Send a package with one file to two users, using their email

```shell
ascli aoc packages send @json:'{"name":"<TITLE>","note":"<NOTE>","recipients":["someuser@example.com","other@example.com"]}' <FILE_PATH>
```

##### Example: Send a package to a shared inbox with metadata

```shell
ascli aoc packages send --workspace="<WORKSPACE_NAME>" @json:'{"name":"<TITLE>","recipients":["Shared Inbox With Meta"],"metadata":{"Project Id":"123","Type":"Opt2","CheckThose":["Check1","Check2"],"Optional Date":"2021-01-13T15:02:00.000Z"}}' ~/Documents/Samples/200KB.1
```

It is also possible to use identifiers and API parameters.
For example, sending to a shared inbox by ID with metadata:

```shell
ascli aoc packages send --workspace="<WORKSPACE_NAME>" @json:'{"name":"<TITLE>","recipients":[{"type":"dropbox","id":"12345"}],"metadata":[{"input_type":"single-text","name":"Project Id","values":["123"]},{"input_type":"single-dropdown","name":"Type","values":["Opt2"]},{"input_type":"multiple-checkbox","name":"CheckThose","values":["Check1","Check2"]},{"input_type":"date","name":"Optional Date","values":["2021-01-13T15:02:00.000Z"]}]}' ~/Documents/Samples/200KB.1
```

##### Example: Send a package with files from the Files app

Find files in Files app:

```shell
ascli aoc files browse /src_folder
```

```text
╭──────────────┬──────┬────────────────┬──────────────┬──────────────────────┬──────────────╮
│ name         │ type │ recursive_size │ size         │ modified_time        │ access_level │
╞══════════════╪══════╪════════════════╪══════════════╪══════════════════════╪══════════════╡
│ sample_video │ link │                │              │ 2020-11-29T22:49:09Z │ edit         │
│ 100G         │ file │                │ 107374182400 │ 2021-04-21T18:19:25Z │ edit         │
│ 10M.dat      │ file │                │ 10485760     │ 2021-05-18T08:22:39Z │ edit         │
│ Test.pdf     │ file │                │ 1265103      │ 2022-06-16T12:49:55Z │ edit         │
╰──────────────┴──────┴────────────────┴──────────────┴──────────────────────┴──────────────╯
```

To send a package with the file `10M.dat` from subfolder /src_folder:

```shell
ascli aoc files node_info /src_folder --format=json --out.level=data --out.secrets=yes | ascli aoc packages send @json:'{"name":"test","recipients":["someuser@example.com"]}' 10M.dat --transfer=@json:@stdin: --transfer.agent=node
```

#### Receive packages

The command to receive one or multiple packages is:

```shell
ascli aoc packages recv <PACKAGE_ID> [<FILE> ...]
```

Where `<PACKAGE_ID>` is the identifier of the package to receive or `ALL` to receive all packages matching the query.
Option `once_only` is supported, see below.

To download only some files from the package, add the path of the files on the command line: `[<FILE> ...]`, see option `sources`.
By default, all files in the package are downloaded, that is, `.` is used as the file list.

##### Option `package_folder`

The `package_folder` option (`Hash`) controls how downloaded packages are organized into subfolders under the path specified by `to_folder`.

- If `package_folder` is not specified or is an empty `Hash`, packages are downloaded directly into the folder defined by `to_folder`.
- If specified, packages are stored in dynamically generated subfolders.

**Supported Fields**:

| Field | Type | Description |
| ----- | ------------- | -------------------------------------------------------------------------------- |
| `fld` | `Array[String]` | List of package fields (up to 2) used to build the subfolder name. Field values are joined with `.`.<br/>Example: `["name", "id"]`. |
| `inf` | `Bool` | If `true`, creates a `<ID>.info.json` sidecar file inside the folder containing package metadata.<br/>Default: `false`. |
| `opt` | `Bool` | If `false` (default), all fields in `fld` are always used. If `true`, the first field is used unless the folder already exists.<br/>Default: `false`. |
| `seq` | `Bool` | If `true`, appends an incrementing number to the folder name when a conflict occurs.<br/>Default: `false`. |

**Examples**:

- `{"fld":["id"]}`
  - The subfolder name is the unique package ID.
  - Downloading the same package (same ID) multiple times places it in the same folder.
- `{"fld":["name"]}`
  - The subfolder name is the package name.
  - If multiple packages share the same name, their contents are downloaded into the same folder.
- `{"fld":["name","id"]}`
  - The subfolder name is `<NAME>.<ID>`.
  - This guarantees uniqueness when package names are identical.
- `{"fld":["name","id"],"opt":true}`
  - The subfolder name is initially the package name.
  - If a folder with that name already exists, the name and ID (`<NAME>.<ID>`) are used instead.
- `{"fld":["name"],"seq":true,"opt":true}`
  - The subfolder name is the package name if it does not already exist.
  - If it exists, a sequence number is appended (for example, `<NAME>.1`, `<NAME>.2`, and so on).
  - Downloading the same package multiple times results in different folders when a conflict occurs.

##### Example: Receive all packages from a given shared inbox

```shell
ascli aoc packages recv ALL --workspace=_workspace_ --once-only=yes --lock.port=12345 --query=@json:'{"dropbox_name":"_shared_inbox_name_","archived":false,"received":true,"has_content":true,"exclude_dropbox_packages":false,"include_draft":false}' --ts=@json:'{"resume_policy":"sparse_csum","target_rate_kbps":50000}'
```

To list packages that would be downloaded, without downloading them, replace `recv ALL` with `list` (keep options `once_only` and `query`).

##### Receive new packages only (Cargo)

It is possible to automatically download new packages, like using Aspera Cargo:

```shell
ascli aoc packages recv ALL --once-only=yes --lock.port=12345
```

- `ALL` (case-sensitive) will download all packages
- `--once-only=yes` keeps memory of any downloaded package in persistency files located in the configuration folder
- `--lock.port=12345` ensures that only one instance is started at the same time, to avoid running two downloads in parallel

Typically, one would execute this command on a regular basis, using the method of your choice: see [Scheduler](#scheduler).

##### Example: Content of a received Package

Some `node` operations are available for a package, such as `browse` and `find`.

To list the content of a package, use command `packages browse <PACKAGE_ID> <FOLDER>`.
Example:

```shell
ascli aoc packages browse xx5CnbeWng /
```

Use command `find` to list recursively.

For advanced users, it is also possible to pipe node information for the package and use node operations:

```shell
ascli aoc packages node_info <PACKAGE_ID> / --format=json --out.secrets=yes --out.level=data | ascli node -N --preset=@json:@stdin: access_keys do self browse /
```

#### List packages

By default, when using `aoc packages list` or `aoc packages receive ALL`, the following `query` is performed:

| Query parameter            | Value                                         |
|----------------------------|-----------------------------------------------|
| `archived`                 | `false` |
| `has_content`              | `true`  |
| `received`                 | `true`  |
| `completed`                | `true`  |
| `workspace_id`             | Set based on current workspace.               |
| `dropbox_id`               | Set according to `dropbox_name` (whole name, case-insensitive), if provided. |
| `exclude_dropbox_packages` | `true` unless `dropbox_id` is provided.       |

Parameters provided using option `query` override this query.
To remove a parameter, set it to `null`.

##### Example: List packages in a given shared inbox

When user packages are listed, the following query is used:

```json
{"archived":false,"exclude_dropbox_packages":true,"has_content":true,"received":true}
```

To list packages in a shared inbox, the query has to be specified with the shared inbox by name or its identifier.
Additional parameters can be specified, as supported by the API (to find out available filters, consult the API definition, or use the web interface in developer mode).
The current workspace is added unless specified in the query.

> [!NOTE]
> By default, `exclude_dropbox_packages` is set to `true` for user packages, and to `false` for shared inbox packages.
> This can be overridden in the query.

Using shared inbox name:

```shell
ascli aoc packages list --query=@json:'{"dropbox_name":"My Shared Inbox","archived":false,"received":true,"has_content":true,"exclude_dropbox_packages":false,"include_draft":false,"sort":"-received_at"}'
```

Using shared inbox identifier: first retrieve the ID of the shared inbox, and then list packages with the appropriate filter.

```shell
shared_box_id=$(ascli aoc packages shared_inboxes show %name:'My Shared Inbox' --format=csv --out.level=data --fields=id)
```

```shell
ascli aoc packages list --query=@json:'{"dropbox_id":"'$shared_box_id'","archived":false,"received":true,"has_content":true,"exclude_dropbox_packages":false,"include_draft":false,"sort":"-received_at"}'
```

### Files app

The Files application presents a **Home** folder to users in a given workspace.
Files located here are either user's files, or shared folders.

> [!NOTE]
> All `aoc files` commands operate in a workspace context. The workspace is inferred
> automatically when a default workspace is configured in the application. If no default is
> set, provide one explicitly with `--workspace=NAME`. List available workspaces with
> `ascli aoc user workspaces list`.
> All commands under `files` are the same as under `access_keys do self` for plugin `node`, that is, **gen4/access key** operations.

#### Download Files

The general download command is:

```shell
ascli aoc files download <SOURCE_FOLDER_PATH> <SOURCE_FILENAME_1> ...
```

That is, the first argument is the source folder, and the following arguments are the source file names in this folder.

If a single file or folder is to be downloaded, then a single argument can be provided.

```shell
ascli aoc files download <SINGLE_FILE_PATH>
```

#### Shared folders

In Aspera on Cloud (AoC), Shared Folders allow users to collaborate on content via Private or Public links.

- **Private links**: Require the collaborator to log in to access the folder.
- **Public links**: Include a passcode that allows access without an account or login.

##### Management Scopes

Shared folders can be managed through two primary administrative scopes:

- User Shared Folders: Users share personal folders with others in the same workspace using `aoc files permission`.
- Admin Shared Folders: Administrators share folders from any node in a workspace using `aoc admin node do <NODE_ID> permission`.

Technically, shared folders are managed as [permissions](https://developer.ibm.com/apis/catalog/aspera--aspera-node-api/Introduction) on a specific node.
When a permission is created, AoC generates a link in the recipient's home folder to that shared folder.

##### Permission Payloads

When creating a Shared Folder, `ascli` expects a `Hash` payload (typically passed via `@json:` or `@:`) similar to the one used at API level.

**API-level Payload Example**:

```json
{
  "file_id": "50",
  "access_levels": ["list","read","write","delete","mkdir","rename","preview"],
  "access_type": "user",
  "access_id": "john@example.com",
  "tags": {...}
}
```

**Field Mapping & Helper Fields**:

`ascli` automatically populates (Auto) several native fields and provides helper fields to simplify the process:

| Field           | Type     | Description                                                          |
|-----------------|----------|----------------------------------------------------------------------|
| `file_id`       | Native<br/>Auto     | The ID of the folder, automatically resolved from the path provided in the command. |
| `access_levels` | Native<br/>Optional | List of access levels to set for the shared folder.<br/>Defaults to full access. |
| `tags`          | Native<br/>Auto     | Set with expected values for AoC: username who creates, and workspace in which the shared folder is created. |
| `access_type`   | Native<br/>Required | Type of access, such as `user`, `group`, or `workspace`.<br/>Can be set with parameter `with`. |
| `access_id`     | Native<br/>Required | ID of the user, group, or workspace (see `with`) |
| `with`          | `ascli`           | Recipient of shared folder. Can be the email or name of a user, a group name, or a workspace name: the whole value, case-insensitive.<br/>`ascli` will resolve the name to the proper type and ID in fields `access_type` and `access_id`.<br/>If the value is the empty string, then it declares the shared folder in the workspace (first action to do, see below). |
| `link_name`     |  `ascli`          | Name of the link file created in the user's home folder for private links. |
| `as`            |  `ascli`          | Name of the link file created in the user's home folder for admin shared folders. |

To declare or create the shared folder in the workspace, a special value for `access_id` is used: `ASPERA_ACCESS_KEY_ADMIN_WS_[workspace ID]`, with an `access_type` of `user`.
This is conveniently set by `ascli` using an **empty string** for field `with`.
To share a folder with a different user, special tags are set, but this is conveniently done by `ascli` using the `as` field.

##### User Shared Folders

Personal shared folders, created by users in a workspace, follow the syntax:

```shell
ascli aoc files permission --workspace=<WORKSPACE_NAME> <PATH_TO_FOLDER> ...
```

> [!NOTE]
> The workspace is identified by name, and folder by path, relative to the user's home.
> To use an identifier instead, one can use the [percent selector](#percent-selector), like `%id:<WS_ID>`.

##### Admin Shared Folders

Admin shared folders, created by administrators in a workspace, follow the syntax:

```shell
ascli aoc admin node do <NODE_ID> permission --workspace=<WORKSPACE_NAME> <PATH_TO_FOLDER>
```

> [!TIP]
> The node is identified by identifier.
> To use a name instead, one can use the [percent selector](#percent-selector), like `%name:"<NODE_NAME>"`.
> The folder is identified by its path; a file ID can be specified instead, with `%id:123`.
> If the ID is left blank: `%id:`, then it means `*`, that is, "all".

##### Example: List permissions on a user shared folder

```shell
ascli aoc files permission /shared_folder_test1 list
```

##### Example: Share a personal folder with other users

```shell
ascli aoc files permission /shared_folder_test1 create @json:'{"with":"john@example.com"}'
```

##### Example: Revoke shared access

```shell
ascli aoc files permission /shared_folder_test1 delete 6161
```

##### Example: Public and Private short links

They can be managed with commands:

```shell
ascli aoc files short_link <PATH_TO_FOLDER> private create
ascli aoc files short_link <PATH_TO_FOLDER> private list
ascli aoc files short_link <PATH_TO_FOLDER> public create @json:'{...}'
ascli aoc files short_link <PATH_TO_FOLDER> public list
ascli aoc files short_link <PATH_TO_FOLDER> public delete <ID>
ascli aoc files short_link <PATH_TO_FOLDER> public modify <ID> @json:'{...}'
```

Only `public` short links can be modified.
An optional payload can be provided at creation, for example to protect with a password, set an expiry date or set the access level.

A password can be provided on `create` and `modify` for `public` links:

```json
{"password":"<PASSWORD>"}
```

To remove a password:

```json
{"password_enabled":false}
```

By default, access level is set to `edit`.
Change the default access level by providing the parameter: `access_levels` in payload.
`access_levels` can be:

- A single `String`: one of the shortcuts: `edit`, `preview`, `download`, `upload`.
- An Array: any custom combination of: `delete`, `list`, `mkdir`, `preview`, `read`, `rename`, `write`.

For example:

```json
{"access_levels":"upload"}
```

```json
{"access_levels":["list","rename"]}
```

An expiration date can be set with parameter `expires_at`, using [ISO 8601](https://en.wikipedia.org/wiki/ISO_8601) format.
For example, `2025-08-29T08:10:31.000Z`.
If only a date is provided, for example: `2025-08-29`, it will be set to midnight UTC of that date, that is, `2025-08-29T00:00:00.000Z`.

##### Example: Create a workspace admin shared folder

First, identify the node ID where the shared folder will be created.

To get the node ID of the default node for workspace `<WORKSPACE_NAME>`, use the command:

```shell
ascli aoc admin workspace show %name:'<WORKSPACE_NAME>' --fields=node_id
```

> [!TIP]
> This syntax first lists workspaces using API selector `q`,
> and then performs an exact match on the specified field: `name`.

Alternatively:

```shell
ascli aoc admin workspace list --select.name="<WORKSPACE_NAME>" --fields=node_id
```

> [!TIP]
> This syntax lists all workspaces,
> and then performs an exact match on the specified field: `name`.

Alternatively:

```shell
ascli aoc admin workspace list --query.q="<WORKSPACE_NAME>" --fields=node_id
```

> [!TIP]
> This syntax first lists workspaces using API selector `q`.
> It may return several items as the query is case insensitive and made on several fields as substring.

Or select a node identifier manually from the list of nodes:

```shell
ascli aoc admin node list --fields=id,name
```

In the following commands, replace:

- `<NODE_ID>` with the node ID, or with `%name:<NODE_NAME>`.
- `<WORKSPACE_NAME>` with the workspace name, or with `%id:<WORKSPACE_ID>`.
- `<FOLDER_PATH>` with the path of the folder to share on the node (for example, `/my_folder` or `my_folder`). It can also be a folder deeper than level 1.

If the shared folder does not exist, then create it:

```shell
ascli aoc admin node do <NODE_ID> mkdir <FOLDER_PATH>
```

Create the shared folder in workspace `<WORKSPACE_NAME>` (set `with` to empty string, or do not specify it).
**Optionally**, use `as` to set the name of the shared folder if different from the folder name on the node.
For other options, refer to the previous section on shared folders.

```shell
ascli aoc admin node do <NODE_ID> permission <FOLDER_PATH> create @json:'{"with":"","as":"folder_for_users"}' --workspace="<WORKSPACE_NAME>"
```

> [!NOTE]
> The previous command only declares the shared folder in the workspace, but does not share it with anybody.

To share with a user, group, or workspace, use the `with` parameter with the name of a resource to share with (non-empty value).
The `"with"` parameter will perform a lookup, and set fields `access_type` and `access_id` accordingly.
The native fields `access_type` and `access_id` can also be used, instead of `with`.

```shell
ascli aoc admin node do <NODE_ID> permission <FOLDER_PATH> create @json:'{"with":"john@example.com","as":"folder_for_one_user"}' --workspace="<WORKSPACE_NAME>"
```

```shell
ascli aoc admin node do <NODE_ID> permission <FOLDER_PATH> create @json:'{"with":"group 1","as":"folder_for_a_group"}' --workspace="<WORKSPACE_NAME>"
```

```shell
ascli aoc admin node do <NODE_ID> permission <FOLDER_PATH> create @json:'{"with":"<WORKSPACE_NAME>","as":"folder_for_all_workspace"}' --workspace="<WORKSPACE_NAME>"
```

> [!NOTE]
> In the previous commands, field `as` is optional.

##### Example: List all workspace admin shared folders in a workspace

```shell
ascli aoc admin workspace shared_folder %name:'<WORKSPACE_NAME>' list
```

```text
╭───────┬───────────┬─────────┬─────────┬───────────┬──────────────────────────────────────╮
│ id    │ node_name │ node_id │ file_id │ file.path │ tags.aspera.files.workspace.share_as │
╞═══════╪═══════════╪═════════╪═════════╪═══════════╪══════════════════════════════════════╡
│ 198   │ eudemo    │ 8666    │ 2465    │ /project1 │                                      │
│ 785   │ eudemo    │ 8666    │ 9       │ /folder2  │ project2                             │
│ 4788  │ eudemo    │ 8666    │ 3691    │ /backup   │                                      │
╰───────┴───────────┴─────────┴─────────┴───────────┴──────────────────────────────────────╯
```

To list members:

```shell
ascli aoc admin workspace shared_folder %name:'<WORKSPACE_NAME>' member 198 list
```

```text
╭─────────────┬──────────────────────────────────┬──────────────┬──────────────────────╮
│ access_type │ access_id                        │ access_level │ last_updated_at      │
╞═════════════╪══════════════════════════════════╪══════════════╪══════════════════════╡
│ user        │ ASPERA_ACCESS_KEY_ADMIN_WS_45071 │ edit         │ 2020-11-29T22:48:49Z │
│ group       │ 160270                           │ edit         │ 2024-05-13T15:58:02Z │
╰─────────────┴──────────────────────────────────┴──────────────┴──────────────────────╯
```

If you have the node ID of the shared folder, then it is equivalent to:

```shell
ascli aoc admin node do 8666 permission /project1 list --query=@json:'{"tag":"aspera.files.workspace.id=<WORKSPACE_ID>"}'
```

##### Example: List all workspace admin shared folders on a node

First get the workspace identifier:

```shell
ascli aoc admin workspace list --select=@json:'{"name":"<WORKSPACE_NAME>"}' --fields=id
```

```text
<WORKSPACE_ID>
```

Then, identify the node ID on which to list, see previous section.

Finally, list all shared folders, as permissions:

```shell
ascli aoc admin node do <NODE_ID> permission %id: list --query=@json:'{"access_type":"user","access_id":"ASPERA_ACCESS_KEY_ADMIN_WS_<WORKSPACE_ID>"}'
```

> [!NOTE]
> See Node API: `GET /permissions` for all `query` options.
> The folder identifier is left empty `%id:`, to apply to all folders.

#### Cross Organization transfers

It is possible to transfer files directly between organizations without having to first download locally and then upload...

Although optional, the creation of [Option Preset](#option-preset) is recommended to avoid placing all parameters in the command line.

Procedure to send a file from org1 to org2:

- Get access to Organization 1 and create an [Option Preset](#option-preset), for example `org1` (for instance, using the [Wizard](#wizard))
- Check that access works and locate the source folder `<SOURCE_FOLDER>` and the file `<SOURCE_FILE>` in it, for example, using command `files browse`
- Get access to Organization 2 and create an [Option Preset](#option-preset), for example `org2`
- Check that access works and locate the destination folder `<DEST_FOLDER>`
- Execute the following:

```shell
ascli -Porg1 aoc files node_info <SOURCE_FOLDER> --format=json --out.level=data --out.secrets=yes | ascli -Porg2 aoc files upload <SOURCE_FILE> --to-folder=<DEST_FOLDER> --transfer=@json:@stdin: --transfer.agent=node
```

Explanation:

- `ascli` is the command executed by the shell
- `-Porg1` loads options for preset `org1` (URL and credentials)
- `aoc` uses the Aspera on Cloud plugin
- `files node_info <SOURCE_FOLDER>` generates transfer information for the source folder: Node API URL, credentials and root file ID, suitable for the next command
- `--format=json` formats the output as JSON (instead of the default text table)
- `--out.level=data` displays only the result, removing other information such as workspace name
- `|` pipes the standard output of the first command into the second one
- `-Porg2 aoc` uses the Aspera on Cloud plugin and loads credentials for `org2`
- `files upload <SOURCE_FILE> --to-folder=<DEST_FOLDER>` uploads the file `<SOURCE_FILE>` (located in `<SOURCE_FOLDER>` of `org1`) to `<DEST_FOLDER>` in `org2`
- `--transfer=@json:@stdin:` reads the Node API information from standard input (JSON) and uses it as parameters of the transfer agent
- `--transfer.agent=node` selects the `node` transfer agent: the source node of `org1` pushes the file to `org2`

#### Find Files

The command `aoc files find` allows searching for files in a given workspace.

It works also on `node` resource:

```shell
ascli aoc admin node do %name:'<NODE_NAME>' find ...
```

For instructions, refer to section `find` for plugin `node`.

### Tested commands for `aoc`

> [!NOTE]
> Add `ascli aoc` in front of the following commands:

```shell
admin analytics application_events
admin analytics files organization '' <ID>
admin analytics transfers organization --query=@json:'{"status":"completed","direction":"receive","limit":2}' --notify.to=my_email_external --notify.template=@ruby:'%Q{From: <%=from_name%> <<%=from_email%>>\nTo: <<%=to%>>\nSubject: <%=ev["files_completed"]%> files received\n\n<%=ev.to_yaml%>}'
admin analytics transfers users --once-only=yes
admin app_collaborator list
admin application instance list
admin application instance list --query.aspera_app_type=files
admin application instance list --query.organization_apps=true
admin application membership list
admin application types
admin ats access_key create --cloud=aws --region=my_region @json:'{"id":"ak_aws_aoc","name":"my test key AWS","storage":{"type":"aws_s3","bucket":"my_bucket","credentials":{"access_key_id":"<ACCESS_KEY>","secret_access_key":"<SECRET_KEY>"},"path":"/"}}'
admin ats access_key create --cloud=softlayer --region=my_region @: id=ak1ibmcloud secret=<SECRET> 'name="my test key"' storage.type=ibm-s3 storage.bucket=my_bucket storage.credentials.access_key_id=<ACCESS_KEY> storage.credentials.secret_access_key=<SECRET_KEY> storage.path=/
admin ats access_key delete ak1ibmcloud
admin ats access_key list --fields=name,id
admin ats access_key node ak1ibmcloud --secret=<SECRET> browse /
admin ats cluster clouds
admin ats cluster list
admin ats cluster show --cloud=aws --region=eu-west-1
admin ats cluster show 1f412ae7-869a-445c-9c05-02ad16813be2
admin auth_providers list
admin auth_providers show <ID>
admin bearer_token --out.level=data --out.secrets=yes
admin client list
admin client_access_key list
admin client_authorization list
admin client_registration_token create @json:'{"data":{"name":"test_client_reg1","client_subject_scopes":["alee","aejd"],"client_subject_enabled":true}}'
admin client_registration_token delete <ID>
admin client_registration_token list
admin configuration_policy list
admin configuration_policy show <ID>
admin connect_suppressed_permission list
admin contact list
admin distribution_list create @json:'{"name":"test_dl_ascli","owner_type":"user","owner_id":"<AOC_ADM_DL_OWNER>"}'
admin distribution_list delete %name:test_dl_ascli_2
admin distribution_list list
admin distribution_list modify %name:test_dl_ascli @json:'{"name":"test_dl_ascli_2"}'
admin distribution_list_membership create @json:'{"distribution_list_id":"<ID>","member_type":"email","member_id":"test.ascli@example.com"}' --fields=id
admin distribution_list_membership delete <AOC_ADM_DL_MEMBER_CREATE>
admin distribution_list_membership list --query=@json:'{"distribution_list_id":"<ID>"}'
admin dropbox join_request %name:my_shared_inbox_name list
admin dropbox list
admin dropbox_membership list
admin email_template effective --query=@json:'{"source_type":"organization","source_id":"<ID>","email_type":"invitation"}'
admin email_template list --query.max=5
admin file_deletion_policy show --query=@json:'{"node_id":"<AOC_ADM_FDP_NODE>"}'
admin group list
admin group_membership list --fields=id,group.name,member_type,member.name --query=@json:'{"max":50,"per_page":50,"embed[]":["group","member"],"sort":"member.name"}'
admin group_permission list --fields=id,group.name,level,entity_type,entity_id,entity.name --query=@json:'{"max":50,"per_page":50,"embed[]":["group","entity"],"sort":"group_name"}'
admin integrations list
admin kms_profile list
admin network_policy access_control_rule %name:test_np_ascli create <AOC_ADM_FDP_NODE>
admin network_policy access_control_rule %name:test_np_ascli list
admin network_policy create @json:'{"name":"test_np_ascli","initiation_policy_type":"listed","access_control_type":"allow_following"}'
admin network_policy delete %name:test_np_ascli
admin network_policy initiation_rule %name:test_np_ascli create <AOC_ADM_FDP_NODE>
admin network_policy initiation_rule %name:test_np_ascli delete <ID>
admin network_policy list
admin network_policy show <ID>
admin node bearer_token %name:my_node_name user:all
admin node do %name:my_node_name --secret=<AK_SECRET> browse /
admin node do %name:my_node_name --secret=<AK_SECRET> browse /folder_sub --node-api.cache=false
admin node do %name:my_node_name --secret=<AK_SECRET> delete /folder1
admin node do %name:my_node_name --secret=<AK_SECRET> delete /folder_sub
admin node do %name:my_node_name --secret=<AK_SECRET> mkdir /folder1
admin node do %name:my_node_name --secret=<AK_SECRET> mkdir /folder_sub
admin node do %name:my_node_name --secret=<AK_SECRET> sync pull /tst_aoc_dynkey --to-folder=/data/local_sync @json:'{"reset":true}'
admin node do %name:my_node_name --secret=<AK_SECRET> v3 access_key create @json:'{"id":"test-sub-1","storage":{"path":"/folder_sub"}}'
admin node do %name:my_node_name --secret=<AK_SECRET> v3 access_key delete test-sub-1
admin node do %name:my_node_name --secret=<AK_SECRET> v3 events
admin node do %name:my_node_name delete test_shared_folder
admin node do %name:my_node_name mkdir test_shared_folder
admin node do %name:my_node_name perm test_shared_folder create @json:'{"with":"","as":"other_name_shared"}' --workspace=my_workspace_shared_inbox
admin node do %name:my_node_name perm test_shared_folder create @json:'{"with":"my_user_email","as":"other_name_shared"}' --workspace=my_workspace_shared_inbox
admin node do %name:my_node_name perm test_shared_folder create @json:'{"with":"my_user_group","as":"other_name_shared"}' --workspace=my_workspace_shared_inbox
admin node list
admin operation list
admin organization modify @json:'{"name":"<AOC_ADM_ORG_NAME>"}'
admin organization show
admin package list --http.read_timeout=120.0
admin saml_configuration create @json:'{"name":"test_saml_ascli","enabled":false,"sso_target_url":"https://idp.example.com/saml/sso","fingerprint":"00:01:02:03:04:05:06:07:08:09:0A:0B:0C:0D:0E:0F:10:11:12:13","attribute_mapping":{"email":"email","first_name":"given_name","last_name":"surname","member_of":"groups"}}'
admin saml_configuration delete %name:test_saml_ascli
admin saml_configuration list
admin saml_configuration modify %name:test_saml_ascli @json:'{"login_text":"Sign in with test SAML"}'
admin saml_configuration show %name:test_saml_ascli
admin self show
admin short_link list
admin subscription account
admin subscription usage
admin subscription usage MONTH
admin trend_micro_profile list
admin user list
admin user list --out.query='[?ats_admin].{name: name, email: email}'
admin user modify %name:my_user_email @: deactivated=false
admin user notifications %name:my_user_email show
admin user preferences %name:my_user_email show
admin user shared_folders %name:my_user_email --http.read_timeout=300
admin watermark_profile list
admin workspace dropbox %name:my_other_workspace list
admin workspace list
admin workspace shared_folder %name:my_other_workspace list
admin workspace shared_folder %name:my_other_workspace member <ID> list
admin workspace shared_folder %name:my_other_workspace node <ID> browse /
admin workspace_membership list
admin workspace_membership list --fields=ALL --query=@json:'{"page":1,"per_page":50,"embed":"member","inherited":false,"workspace_id":11363,"sort":"name"}'
automation workflow action <ID> create @: name=toto
automation workflow create @: name=test_workflow
automation workflow delete <ID>
automation workflow details <ID>
automation workflow export <ID>
automation workflow list
automation workflow list --query.show_org_workflows=@val:true
automation workflow list --select.name=test_workflow --fields=id
bearer_token --out.level=data --out.secrets=yes
files bearer /
files bearer_token_node / --cache-tokens=no
files browse /
files browse / --url=<PRIVATE_LINK_SHARED_FOLDER>
files browse / --url=<PUBLIC_LINK_FOLDER_NO_PASS>
files browse / --url=<PUBLIC_LINK_FOLDER_WITH_PASS> --password=<PUBLIC_LINK_FOLDER_PASSWORD>
files browse my_remote_file
files browse my_remote_folder
files browse my_remote_folder/
files cat test-dst/test_file.bin
files delete /test-src
files download --to-folder=. test-dst/test_file.bin test-dst/test_file.bin
files download --transfer.agent=connect test-dst/test_file.bin
files download --transfer.agent=desktop test-dst/test_file.bin
files find /sample_video
files find /sample_video '\.partial$'
files find /sample_video @ruby:'->(f){f["type"].eql?("file")}'
files mkdir /test-src
files modify /some_folder @: mount_point=false
files permission my_test_folder list
files rename /some_folder test-dst
files short_link /test-dst private create
files short_link /test-dst private list
files short_link /test-dst public create @: access_levels.0=mkdir access_levels.1=write --fields=id
files short_link /test-dst public modify <AOC_SHORT_LINK_PUB_CREATE> @: access_levels=edit
files show %id:<ID>
files show /
files show test-dst/test_file.bin
files sync admin status /data/local_sync
files sync pull /test-dst --to-folder=/data/local_sync @json:'{"reset":true,"transport":{"target_rate":my_bps}}'
files thumbnail my_test_folder/video_file.mpg
files thumbnail my_test_folder/video_file.mpg --query.text=true --query.double=true
files transfer push /test-src --to-folder=/test-dst test_file.bin
files upload --to-folder=/ test_file.bin --url=<PUBLIC_LINK_FOLDER_NO_PASS>
files upload --to-folder=/test-src test_file.bin
files upload --to-folder=/test-src test_file.bin test_file.bin
files upload test_file.bin --to-folder=/tst_dynkey --dynamic-key=auto
files v3 info
gateway @: url=https://localhost:12347/aspera/faspex
organization
organization --format=image --fields=background_image_url --ui=text
organization --url=<PUBLIC_LINK_RECV_FROM_AOC_USER>
packages browse <ID> /
packages download_counts <ID>
packages list
packages list --query=@json:'{"dropbox_name":"my_shared_inbox_name","sort":"-received_at","archived":false,"received":true,"has_content":true,"exclude_dropbox_packages":false}'
packages receive <ID> --to-folder=.
packages receive <ID> --to-folder=. /
packages receive ALL --once-only=yes --to-folder=. --query.max=5 --lock.port=50101 --package-folder.fld.0=name --package-folder.fld.1=id --package-folder.opt=true
packages receive ALL --once-only=yes --to-folder=. --query.max=5 --lock.port=50101 --query=@json:'{"dropbox_name":"my_shared_inbox_name","archived":false,"received":true,"has_content":true,"exclude_dropbox_packages":false,"include_draft":false}' --ts=@json:'{"resume_policy":"sparse_csum","target_rate_kbps":50000}'
packages receive ALL --url=<PUBLIC_LINK_RECV_FROM_AOC_USER> --to-folder=.
packages receive INIT --once-only=yes --query.dropbox_name=my_shared_inbox_name
packages send --workspace=my_workspace_shared_inbox --validate-metadata=yes @json:'{"name":"package title","recipients":["my_shared_inbox_meta"],"metadata":[{"input_type":"single-text","name":"Project Id","values":["123"]},{"input_type":"single-dropdown","name":"Type","values":["Opt2"]},{"input_type":"multiple-checkbox","name":"CheckThose","values":["Check1","Check2"]},{"input_type":"date","name":"Optional Date","values":["2021-01-13T15:02:00.000Z"]}]}' test_file.bin
packages send --workspace=my_workspace_shared_inbox --validate-metadata=yes @json:'{"name":"package title","recipients":["my_shared_inbox_meta"],"metadata":{"Project Id":"456","Type":"Opt2","CheckThose":["Check1","Check2"],"Optional Date":"2021-01-13T15:02:00.000Z"}}' test_file.bin
packages send --workspace=my_workspace_shared_inbox @json:'{"name":"package title","recipients":["my_shared_inbox_name"]}' test_file.bin
packages send @: 'name=package title' END test_file.bin --url=<PUBLIC_LINK_SEND_AOC_USER> --password=<PUBLIC_LINK_SEND_USE_PASS>
packages send @: 'name=package title' END test_file.bin --url=<PUBLIC_LINK_SEND_SHARED_INBOX>
packages send @: 'name=package title' recipients.0=my_username 'note=some notes' END test_file.bin
packages send @json:'{"name":"package title","recipients":["my_email_external"]}' --new-user-option.package_contact=true test_file.bin
packages shared_inboxes list
packages shared_inboxes short_link public %name:my_shared_inbox_name create --fields=id
packages shared_inboxes short_link public %name:my_shared_inbox_name delete <AOC_SHARED_INBOX_SHORT_LINK_CREATE>
packages shared_inboxes short_link public %name:my_shared_inbox_name list
packages shared_inboxes short_link public %name:my_shared_inbox_name modify <AOC_SHARED_INBOX_SHORT_LINK_CREATE> @: password=<PUBLIC_LINK_FOLDER_PASSWORD>
packages shared_inboxes short_link public %name:my_shared_inbox_name show <AOC_SHARED_INBOX_SHORT_LINK_CREATE>
packages shared_inboxes show %name:my_shared_inbox_name
packages show '%name:package title'
remind --username=my_user_email --url=https://aoc.example.com/path
servers --url=https://aoc.example.com/path
tier_restrictions
user contacts list
user file_upload_notifications list
user pref modify @: default_language=en-us
user pref show
user profile modify @: 'name=dummy change'
user profile show
user workspaces current
user workspaces list
```

## Plugin: `ats`: IBM Aspera Transfer Service

ATS is usable either:

- From an AoC subscription: `ascli aoc admin ats`: use AoC authentication

- Or from an IBM Cloud subscription: `ascli ats`: use IBM Cloud API key authentication

### IBM Cloud ATS: Creation of API key

> [!NOTE]
> If you are using ATS as part of AoC, then authentication is through AoC, not IBM Cloud.
> See the AoC section instead.

This section is about using ATS with an IBM Cloud subscription.

First get your IBM Cloud API key.
For instance, it can be created using the IBM Cloud web interface, or using command line:

```shell
ibmcloud iam api-key-create <KEY_NAME> -d '<DESCRIPTION>'
```

```text
OK
API key <KEY_NAME> was created

Please preserve the API key! It cannot be retrieved after it's created.

Name          <KEY_NAME>
Description   <DESCRIPTION>
Created At    2019-09-30T12:17+0000
API Key       <API_KEY>
Locked        false
UUID          ApiKey-05b8fadf-e7fe-abcd-93a9-6fd348c5ab1f
```

References:
<!-- spellchecker: disable -->

- [IBM Cloud Managing user API keys](https://cloud.ibm.com/docs/account?topic=account-userapikey&interface=cli)
- [IBM Aspera on Cloud regions](https://ibmaspera.com/help/cloud_platforms_and_regions_supported)

<!-- spellchecker: enable -->

Then, to register the key by default for the `ats` plugin, create a preset.
Execute:

```shell
ascli config preset set <PRESET_NAME> @: ibm_api_key=<API_KEY>
```

```shell
ascli config preset set default ats <PRESET_NAME>
```

```shell
ascli ats api_key instances
```

```text
aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
```

```shell
ascli config preset set <PRESET_NAME> @: instance=aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee
```

```shell
ascli ats api_key create --out.secrets=yes
```

```text
╭────────┬──────────────╮
│ field  │ value        │
╞════════╪══════════════╡
│ id     │ <ATS_KEY>    │
│ secret │ <ATS_SECRET> │
╰────────┴──────────────╯
```

```shell
ascli config preset set <PRESET_NAME> @: ats_key=<ATS_KEY> ats_secret=<ATS_SECRET>
```

### ATS Access key creation parameters

When creating an ATS access key, the creation parameters are provided as a positional argument of `access_key create`, as a `Hash` [Extended Value](#extended-value-syntax).
If key `transfer_server_id` is not provided, the transfer server is selected with options `cloud` and `region`.
Those are directly the parameters expected by the [ATS API](https://developer.ibm.com/apis/catalog?search=%22Aspera%20ATS%20API%22).

### Misc. Examples

Example: create access key on IBM Cloud (Softlayer):

```shell
ascli ats access_key create @json:'{"storage":{"type":"softlayer_swift","container":"_container_name_","credentials":{"api_key":"<SECRET>","username":"_name_:_usr_name_"},"path":"/"},"id":"_optional_id_","name":"_optional_name_"}' --cloud=softlayer --region=ams
```

Example: create access key on AWS:

```shell
ascli ats access_key create @json:'{"id":"<ACCESS_KEY>","name":"laurent key AWS","storage":{"type":"aws_s3","bucket":"my-bucket","credentials":{"access_key_id":"<ACCESS_KEY_ID>","secret_access_key":"<SECRET>"},"path":"/laurent"}}' --cloud=aws --region=eu-west-1
```

Example: create access key on Azure SAS:

```shell
ascli ats access_key create @json:'{"id":"<ACCESS_KEY>","name":"laurent key azure","storage":{"type":"azure_sas","credentials":{"shared_access_signature":"https://containername.blob.core.windows.net/blobname?sr=c&..."},"path":"/"}}' --cloud=azure --region=eastus
```

> [!NOTE]
> The blob name is mandatory after the server address and before the parameters, and parameter `sr=c` is mandatory.

Example: create access key on Azure:

```shell
ascli ats access_key create @json:'{"id":"<ACCESS_KEY>","name":"laurent key azure","storage":{"type":"azure","credentials":{"account":"myaccount","key":"<ACCESS_KEY>","storage_endpoint":"myblob"},"path":"/"}}' --cloud=azure --region=eastus
```

Delete all access keys:

```shell
ascli ats access_key list --fields=id --format=csv | ascli ats access_key delete @lines:@stdin: --bulk=yes
```

The parameters provided to ATS for access key creation are the ones of [ATS API](https://developer.ibm.com/apis/catalog?search=%22aspera%20ats%22) for the `POST /access_keys` endpoint.

### Tested commands for `ats`

> [!NOTE]
> Add `ascli ats` in front of the following commands:

```shell
access_key cluster ak2ibmcloud --secret=<SECRET>
access_key create --cloud=aws --region=my_region @json:'{"id":"ak_aws","name":"my test key AWS","storage":{"type":"aws_s3","bucket":"my_bucket","credentials":{"access_key_id":"<ACCESS_KEY>","secret_access_key":"<SECRET_KEY>"},"path":"/"}}'
access_key create --cloud=softlayer --region=my_region @json:'{"id":"ak2ibmcloud","secret":"<SECRET>","name":"my test key","storage":{"type":"ibm-s3","bucket":"my_bucket","credentials":{"access_key_id":"<ACCESS_KEY>","secret_access_key":"<SECRET_KEY>"},"path":"/"}}'
access_key delete ak2ibmcloud
access_key entitlement ak2ibmcloud
access_key list --fields=name,id
access_key node ak2ibmcloud --secret=<SECRET> sync pull /tst_ats_sync --to-folder=/data/local_sync @json:'{"reset":true}'
access_key node ak2ibmcloud browse / --secret=<SECRET>
access_key show ak2ibmcloud
api_key create
api_key instances
api_key list
aws_trust_policy --region=us-east-1
cluster clouds
cluster list
cluster show --cloud=aws --region=eu-west-1
cluster show 1f412ae7-869a-445c-9c05-02ad16813be2
```

## Plugin: `server`: IBM Aspera High Speed Transfer Server (SSH)

The `server` plugin is used for operations on Aspera HSTS using SSH authentication.

It is the original way of accessing an Aspera Server, often used for **server to server** transfers.
An SSH session is established, authenticated with either a password or an SSH private key.
Then, commands `ascp` (for transfers) and `ascmd` (for file operations) are executed.

> [!IMPORTANT]
> If you have Node API credentials, or Access Key/Secret, use the plugin: `node`.
> This plugin is exclusively using SSH credentials.

The URL to be provided with option `url` shall be like `ssh://<SERVER_ADDRESS>:33001`, then option `username` is used to specify the transfer user, and finally either option `password` or `ssh_keys` (with one or several paths) for the authentication.

Typically:

```shell
ascli server --url=ssh://hsts.example.com:33001 --username=john --password=<PASSWORD> ...
```

```shell
ascli server --url=ssh://hsts.example.com:33001 --username=john --ssh-keys=~/.ssh/id_rsa ...
```

### Tested commands for `server`

> [!NOTE]
> Add `ascli server` in front of the following commands:

```shell
browse /
browse / --password @none: --ssh.number_of_password_prompts=0 --ssh-keys=<SERV_KEY_PATH>
browse my_inside_folder/test_file.bin
browse my_upload_folder/target_hot
cp my_inside_folder/test_file.bin my_upload_folder/200KB.2
delete my_inside_folder
delete my_upload_folder/to.delete
df
download my_inside_folder/test_file.bin --to-folder=. --transfer=@json:'{"wss":false,"resume":{"iter_max":1}}'
download my_large_file --to-folder=my_upload_folder --transfer.agent=node --ts.resume_policy=none
du /
health transfer --to-folder=my_upload_folder
health transfer --to-folder=my_upload_folder --format=nagios
info
md5sum my_inside_folder/test_file.bin
mkdir my_inside_folder --log.type=stdout
mkdir my_upload_folder/target_hot
mv my_upload_folder/200KB.2 my_upload_folder/to.delete
sync admin file_info --sql='WHERE state=19' /data/local_sync
sync admin file_info /data/local_sync
sync admin overview /data/local_sync
sync admin query --sql='SELECT name FROM sqlite_master WHERE type='table'' /data/local_sync
sync admin status /data/local_sync
sync pull my_inside_folder --to-folder=/data/local_sync @: name=serv_sync_pull_conf
sync pull my_inside_folder --to-folder=/data/local_sync @json:'{"name":"serv_sync_pull_conf","reset":true,"transport":{"target_rate":my_bps}}'
upload 'faux:///test.bin?1k' --to-folder=my_upload_folder
upload 'faux:///test.bin?1m' --to-folder=my_upload_folder --ts.target_rate=500m
upload --sources=@ts --transfer.ascp_args=@list:,--file-list,file_list.txt --to-folder=my_inside_folder
upload --sources=@ts --transfer.ascp_args=@list:,--file-pair-list,file_pair_list.txt
upload --sources=@ts --ts=@json:'{"paths":[{"source":"test_file.bin","destination":"my_inside_folder/other_name_4"}]}' --transfer.agent=transferd
upload --src-type=pair --sources=@json:'["test_file.bin","my_inside_folder/other_name_3"]' --transfer.quiet=false
upload --src-type=pair test_file.bin my_inside_folder/other_name_2 --notify.to=my_email_external '--transfer.ascp_args=@list: -l 100m'
upload --src-type=pair test_file.bin my_upload_folder/other_name_5 --ts=@json:'{"cipher":"aes-192-gcm","content_protection":"encrypt","content_protection_password":"<PASSWORD>","cookie":"biscuit","create_dir":true,"delete_before_transfer":false,"delete_source":false,"exclude_newer_than":"-1","exclude_older_than":"-10000","fasp_port":33001,"http_fallback":false,"multi_session":0,"overwrite":"diff+older","precalculate_job_size":true,"preserve_access_time":true,"preserve_creation_time":true,"rate_policy":"fair","resume_policy":"sparse_csum"}'
upload --to-folder=my_upload_folder/target_hot --lock.port=50101 --transfer.ascp_args=@list:,--remove-after-transfer,--remove-empty-directories,--exclude-newer-than=-8,--src-base,hot_folder hot_folder
upload /test_file.bin --to-folder=my_upload_folder --transfer.agent=node --transfer.url=http://localhost:12348 --transfer.username=sim --transfer.password=<PASSWORD>
upload test_file.bin --to-folder=my_inside_folder --ts=@json:'{"multi_session":3,"multi_session_threshold":1,"resume_policy":"none","target_rate_kbps":100000}' --transfer=@json:'{"spawn_delay_sec":2.5,"multi_incr_udp":false}' --progress-bar=yes
```

The file commands (`ls`, `rm`, `mkdir`, ...) are executed by `ascmd`, which processes all the paths given, even after one failed, and reports each failed path with its error.
The exit code (see [Exit status](#exit-status)) is then `4` when the file or folder is not found, `3` when the access is refused (permissions, or a path outside the docroot), else `7`.
With several paths, it is `4` or `3` only when all failed for that reason.

### Authentication on Server with SSH session

If SSH is the session protocol (by default, that is, not WSS), then the following session authentication methods are supported:

- `password`: SSH password
- `ssh_keys`: SSH keys (Multiple SSH key paths can be provided.)

If `username` is not provided then the default transfer user `xfer` is used.

When the authentication fails, the command fails (exit code `3`): the password, or the passphrase of a key, is asked in a terminal only with `--ui.interactive=yes`.
Parameter `non_interactive` of option `ssh` overrides this.

If neither SSH password nor key is provided and a transfer token is provided in transfer spec (option `ts`), then the standard SSH bypass keys are used.

Example:

```shell
ascli server --url=ssh://<SERVER_ADDRESS>:33001 ... --ts=@json:'{"token":"Basic <TOKEN>"}'
```

> [!NOTE]
> If you need to use the Aspera public keys, then specify an empty token:
> `--ts=@json:'{"token":""}'` : Aspera public SSH keys will be used, but the protocol will ignore the empty token.

The value of the `ssh_keys` option can be a single value or an `Array`.
Each value is a **path** to a private key and is expanded (`~` is replaced with the user's home folder).

Examples:

```shell
ascli server --ssh-keys=~/.ssh/id_rsa
ascli server --ssh-keys=@list:,~/.ssh/id_rsa
ascli server --ssh-keys=@json:'["~/.ssh/id_rsa"]'
```

At security levels `medium` and `high`, a key path given by the client is checked like `@file:` (in `security.allowed_paths` at level `medium`, refused at level `high`), and a key path of the configuration is used only with a `url` of the configuration.

For file operation commands (browse, delete), the Ruby SSH client library `Net::SSH` is used and provides several options settable using option `ssh` (additive option like `ts`), e.g. `--ssh.timeout=10`.
It replaces option `ssh_options`, deprecated, still accepted.

For a list of SSH client options, refer to the Ruby documentation of [Net::SSH](http://net-ssh.github.io/net-ssh/Net/SSH.html#method-c-start).
The credentials and the address of the server are given by options `password`, `passphrase`, `ssh_keys`, `url` and `username`: keys `password`, `passphrase`, `keys`, `key_data`, `port`, `host_name`, `user` and `remote_user` are refused in option `ssh`.

Among the 50 available SSH options, the ones below are available at all security levels (`use_agent` at level `low` only); the others at level `low` only:

| Field | Type | Description |
| ------------------------------- | --------------------- | -------------------------------------------------------------------------------- |
| `append_all_supported_algorithms` | `Bool` | Append all the algorithms supported by `Net::SSH` to the ones given.<br/>Default: `false`. |
| `auth_methods` | `Array[String]` | Authentication methods to try, in order, e.g. `publickey`, `password`, `keyboard-interactive`. |
| `compression` | `Bool, String` | Compression of the SSH session, `true`, or a method, e.g. `zlib@openssh.com`.<br/>Default: `false`. |
| `compression_level` | `Integer` | Level of compression, when compression is used. |
| `encryption` | `String, Array[String]` | Encryption algorithms (ciphers), in order of preference. |
| `fingerprint_hash` | `Enum[String]` | Hash used for the fingerprints of host keys in messages.<br/>Allowed values: `MD5`, `SHA256`.<br/>Default: `SHA256`. |
| `hmac` | `String, Array[String]` | MAC algorithms, in order of preference. |
| `host_key` | `String, Array[String]` | Host key algorithms, in order of preference, e.g. `ssh-rsa` for an old server. |
| `keepalive` | `Bool` | Send keep-alive messages when the connection is idle.<br/>Default: `false`. |
| `keepalive_interval` | `Integer` | Seconds of inactivity before a keep-alive message is sent.<br/>Default: `300`. |
| `keepalive_maxcount` | `Integer` | Number of keep-alive messages without response before the connection is closed.<br/>Default: `3`. |
| `kex` | `String, Array[String]` | Key exchange algorithms, in order of preference. |
| `keys_only` | `Bool` | Use only the keys given (option `ssh_keys`), not those of an agent.<br/>Default: `false`. |
| `max_pkt_size` | `Integer` | Maximum size of a packet, in bytes. |
| `max_win_size` | `Integer` | Maximum size of the window, in bytes. |
| `minimum_dh_bits` | `Integer` | Minimum size in bits of the modulus of a Diffie-Hellman key exchange. |
| `no_delay` | `Bool` | Disable the Nagle algorithm (`TCP_NODELAY`).<br/>Default: `false`. |
| `non_interactive` | `Bool` | Never ask for a password or a passphrase. Default from option `interactive`. |
| `number_of_password_prompts` | `Integer` | Number of times a password is asked (with option `interactive`).<br/>Default: `3`. |
| `pubkey_algorithms` | `Array[String]` | Public key algorithms for user authentication, in order of preference. |
| `rekey_blocks_limit` | `Integer` | Blocks after which the session keys are renegotiated. |
| `rekey_limit` | `Integer` | Bytes after which the session keys are renegotiated. |
| `rekey_packet_limit` | `Integer` | Packets after which the session keys are renegotiated. |
| `timeout` | `Number` | Maximum time in seconds to wait for the connection to be established. |
| `use_agent` | `Bool` | Use the keys of a running `ssh-agent`.<br/>Default: `false`. |
| `verbose` |  | Log level of `Net::SSH`: an `Integer`, from `0` (debug) to `4` (fatal). Default: warnings. |

By default, the SSH library will check if a local `ssh-agent` is running.

On Linux, if you get an error message such as:

```text
ERROR -- net.ssh.authentication.agent: could not connect to ssh-agent: Agent not configured
```

Or on Windows:

```text
ERROR -- net.ssh.authentication.agent: could not connect to ssh-agent: pageant process not running
```

This means that your environment suggests using an agent, but no SSH agent is running. In that case:

- Check env var: `SSH_AUTH_SOCK`
- Check your file: `$HOME/.ssh/config`
- Check if the SSH key is protected with a passphrase (then, use the `passphrase` SSH option)
- [Check the Ruby SSH options in start method](https://github.com/net-ssh/net-ssh/blob/master/lib/net/ssh.rb)
- To disable the use of `ssh-agent`, use the option `ssh` like this:

```shell
ascli server --ssh.use_agent=false ...
```

> [!TIP]
> This can also be set using a preset.

If one of the SSH private keys is passphrase-protected, then option `passphrase` can be used.
It is used both for the SSH connection (`Net::SSH`) and for transfers (`ts.ssh_private_key_passphrase`).

At security levels `medium` and `high`, with a `url` that is not in the configuration (given by the client), the implicit credentials of the operator are not used: neither the default keys (`~/.ssh/id_*`) when no key is given, nor the file `~/.ssh/config`, nor `ssh-agent`.

### Analyze `ascp` logs of the server

Command `logs` analyzes the `ascp` log files of the server (`ascp` 4.0 and later), instead of those of the local machine: the files are read over the SSH connection of the plugin (same `url`, `username`, `password` or `ssh_keys`, and `ssh`), then analyzed like with [`config ascp logs`](#agent-direct-transfer). It has the same sub-commands (`summary`, `sessions`, `diagnostics`, `health`, `records`, ...) and the same option `ascp_logs`.
Paths of the files on the server are mandatory: there is no default location, as it depends on the installation (e.g. a syslog file such as `/var/log/aspera.log` or `/var/log/messages`, or a file of the folder given with `ascp -L`).
Files compressed with gzip (rotations) are supported. A folder is not read, give its files. The standard input (`-`) is not supported.

```shell
ascli server --url=ssh://<SERVER_ADDRESS>:33001 --username=root --ssh-keys=~/.ssh/id_rsa logs summary /var/log/aspera.log
ascli server ... logs sessions /var/log/aspera.log /var/log/aspera.log-20261101.gz --select=@json:'{"status":"failed"}'
```

The user must be allowed to read the files (log files are often readable by `root` only), and the server shall provide a shell with `head` (and `stat`).
The files are copied to a temporary folder, removed after the analysis.
The size of the files is limited (total of 256 MB by default), to avoid reading huge logs in memory: the limit is the key `remote_max_size` (in bytes) of option `ascp_logs`, e.g. `--ascp-logs.remote_max_size=1000000000`.
The modification date of each file is kept, as the year of syslog lines is deduced from it.
Not available with `--url=local:` and `https`.

### Other session channels for `server`

URL schemes `local` and `https` are also supported (mainly for testing purposes).
(`--url=local:`, `--url=https://...`)

- `local` will execute `ascmd` locally, instead of using an SSH connection.
- `https` will use Web Socket Session:
  This requires the use of a transfer token.
  For example, a `Basic` token can be used.

As SSH is used most of the time, if an `http` scheme is provided without a token, the plugin falls back to SSH and port 33001.

### Examples: `server`

One can test the `server` application using the well-known demo server:

```shell
ascli config initdemo
ascli server browse /aspera-test-dir-large
ascli server download /aspera-test-dir-large/200MB
```

`initdemo` creates an [Option Preset](#option-preset) `demoserver` and sets it as default for plugin `server`.

If an SSH private key is used for authentication with a passphrase, option `passphrase` provides it both for browsing and for transfers:

```shell
ascli server --url=ssh://<SERVER_ADDRESS>:33001 --username=<USERNAME> --ssh-keys=<PRIVATE_KEY_PATH> --passphrase=<PASSPHRASE>
```

## Plugin: `node`: IBM Aspera High Speed Transfer Server Node

This plugin gives access to capabilities provided by the HSTS Node API.

Authentication uses either a Node API username and password, or an access key and secret, provided with options `username` and `password`.

> [!NOTE]
> Capabilities of this plugin are used in other plugins that access the Node API, such as `aoc`, `ats`, `shares`.

> [!NOTE]
> This plugin can be used with any type of **Aspera Node**, either on-premises or ATS, provided that you have Node API credentials.
> Those credentials can be either Node API user or Access Key (for example, on ATS).

### File Operations

It is possible to do **gen3/node user** operations:

- `browse`
- Transfer (`upload` / `download` / `sync`)
- `delete`
- ...

When using an access key, the so-called **gen4/access key** API is also supported through subcommands using `access_keys do self`.

Example:

- `ascli node browse /` : list files with **gen3/node user** API
- `ascli node access_keys do self browse /` : list files with **gen4/access key** API

#### Browse

##### Gen3

This is when executing `browse` in `node` plugin or `v3`.

Native API parameters can be placed in option `query`.

Special parameters can be placed in option `query` for "gen3" browse:

| Parameter   | Description                        |
|-------------|------------------------------------|
| `recursive` | Recursively list files.            |
| `max`       | Maximum number of files to list.   |
| `self`      | Show folder metadata, not content. |
| `skip`      | Single API call.                   |

##### Gen4

This is when executing `browse` in `aoc files` or in `node access_keys do`.

Option `node_api` controls the use of the Node API, with the following parameters:

| Field | Type | Description |
| -------------- | ---- | -------------------------------------------------------------------------------- |
| `accept_v4` | `Bool` | `true`: use API header `Accept-Version: 4.0`. `false`: use the legacy method (refer to Node API).<br/>Default: `true`. |
| `cache` | `Bool` | `true`: folder content is retrieved from the Redis database (faster). `false`: folder content is retrieved from storage.<br/>Default: `true`. |
| `standard_ports` | `Bool` | `true`: use hard coded standard ports (`33001`). `false`: retrieve server ports from an API call (`download_setup`), which reads the information from `aspera.conf` on the server.<br/>Default: `true`. |

The number of items requested per API call is the parameter `per_page` of option `query`.
Set to `nil` (`@none:`) to deactivate paging.
Default: `1000` when `accept_v4` is `true`.

#### SSH key of the client

By default, a transfer over SSH with a token uses a private key shared by all Aspera clients.
Option `dynamic_key` uses a private key of the client instead, for uploads, downloads and `sync`, with **gen3** and **gen4**, and also for plugin `aoc`.
Its value is one of:

- `auto`: a key is generated for each execution (ECDSA, curve P-521).
- A private key in PEM format (RSA or ECDSA).

```shell
ascli node upload my_file.bin --to-folder=/ --dynamic-key=auto
```

```shell
ssh-keygen -t ecdsa -b 521 -m PEM -N '' -f my_client_key
ascli node upload my_file.bin --to-folder=/ --dynamic-key=@file:my_client_key
```

The public key is registered on the node before each transfer, and expires automatically.
The private key is not sent to this node.
It is given to the transfer agent: with agent `node`, it is sent to the node that executes the transfer.

This requires HSTS 4.4.6 or later, configured as described in [Configuring SSH dynamic keys](https://www.ibm.com/docs/en/ahts/4.4.x?topic=iu-configuring-ssh-dynamic-keys).
If the node does not register the key, the command fails before the transfer.
A transfer with Web Socket does not use an SSH key: the key is registered, but not used.

### Operation `find` on **gen4/access key**

The command `find <FOLDER> [filter_expr]` is available for **gen4/access key**, under `access_keys do self`.

The argument `<FOLDER>` is mandatory and is the root from which the search is performed.
The argument `[filter_expr]` is optional and represents the matching criteria.

It recursively scans storage to find files and folders matching the criteria and returns a list of matching entries.

`[filter_expr]` is either:

- Optional (default): All files and folders are selected
- Type `String`: The expression is similar to shell globbing; refer to **Ruby** function: [`File.fnmatch`](https://ruby-doc.org/3.2.2/File.html#method-c-fnmatch)
- Type `Proc` : The expression is a Ruby lambda that takes one argument: a `Hash` that contains the current folder entry to test. See the following examples.

Examples of expressions:

- Find all files and folders under `/`

  ```shell
  ascli node access_keys do self find /
  ```

- Find all text files in `/Documents`

  ```shell
  ascli node access_keys do self find /Documents '*.txt'
  ```

The following examples show Ruby lambda code you can use in the template command below:

```shell
 ascli node access_keys do self find / @ruby:'->(f){[code here]}'
```

> [!TIP]
> Single quotes are used above to protect the whole **Ruby** expression from the shell.
> Then double quotes are used for strings in the **Ruby** expression to not mix with the shell.

- Find files modified in the last 100 days

  ```ruby
  ->(f){f["type"].eql?("file") and (DateTime.now-DateTime.parse(f["modified_time"]))<100}
  ```

- Find files older than 1 year

  ```ruby
  ->(f){f["type"].eql?("file") and (DateTime.now-DateTime.parse(f["modified_time"]))>365}
  ```

- Find files larger than 1 MB

  ```ruby
  ->(f){f["type"].eql?("file") and f["size"].to_i>1000000}
  ```

- Filter out files beginning with `._` or named `.DS_Store`:

  ```ruby
  ->(f){!(f["name"].start_with?("._") or f["name"].eql?(".DS_Store"))}
  ```

- Match files using a [Ruby Regexp](https://ruby-doc.org/core/Regexp.html): `\.gif$`

  ```ruby
  ->(f){f["name"].match?(/\.gif$/)}
  ```

`ascli` commands can be piped to combine operations, such as **find and delete**:

```shell
ascli node access_keys do self find / @ruby:'->(f){f["type"].eql?("file") and (DateTime.now-DateTime.parse(f["modified_time"]))>365}' --fields=path --format=csv | ascli node --bulk=yes delete @lines:@stdin:
```

> [!NOTE]
> The pipe character `|` on the last line chains the two commands together.

### Listing transfer events

When you run a transfer, its information is stored (typically for 1 day) in the HSTS database (Redis).
To view this information, use the command `transfer list`.

When you have many transfers, the list is built from multiple API calls.

To list only new events since the last run, use the option `once_only`:

```shell
ascli node transfer list --once-only=yes
```

`ascli` stores an `iteration_token` in its persistence repository to track the latest event.
To reset it, add the option `--query=@json:'{"reset": true}'`.
To limit how many events are listed, use the `max` parameter in the query.
Other query parameters are passed through to the underlying API (`GET /ops/transfers`).

### Central

The `central` sub-command uses the **reliable query** API (session and file).
Use it to list transfer sessions and transferred files.

To list transferred files:

```shell
ascli node central file list
```

To validate transfers offline, use the `validator` option.

> [!NOTE]
> See the HSTS documentation for more details.

### Sync

The `node` plugin provides three commands for file synchronization:

| Command | `node` | `shares` | `aoc` | `server` | Description |
|-----|-----|-----|-----|-----|-----------------------------------------------|
| `sync`  | Yes | Yes | Yes | Yes | Perform a local sync by executing `async` locally. |
| `async` | Yes |     |     |     | Uses API `/async`.<br/>Get status on sync operations on the server side, as in Aspera Console. |
| `ssync` | Yes |     |     |     | Uses API `/asyncs`.<br/>Start a sync on the server side and monitor only those operations. |

For details on the `sync` action, see [IBM Aspera Sync](#ibm-aspera-sync).

`access_keys do <ACCESS_KEY> sync` (**gen4**) with the secret of the access key: the folder is given to the server by its path, with a token limited to this folder, as the server ignores a file ID in this case.
The remote entry must be a folder.

For the `async` subcommands `show` and `delete`, you can use the special identifier `ALL`.

### FASP Stream

You can start a FASP Stream session from the Node API.

Run the following command:
`ascli node stream create @json:<VALUE>`
with the following [**transfer-spec**](#transfer-specification):

```json
{"direction":"send","source":"udp://233.3.3.4:3000?loopback=1&ttl=2","destination":"udp://233.3.3.3:3001/","remote_host":"localhost","remote_user":"stream","remote_password":"<PASSWORD>"}
```

### Watchfolder

For watch folder creation, see [Aspera Server documentation](https://www.ibm.com/docs/en/ahte/4.4.x?topic=wffcl-watch-folder-json-configuration-file-reference) or [Aspera Watchfolder API Documentation](https://developer.ibm.com/apis/catalog/aspera--aspera-watch-folders-api/api/API--aspera--ibm-aspera-watch-folders-api).

You can run watchfolder operations remotely through the Node API:

- Start the `watchd` and `watchfolderd` services as a system user that has access to the files
- Configure a **Watchfolder** to define automated transfers

```shell
ascli node service create @json:'{"id":"mywatchd","type":"WATCHD","run_as":{"user":"<USERNAME>"}}'
ascli node service create @json:'{"id":"mywatchfolderd","type":"WATCHFOLDERD","run_as":{"user":"<USERNAME>"}}'
ascli node watch_folder create @json:'{"id":"mywfolder","source_dir":"/watch1","target_dir":"/","transport":{"host":"10.25.0.4","user":"<USERNAME>","pass":"<PASSWORD>"}}'
```

### Out of Transfer File Validation

To activate this feature, follow the Aspera Transfer Server configuration.

The following command lists one file that requires validation and assigns it to the unique validator identifier you provide:

```shell
ascli node central file list --validator=ascli @json:'{"file_transfer_filter":{"max_result":1}}'
```

```text
╭──────────────┬──────────────┬────────────┬─────────────────────────────────────╮
│ session_uuid │ file_id      │ status     │ path                                │
╞══════════════╪══════════════╪════════════╪═════════════════════════════════════╡
│ 1a74444c-... │ 084fb181-... │ validating │ /home/xfer.../PKG - <TITLE>/200KB.1 │
╰──────────────┴──────────────┴────────────┴─────────────────────────────────────╯
```

To update the status of the file, use the following command:

```shell
ascli node central file modify --validator=ascli @json:'{"files":[{"session_uuid": "1a74444c-...","file_id": "084fb181-...","status": "completed"}]}'
```

```text
updated
```

### Example: SHOD to ATS

Scenario: Access to a **Shares on Demand** (SHOD) server on AWS is provided by a partner.
We need to transfer files from this third party SHOD instance into our Azure BLOB storage.
Create an **Aspera Transfer Service** instance, which provides access to the Node API.
Then create an [Option Preset](#option-preset) with the Node API URL and credentials of the **SHOD** instance, named `aws_shod`.
Create another [Option Preset](#option-preset) for the Azure ATS instance, named `azure_ats`.
Then execute the following command:

```shell
ascli node download /share/sourcefile --to-folder=/destination_folder --preset=aws_shod --transfer=@preset:azure_ats --transfer.agent=node
```

This will get transfer information from the SHOD instance and tell the Azure ATS instance to download files.

### Node file information

When Node API is used with an **Access key**, extra information can be retrieved, such as preview.

> [!NOTE]
> Display of preview on terminal requires installation of extra gem: `rmagick`

```shell
dnf install -y ImageMagick-devel
gem install rmagick rainbow
```

For example, it is possible to display the preview of a file, if it exists, using an access key on node:

```shell
ascli node access_keys do self thumbnail /preview_samples/Aspera.mpg
```

Previews are mainly used in AoC; this also works with AoC:

```shell
ascli aoc files thumbnail /preview_samples/Aspera.mpg
```

> [!TIP]
> To specify the file by its file ID, use the selector syntax: `%id:<FILE_ID>`

> [!NOTE]
> To force textual display of the preview on **iTerm**, prefix command with: `env -u TERM_PROGRAM -u LC_TERMINAL`

### Creating an access key

```shell
ascli node access_keys create @json:'{"id":"<ACCESS_KEY>","secret":"<SECRET>","storage":{"type":"local","path":"/data/mydir"}}'
```

> [!TIP]
> The `id` and `secret` fields are optional.
> If not provided, they will be generated and returned in the result.
> In that case, provide option `--out.secrets=yes` to get the generated secret.

Access keys support extra overriding parameters using parameter: `configuration` and sub keys `transfer` and `server`.
For example, an access key can be modified or created with the following options:

```json
{"configuration":{"transfer":{"target_rate_cap_kbps":500000}}}
```

The list of supported options can be displayed using command:

```shell
ascli node info --fields=@ruby:'/^access_key_configuration_capabilities.*/'
```

### Generating and using a bearer token

Bearer tokens are part of the **gen4/access key** API.
It follows the model of OAuth 2.
For example, they are used in Aspera on Cloud.
This is also available for developers for any application integrating Aspera.
In this API, files, users and groups are identified by an ID (a `String`, for example, `"125"`, not necessarily numerical).

Bearer tokens are typically generated by the authenticating application and then recognized by the Node API.
A bearer token is authorized on the node by creating `permissions` on a **folder**.

Bearer tokens can be generated using `ascli` command `bearer_token`: it takes two arguments:

- The private key used to sign the token.
- The token information, which is a `Hash` containing the following elements:

| Parameter              | Default                 | Type    | Description                           |
|----------------------|---------------------------|---------|---------------------------------------|
| `_scope`               | `user:all`              | Special | Either `user:all` or `admin:all`      |
| `_validity`            | 86400                   | Special | Validity in seconds from now.         |
| `user_id`              | -                     | Mandatory | Identifier of user                    |
| `scope`     | `node.<ACCESS_KEY>:_scope`     | Mandatory | API scope<br/>for example, `node.<ACCESS_KEY>:<NODE_SCOPE>`         |
| `expires_at`           | `now+_validity`     | Mandatory | Format: `%Y-%m-%dT%H:%M:%SZ`<br/>for example, `2021-12-31T23:59:59Z` |
| `auth_type`            | `access_key`          | Optional  | `access_key`, `node_user`             |
| `group_ids`            | -                     | Optional  | List of group IDs                     |
| `organization_id`      | -                     | Optional  | Organization ID                       |
| `watermarking_json_base64` | -                 | Optional  | Watermarking information (not used)   |

> [!NOTE]
> For convenience, `ascli` provides additional parameters `_scope` and `_validity`.
> They are not part of the API and are removed from the final payload.
> They provide a convenient way to set `scope` and `expires_at`.

#### Bearer token: Environment

An access key shall be created to grant access for transfers to its storage.
The access key and its secret represent administrative access to the storage as it has access rights to the whole storage of the access key.

The way to create access keys depends slightly on the type of HSTS:

- If a self-managed Aspera node is used, then a **node user admin** must be created:
  It has no `docroot` but has at least one file restriction (for testing, one can use `*` to accept creation of an access key with any storage root path).
  See the Aspera HSTS documentation.

- If Cloud Pak for Integration is used, then the node admin is created automatically.

- If Aspera on Cloud or ATS is used, then the SaaS API for access key creation is used.

> [!NOTE]
> See [HSTS manual](https://www.ibm.com/docs/en/ahts): `Access key authentication` section for more details on access key creation.

The following sections assume that an access key has been created and that `ascli` is configured to use this access key by default using `node`.

#### Bearer token: Preparation

Assume that the access key was created, and a default configuration is set to use this **access key**.
Using `ascli`, an access key can be created using the `access_keys create` command on the node (using main node credentials) or on ATS.

Create a private key (organization key) that will be used to sign bearer tokens:

```shell
my_private_pem=./myorgkey.pem
ascli config genkey $my_private_pem
```

> [!NOTE]
> This private key is not used for authentication.
> It is used to sign bearer tokens.
> See [private key](#private-key) for more details on generation.

The corresponding public key shall be placed as an attribute of the **access key** (done with `PUT /access_keys/<ID>`):

```shell
ascli node access_keys set_bearer_key self @file:$my_private_pem
```

> [!NOTE]
> Either the public or private key can be provided, and only the public key is used.
> This enables checking the signature of bearer tokens.
> Above command is executed with access key credentials.

Alternatively, use the following equivalent command, as `config genkey` also saves the public key with extension `.pub`:

```shell
ascli node access_keys modify %id:self @ruby:'{token_verification_key: File.read("'$my_private_pem'.pub")}'
```

#### Bearer token: Configuration for user

- Select a folder for which to grant access to a user, and get its identifier:

  ```shell
  my_folder_id=$(ascli node access_keys do self show / --fields=id)
  ```

> [!NOTE]
> This example uses `/`, but any folder can be selected in the access key storage.

- Designate a user by ID:

  ```shell
  my_user_id=777
  ```

> [!NOTE]
> This is an arbitrary identifier, typically managed by the web application.
> Not related to Linux user IDs or anything else.

- Grant this user access to the selected folder:

  ```shell
  ascli node access_keys do self permission %id:$my_folder_id create @json:'{"access_type":"user","access_id":"'$my_user_id'"}'
  ```

- Create a Bearer token for the user:

  ```shell
  ascli node bearer_token @file:./myorgkey.pem @json:'{"user_id":"'$my_user_id'","_validity":3600}' --out.secrets=yes --out.file=bearer.txt
  ```

> [!NOTE]
> The Bearer token can also be created using command `asnodeadmin` on HSTS.
> See the [HSTS manual](https://www.ibm.com/docs/en/ahts): `Bearer tokens` section.
> Code for token generation is provided in [`lib/aspera/plugins/node/api.rb`](../lib/aspera/plugins/node/api.rb)

#### Bearer token: User side

Assume the role of the user, with the following information:

- The URL of the Node API
- A Bearer token
- A file ID for which we have access

To use this information:

```shell
ascli node -N --url=https://... --password="Bearer $(cat bearer.txt)" --root-id=$my_folder_id access_keys do self browse /
```

### Tested commands for `node`

> [!NOTE]
> Add `ascli node` in front of the following commands:

```shell
--url=http://localhost:12348 --username=sim --password=<PASSWORD> browse / --fields=path --format=csv --select=@json:'{"basename":"test_file.bin"}'
--url=http://localhost:12348 --username=sim --password=<PASSWORD> transfer list --fields=status
--url=https://node.example.com:9092 --username=user1 --password=<PASSWORD> --ui=text asperabrowser
--url=https://tst.example.com/path --password 'Bearer <ND_BEARER_TOKEN>' --root-id=<ID> access_key do self browse /
access_key create @json:'{"id":"my_username","secret":"<PASSWORD>","storage":{"type":"local","path":"/"}}'
access_key delete my_username
access_key do my_ak_name browse / --secret=<AK_SECRET>
access_key do my_ak_name delete /test_nd_ak2 --secret=<AK_SECRET>
access_key do my_ak_name delete test_nd_ak3 --secret=<AK_SECRET>
access_key do my_ak_name download test_nd_ak3 --to-folder=. --secret=<AK_SECRET>
access_key do my_ak_name find my_test_folder --secret=<AK_SECRET>
access_key do my_ak_name find my_test_folder @re:'\.jpg$' --secret=<AK_SECRET>
access_key do my_ak_name find my_test_folder @ruby:'->(f){f["name"].end_with?(".jpg")}'
 --secret=<AK_SECRET>
access_key do my_ak_name mkdir /tst_nd_ak --secret=<AK_SECRET>
access_key do my_ak_name mkfile /mkfile.txt 'hello world' --secret=<AK_SECRET>
access_key do my_ak_name mklink /mklink.txt --query=@json:'{"target":"/mkfile.txt","target_node_id":"123"}' --secret=<AK_SECRET>
access_key do my_ak_name node_info / --secret=<AK_SECRET>
access_key do my_ak_name rename /tst_nd_ak test_nd_ak2 --secret=<AK_SECRET>
access_key do my_ak_name show %id:1 --secret=<AK_SECRET>
access_key do my_ak_name sync bidi /data/local_sync --to-folder=/tst_nd_sync @json:'{"reset":true}' --dynamic-key=auto --secret=<AK_SECRET>
access_key do my_ak_name sync pull /tst_nd_sync --to-folder=/data/local_sync @json:'{"reset":true}' --secret=<AK_SECRET>
access_key do my_ak_name sync push /data/local_sync --to-folder=/tst_nd_sync @json:'{"reset":true}' --secret=<AK_SECRET>
access_key do my_ak_name upload 'faux:///test_nd_ak3?100k' --node-api.standard_ports=false --secret=<AK_SECRET>
access_key do my_ak_name upload test_file.bin --to-folder=/tst_nd_sync --dynamic-key=auto --secret=<AK_SECRET>
access_key do self permission %id:<ID> create @json:'{"access_type":"user","access_id":"666"}'
access_key do self permission / delete 1
access_key do self permission / modify 1 @: 'access_levels=@list: read list'
access_key do self permission / show 1
access_key list
access_key set_bearer_key self @file:<PRIVATE_KEY_FILE>
access_key show %id:self
api_details
async bandwidth %name:my_sync_session_name
async counters %name:my_sync_session_name
async delete ALL
async files %name:my_sync_session_name
async files %name:my_sync_session_name --once-only=yes
async list
async show %name:my_sync_session_name
async show ALL
basic_token
browse / --log-level=trace2
cat my_upload_folder/test_file.bin
central file list
central file modify --validator=1 @: files=@list:.
central session list
delete @list:,my_upload_folder/a_folder,my_upload_folder/tdlink,my_upload_folder/a_file
delete my_upload_folder/test_file.bin
download /tst_nd_sync/test_file.bin --to-folder=/data/local_sync --dynamic-key=@file:my_client_key.pem --username=my_ak_name --password=<AK_SECRET>
download my_upload_folder/test_file.bin --to-folder=.
emulator @json:'{"url":"http://localhost:12348","username":"sim","password":"<PASSWORD>","password_min_bits":0,"docroot":"/data"}'
health
info --http.proxy.pac='function FindProxyForURL(url,host){return "DIRECT"}'
license
mkdir my_upload_folder/a_folder
mkfile my_upload_folder/a_file1 'hello world'
mklink my_upload_folder/a_folder my_upload_folder/tdlink
rename my_upload_folder a_file1 a_file
search / --query.sort=mtime
service create @json:'{"id":"service1","type":"WATCHD","run_as":{"user":"user1"}}'
service delete service1
service list
slash
space /
spec
ssync bandwidth %name:my_node_sync
ssync counters %name:my_node_sync
ssync create @json:'{"configuration":{"name":"my_node_sync","local":{"path":"my_local_path_real"},"remote":{"host":"my_host","port":my_port,"user":"my_username","pass":"<PASSWORD>","path":"my_remote_path"}}}'
ssync delete %name:my_node_sync
ssync files %name:my_node_sync
ssync list
ssync show %name:my_node_sync
ssync start %name:my_node_sync
ssync state %name:my_node_sync
ssync stop %name:my_node_sync
ssync summary %name:my_node_sync
stream list
sync admin status /data/local_sync
sync bidi /data/local_sync --to-folder=/tst_nd_sync @json:'{"reset":true}' --dynamic-key=auto --username=my_ak_name --password=<AK_SECRET>
sync pull /aspera-test-dir-tiny --to-folder=/data/local_sync @: reset=true
sync pull /aspera-test-dir-tiny --to-folder=/data/local_sync @json:'{"name":"my_sync_session_name","reset":true}'
transfer bandwidth_average
transfer cancel <ID>
transfer list --query.active_only=true
transfer list --query.reset=true --once-only=yes
transfer modify <ID> @: target_rate_kbps=10000
transfer sessions
transfer show <ID>
transport
upload 'faux:///testfile1?1m' --to-folder=my_local_path
upload --to-folder=my_upload_folder --sources=@ts --ts=@json:'{"paths":[{"source":"/aspera-test-dir-small/10MB.2"}],"precalculate_job_size":true}' --transfer.agent=node --transfer.url=https://node.example.com/path --transfer.username=my_username --transfer.password=<PASSWORD>
upload --username=my_ak_name --password=<AK_SECRET> test_file.bin
upload my_mxf my_docx --ts=@json:'{"target_rate_kbps":1000000,"resume_policy":"none"}'
upload test_file.bin --to-folder=/tst_nd_sync --dynamic-key=auto --username=my_ak_name --password=<AK_SECRET>
watch_folder list
```

### Open Telemetry

The `node` plugin supports Open Telemetry (OTel) for monitoring and tracing.

> [!NOTE]
> This is an experimental feature and currently only available for the `node` plugin and Instana backend.

`ascli` polls the Node API for transfer events and sends them to an OTel collector.
It runs until stopped (unless `interval` is `0`), and sends the local host name: it is available at [security level](#security-level) `low` only.

The command expects the following parameters provided as a `Hash` positional parameter:

| Parameter   | Type     | Default | Description                                  |
|-------------|----------|---------|----------------------------------------------|
| `url`       | `String` | -       | URL of the Instana HTTPS backend for OTel.   |
| `key`       | `String` | -       | Agent key for the backend.                   |
| `interval`  | `Float`  | 10      | Polling interval in seconds.<br/>`0` for single shot. |

To retrieve OTel backend information: Go to the Instana web interface, **More** &rarr; **Agents** &rarr; **Docker** and identify the agent endpoint and key, for example, `endpoint=ingress-blue-saas.instana.io`.
Identify the region and the endpoint URL will be `https://otlp-[region]-saas.instana.io`, that is, replace `ingress` with `otlp`.

For convenience, those parameters can be provided in a preset, for example, named `otel_default`.

```shell
ascli config preset set otel_default @json:'{"url":"https://otlp-orange-saas.instana.io:4318","key":"<KEY>","interval":1.1}'
```

Then it is invoked like this (assuming a default node is configured):

```shell
ascli node telemetry @preset:otel_default
```

In Instana, create a custom Dashboard to visualize the OTel data:

- Add Widget: Histogram
- Data Source: Infrastructure and Platforms
- Metric: search `transfer`

### Node emulator

> [!NOTE]
> This is not a feature for production.
> It's provided for testing only.

The command `emulator` starts a local web server that answers a subset of the Node API, and executes transfers with the Transfer Daemon (`transferd`).
It allows testing, without HSTS, the [Node API agent](#agent-node-api) (`--transfer.agent=node`) and the `node` commands `info`, `browse`, `transfer list|show|modify|cancel`.

The Transfer Daemon and the gem `grpc` must be installed (see [Agent: Transfer Daemon](#agent-transfer-daemon)).
The emulator starts its own `transferd`, and stops it on exit.

It takes an optional `Hash` argument with the following parameters:

| Field | Type | Description |
| ----------------- | ------- | -------------------------------------------------------------------------------- |
| `cert` | `String` | Path to the TLS certificate file. Accepted formats: PEM (`.pem`) or PKCS12 (`.p12` / `.pfx`).<br/>Example: `/path/to/cert.pem`. |
| `chain` | `String` | Path to the PEM certificate chain file (appended as extra chain certificates).<br/>Example: `/path/to/chain.pem`. |
| `docroot` | `String` | Local folder of the node files. Paths of `/files/browse` and local paths of transfers (sources of `send`, destination of `receive`) are relative to it, and confined in it. Defaults to the current working directory.<br/>Example: `/data/aspera`. |
| `key` | `String` | Path to the PEM private key file, or the PKCS12 passphrase when `cert` is a `.p12`/`.pfx` file.<br/>Example: `/path/to/key.pem`. |
| `password` | `String` | Password expected from clients in HTTP Basic authentication, for the above `username`. Generate it with `openssl rand -hex 32`: a weak password is refused (see `password_min_bits`).<br/>Example: `<PASSWORD>`. |
| `password_min_bits` | `Integer` | Minimum estimated strength of `password`, in bits (log2 of the number of guesses to find it). The strength is estimated with gem `zxcvbn` if installed, else with a built-in estimate that detects repeats, sequences, keyboard rows, words and years. `0` disables the check. A random password of 32 bytes (`openssl rand -hex 32`) is far above the default.<br/>Default: `80`. |
| `retention_sec` | `Integer` | Time in seconds a transfer stays in the list of transfers after it ended (completed, failed or canceled, and no more retried).<br/>Default: `86400`. |
| `url` | `String` | Address and port the emulator listens on. Use `https://` with `cert`/`key` for TLS.<br/>Default: `http://localhost:8080`. |
| `username` | `String` | Username expected from clients in HTTP Basic authentication. Set together with `password`. When not set, requests are accepted without authentication. Mandatory when `url` is not a loopback address (`localhost`, `127.0.0.0/8`, `::1`).<br/>Example: `node_user`. |

For details on `url` and HTTPS, see [Web service](#web-service).

Like on a real node, the files of the emulator are in its `docroot`: paths of `browse`, and local paths of transfers, are relative to it.
Local paths are the sources of an upload (`send`), and the destination of a download (`receive`).
Paths leading out of the `docroot`, also through symbolic links, are rejected.

Start the emulator, it runs until interrupted:

```shell
ascli node emulator @json:'{"url":"http://localhost:12348","username":"sim","password":"<PASSWORD>","docroot":"/data"}'
```

Generate the password with `openssl rand -hex 32`.
A weak password is refused at startup: its strength is estimated in bits, and shall be at least `password_min_bits`.
`username` and `password` are mandatory when `url` is not a loopback address (see [Web service](#web-service)): anyone reaching the emulator could send the files of the `docroot` to any host.

Then, in another terminal, use it as a node, for example, to list the files in `/data`:

```shell
ascli node --url=http://localhost:12348 --username=sim --password=<PASSWORD> browse /
```

Or as the transfer agent, for example, to upload the file `/data/my_file.dat` to a transfer server:

```shell
ascli server upload /my_file.dat --transfer.agent=node --transfer.url=http://localhost:12348 --transfer.username=sim --transfer.password=<PASSWORD>
```

The transfer is executed by `transferd`, and its status is available on the emulator:

```shell
ascli node --url=http://localhost:12348 --username=sim --password=<PASSWORD> transfer list
```

Supported endpoints:

| Verb     | Path                  | Action                                                                                            |
|----------|-----------------------|---------------------------------------------------------------------------------------------------|
| `GET`    | `/info`               | Node information, version and license from `transferd`.                                           |
| `GET`    | `/ops/transfers`      | List transfers. Query parameters: `active_only`, `direction`, `count`.                            |
| `POST`   | `/ops/transfers`      | Start a transfer with `transferd`.                                                                |
| `GET`    | `/ops/transfers/{id}` | Transfer information, with sessions and files.                                                    |
| `PUT`    | `/ops/transfers/{id}` | Modify `target_rate_kbps`, `min_rate_kbps` or `rate_policy`, or cancel with `status`: `canceled`. |
| `CANCEL` | `/ops/transfers/{id}` | Cancel a transfer.                                                                                |
| `POST`   | `/files/browse`       | List a folder of the `docroot`.                                                                   |

Limitations:

- Only transfers started through the emulator are known. They are kept in memory, and lost when the emulator stops. Ended transfers are removed from the list after `retention_sec` (default: one day).
- Only Basic authentication is supported: when `username` and `password` are set, bearer tokens and access keys are rejected. When they are not set (loopback `url` only), all requests are accepted.
- Not supported: `files/upload_setup` and `files/download_setup` (so, `node upload|download` on the emulator), `ops/transfers/bandwidth`, pause and resume of transfers, query parameters `iteration_token` and `tag`.

## Plugin: `faspex5`: IBM Aspera Faspex v5

Faspex 5 is IBM Aspera's newer self-managed application.

The following authentication methods are supported (option `auth`):

| Method        | Description                                                         |
|---------------|---------------------------------------------------------------------|
| `jwt`         | General purpose, private-key based authentication                   |
| `web`         | Requires authentication with web browser                            |
| `public_link` | Public link authentication (set when option `url` is a public link) |
| `boot`        | Use authentication token copied from browser (experimental)         |

> [!TIP]
> If you have a Faspex 5 public link, provide it, as-is, through the option `url`.

### Faspex 5 quick start with wizard

For a quick start, one can use the wizard, which will help to create an [Option Preset](#option-preset):

```shell
ascli config wizard
```

Then, answer questions interactively:

```text
argument: url> faspex5.example.com
```

If multiple applications are detected, the wizard asks which one to use (this step is skipped if only Faspex is detected):

```text
Multiple applications detected:
╭─────────┬───────────────────────────────────────────┬─────────────╮
│ product │ url                                       │ version     │
╞═════════╪═══════════════════════════════════════════╪═════════════╡
│ faspex5 │ https://faspex5.example.com/aspera/faspex │ F5.0.6      │
│ server  │ ssh://faspex5.example.com:22              │ OpenSSH_8.3 │
╰─────────┴───────────────────────────────────────────┴─────────────╯
product> faspex5
```

When Faspex is detected, the wizard asks for a private key (a value like `@file:<path>`).
If you do not have a private key, leave that field blank, and one will be generated or a previously generated key will be used.

```text
Using: Faspex at https://faspex5.example.com/aspera/faspex
Private RSA key, e.g. @file:<path> (leave empty to generate):
option: private_key>
Using existing key:
/Users/someuser/.aspera/ascli/my_key
```

Then, the email of the user shall be provided:

```text
option: username> someuser@example.com
```

The administrator of Faspex shall provide you with a `client_id`, as specified below.

```text
Ask the ascli client ID and secret to your Administrator.
Admin should login to: https://faspex5.example.com/aspera/faspex
Navigate to: ::  → Admin → Configurations → API clients
Create an API client with:
- name: ascli
- JWT: enabled
Then, logged in as someuser@example.com go to your profile:
(User) → Account Settings → Preferences → Public Key in PEM:
-----BEGIN PUBLIC KEY-----
redacted
-----END PUBLIC KEY-----
Once set, fill in the parameters:
option: client_id> <CLIENT_ID>
option: client_secret> ****
Preparing preset: faspex5_example_com_user
Setting config preset as default for faspex5
Done.
You can test with:
ascli faspex5 user profile show
Saving configuration file.
```

> [!NOTE]
> Paste the entire public key, including the BEGIN and END lines, into the user's profile.

For more information on the JWT method, refer to the section below.

If you have generated a private key with the wizard and lost the public key, you can retrieve the public key like this:

```shell
ascli faspex5 --show-config --out.secrets=yes --fields=private_key | ascli config pubkey @stdin:
```

### Faspex 5 JWT authentication

This is the general purpose and **recommended** method to use.

Activation is in two steps:

- The administrator must create an API client in Faspex with JWT support

  This operation is generally done only once:

  - As Admin, Navigate to the web UI: Admin &rarr; Configurations &rarr; API Clients &rarr; Create
  - Give a name, like `ascli`
  - Activate JWT
  - Leave **Global key** off, unless you want impersonation: with a global public key and **Access**: **All users**,
    the owner of the matching private key gets a token for any user.
    See [Faspex 5: Admin: Change the preferences of users](#faspex-5-admin-change-the-preferences-of-users).
  - Click **Create**
  - Take note of Client ID (and Client Secret, but not used in current version)

- The user will authenticate with a private key and set the public key in their Faspex 5 profile.

  This operation is done by each user using the CLI.

  - As a user, click the user logo located to the left of the app switcher in the top-right corner.
  - Select `Account Settings`.
  - At the bottom, in the `Public key in PEM format` field, paste the **public key** that corresponds to the private key assigned to your account.

> [!TIP]
> If you don't have a private key, see [Private Key](#private-key) to generate one.

Then use these options:

```text
--auth=jwt
--client-id=<CLIENT_ID>
--client-secret=<SECRET>
--username=<USERNAME>
--private-key=@file:.../path/to/key.pem
```

> [!NOTE]
> Use the `private_key` option to provide the PEM content (not the file path).
> To load from a file, prefix the path with `@file:`, for example, `@file:/path/to/key.pem`.

Typically, users create a preset so they don't have to enter these options each time.

Example:

```shell
ascli config preset set <F5_PRESET> @: auth=jwt client_id=<CLIENT_ID> client_secret=<SECRET> username=<USERNAME> private_key=@file:.../path/to/key.pem

ascli config preset set default faspex5 <F5_PRESET>

ascli faspex5 user profile show
```

### Faspex 5 web authentication

For web-based authentication, the administrator must create an **API client** in Faspex to support an external web app:

- As Admin, Navigate to the web UI: Admin &rarr; Configurations &rarr; API Clients &rarr; Create
- Do not Activate JWT
- Set **Redirect URI** to `https://127.0.0.1:8888`
- Click **Create**
- Take note of the Client Id, and of the Client Secret if HTTP basic authentication is enabled on the API client

The user will use the following options (`client_secret` only if HTTP basic authentication is enabled on the API client):

```text
--auth=web
--client-id=<CLIENT_ID>
--client-secret=<SECRET>
--redirect-uri=https://127.0.0.1:8888
```

`ascli` uses PKCE (RFC 7636, method `S256`): the authorization code can be exchanged for a token only by the `ascli` process that requested it.
Faspex checks it since version 5.0.16, earlier versions ignore it.

### Faspex 5 public link authentication

If all you have is a public link received by email or other, you can still do authorized actions with it.

For example, for a public link to post a package:

```shell
ascli faspex5 packages send --url='https://faspex5.example.com/?context=<CONTEXT>'
```

The public link to receive a package is sent by email to the recipient.
An administrator, or the recipient of the package, can also get the value of `context` of this link:

```shell
ascli faspex5 packages show <PACKAGE_ID> --query.get_package_download_link=true --out.fields=pkg_download_context --out.secrets=yes
```

The package can be received only once it is released by the server, usually within a minute after the upload: `download_availability` is then `full`.

### Faspex 5 bootstrap authentication

For `boot` method: (will be removed in future)

- As user: Open a Web Browser
- Start developer mode
- Login to Faspex 5
- Find the first API call with `Authorization` header, and copy the value of the token (series of base64 values with dots)

Use this token as password and use `--auth=boot`.

```shell
ascli config preset set f5boot @: url=https://localhost/aspera/faspex auth=boot password=<TOKEN>
```

### Tested commands for `faspex5`

> [!NOTE]
> Add `ascli faspex5` in front of the following commands:

```shell
admin accounts list
admin alternate_addresses list
admin clean_deleted
admin configuration modify @: mfa_required=false
admin configuration show
admin contacts list
admin distribution_lists create @json:'{"name":"test4","contacts":[{"name":"john@example.com"}]}'
admin distribution_lists delete %name:test4
admin distribution_lists list --query.type=global
admin email_notifications list
admin email_notifications show welcome_email
admin events application --query=@json:@extend:'{"event_type[]":["login_success"],"created_at_start":"@date:now-1h@"}'
admin events purge once @json:'{"event_types":["login_failed"],"duration":1825}'
admin events purge policies list --query=@json:'{"q":"login"}'
admin events purge policies modify %event_type:login_failed @json:'{"active":true,"duration":365}'
admin events purge policies show %event_type:login_success
admin events webhook
admin jobs list --query=@json:'{"job_type":"email","status":"failed"}' --fields=id,error_desc
admin metadata_profiles list
admin node browse %name:Local
admin node list
admin node shared_folders %name:Local list
admin node shared_folders %name:Local show %name:Main
admin node shared_folders %name:Local user %name:Main list
admin node show %name:Local
admin oauth_clients list
admin registrations list
admin saml_configs list
admin shared_inboxes invite %name:my_shared_box_name @: email_address=johnny@example.com
admin shared_inboxes list
admin shared_inboxes list --query.all=true
admin shared_inboxes members %name:my_shared_box_name create %name:john@example.com submit_only
admin shared_inboxes members %name:my_shared_box_name delete %name:john@example.com
admin shared_inboxes members %name:my_shared_box_name delete %name:johnny@example.com
admin shared_inboxes members %name:my_shared_box_name list
admin smtp create @json:'{"auth_type":"open","server_address":"smtp.gmail.com","server_port":587,"domain":"gmail.com","tls_enabled":true,"packages_recipient_from":"sender"}'
admin smtp modify @: default_time_zone_offset=@val:0
admin smtp show
admin smtp test my_email_external
admin workgroups list
bearer_token
gateway @: url=https://localhost:12346/aspera/faspex
health --url=https://f5.example.com/path
invitation list
invitations create @: email_address=aspera.user1+u@gmail.com
packages browse --url='https://f5.example.com/path?context=<F5_PUB_LINK_CONTEXT>' /
packages browse <ID> --query.recursive=true
packages delete <ID>
packages list --box=ALL
packages list --box=my_shared_box_name
packages list --box=my_workgroup --group-type=workgroups
packages list --box=outbox --fields=DEF,sender.email,recipients.0.recipient_type
packages list --query=@json:'{"mailbox":"inbox","status":"completed"}'
packages receive --box=my_shared_box_name <ID> --to-folder=.
packages receive --box=my_workgroup --group-type=workgroups <ID> --to-folder=.
packages receive --url='https://f5.example.com/path?context=<F5_PUB_LINK_CONTEXT>' --to-folder=.
packages receive --url='https://f5.example.com/path?context=<F5_PUB_LINK_CONTEXT>' ALL --to-folder=.
packages receive <ID> --to-folder=. --ts.content_protection_password=<PASSWORD>
packages receive <ID> <F5_PACK_FIRST_FILE> --to-folder=. --ts.content_protection_password=<PASSWORD>
packages receive ALL --once-only=yes --to-folder=.
packages receive ALL --once-only=yes --to-folder=. --query.max=5 --ts.content_protection_password=<PASSWORD>
packages receive INIT --once-only=yes
packages send --shared-folder=%name:my_shared_folder_name @: 'title=test shared ear' recipients.0=my_username END my_shared_folder_file --ts.content_protection_password=<PASSWORD>
packages send --url=<PUBLIC_LINK_SEND_SHARED_BOX> @json:'{"title":"test title"}' test_file.bin
packages send --url=<PUBLIC_LINK_SEND_TO_USER> @json:'{"title":"test title"}' test_file.bin
packages send @: 'title=for shared inbox' recipients.0=my_shared_box_name metadata.Options=Opt1 'metadata.TextInput=example text' END test_file.bin
packages send @: 'title=test ear' recipients.0.name=my_username END test_file.bin --ts.content_protection=encrypt --ts.content_protection_password=<PASSWORD>
packages send @: 'title=test recipient types' recipients.0=my_username recipient_types.0=user END test_file.bin
packages send @: 'title=test title' recipients.0.name=my_username END test_file.bin --ts.content_protection_password=<PASSWORD>
packages send @json:'{"title":"test title","recipients":["my_workgroup"]}' test_file.bin
packages send @json:'{"title":"test_webhook_ascli","recipients":["my_shared_box_name"]}' 'faux:///test1?1m'
packages show --box=my_shared_box_name <ID>
packages show --box=my_workgroup --group-type=workgroups <ID>
packages show <ID>
packages show <ID> --query.get_package_download_link=true --out.fields=pkg_download_context --out.secrets=yes --out.level=data
packages status <F5_PACK_SEND_SHARED> @list:,failed,completed
packages status <ID>
packages wait <F5_PACK_SEND_SHARED>
packages wait <ID> downloaded_by_all
postprocessing @: url=https://localhost:8553/asclihook script_folder=/path/to/scripts cert=.../localhost.p12 key=<PASSWORD>
shared browse %name:my_shared_folder_name
shared list
shared_folders browse %name:my_shared_folder_name
shared_folders list
user account
user account --query.expand=true
user profile modify @: preference.rows_per_page=10
user profile show
version
```

Most commands correspond directly to REST API calls.
Parameters to commands are carried through option `query`, as [Extended Value](#extended-value-syntax), for `list`, or through **Command Parameter** for creation.
For a single parameter, the dot-path option form is the most direct (for example, `--query.status=completed`).
For multiple parameters or when copying directly from API documentation, `@json:` is more suitable.

> [!TIP]
> The API is listed in [Faspex 5 API Reference](https://developer.ibm.com/apis/catalog?search="faspex+5") under **IBM Aspera Faspex API**.

### Faspex 5: Inbox selection

By default, package operations `receive` and `list` are performed on all the user's inboxes, not archived (`inbox_all`).

To select another inbox, use option `box` with one of the following values:

| `box`               | Comment                                  |
|---------------------|------------------------------------------|
| `inbox_all`         | All packages (not archived) **Default**. |
| `inbox_all_history` | All archived packages.                   |
| `inbox`             | My packages. (not archived)              |
| `inbox_history`     | My archived packages.                    |
| `outbox`            | Sent packages.                           |
| `outbox_history`    | Archived sent packages.                  |
| `pending`           | Pending packages.                        |
| `pending_history`   | Archived pending packages.               |
| `all`               | All boxes accessible by current user.    |
| `ALL`               | All boxes of all users. **admin only**.  |
| `<NAME>`            | Name of shared inbox or workgroup.<br/>If option `group_type` is `shared_inboxes`: name of a shared inbox (default).<br/>If `group_type` is `workgroups`: name of workgroup. |

> [!NOTE]
> In case the name of the `box` is an open value, use option `group_type` set to either `shared_inboxes` or `workgroups`.
> A `submit_only` user cannot list packages in a shared inbox.

### Faspex 5: Send a package

Use the following command to send a package:

```shell
ascli faspex5 packages send <PACKAGE_DATA> <FILE_LIST> ...
```

The `Hash` passed as a command parameter corresponds to the Faspex 5 API endpoint [`POST /packages`](https://developer.ibm.com/apis/catalog/aspera--ibm-aspera-faspex-5-0-api/api/API--aspera--ibm-aspera-faspex-api#createPackageRecord).
See the API reference for a full list of supported fields, or inspect such a request in the browser developer tools.

The following fields are required:

- `title` - the package title
- `recipients` - the intended recipients

> [!NOTE]
> The `box` option does not select a recipient shared inbox.
> Use parameter `recipients` to send a package to a specific shared inbox.

Basic example (assuming a default preset has been configured for connection information):

```shell
ascli faspex5 packages send @json:'{"title":"some title","recipients":["user@example.com"]}' <FILE_PATH>
```

#### Specifying Recipients

The Faspex 5 API expects recipients to be an `Array` of `Hash`, each containing a `name` field and an optional `recipient_type` field:

```json
{"title":"some title","recipients":[{"recipient_type":"user","name":"user@example.com"}]}
```

Valid values for `recipient_type` are (API):

- `user`
- `workgroup`
- `external_user`
- `distribution_list`
- `shared_inbox`

Other "recipient" fields are also defined in the API and can be used:

- `private_recipients`
- `notified_on_upload`
- `notified_on_download`
- `notified_on_receipt`

If the provided list is only an `Array` of `String`, then fields `name` and `recipient_type` are resolved automatically using the user's `contacts`.

#### Simplified recipient format

As a convenience, `ascli` also accepts plain `String`s in the recipients `Array` rather than `Hash`es:

```json
{"title":"some title","recipients":["user@example.com"]}
```

When `Strings` are provided, `ascli` automatically looks up the contact across all recipient types.
The text must be the exact name of the contact, or else its exact email.
If exactly one match is found, the `name` and `recipient_type` fields are resolved automatically.
If no match or multiple matches are found, the package is not created, and the error gives the contacts whose name or email contains the text (the first ones).

> [!NOTE]
> The lookup is case-insensitive. A part of a name or email is not enough: the package could be sent to another person.

#### Sending to a shared inbox

To address a shared inbox, set `recipient_type` to `shared_inbox`:

```json
{"title":"some title","recipients":[{"recipient_type":"shared_inbox","name":"box name"}]}
```

#### Restricting the lookup to specific recipient types

To limit automatic contact lookup to one or more specific types, include the `recipient_types` field with either a single value or an `Array` of values:

```json
{"title":"test title","recipient_types":"user","recipients":["user1@example.com","user2@example.com"]}
```

#### Content Protection (Encryption at Rest)

To enable content protection (CSEAR), set parameter `ear_enabled` to `true` in the package creation payload.
See the Faspex package creation API for full details.

The following error is returned by Faspex if CSEAR was not specified in the package creation and if it is configured as mandatory on the server:

```text
the provided encryption value (no) does not match the expected server side encryption value (yes)
```

#### Package with metadata

To attach metadata to a package, include the `metadata` field in the package creation payload.
See the API documentation.
Each key corresponds to a metadata field name, and its value is the metadata value:

```json
{"title":"test title","recipients":["<SH_INBOX_NAME>"],"metadata":{"Confidential":"Yes","Drop menu":"Option 1"}}
```

### Faspex 5: List packages

Option `box` can be used to list packages from a specific box (see [Inbox Selection](#faspex-5-inbox-selection) above).

Option `query` can be used to filter the list of packages, based on native API parameters, directly sent to [Faspex 5 API `GET /packages`](https://developer.ibm.com/apis/catalog/aspera--ibm-aspera-faspex-5-0-api/api/API--aspera--ibm-aspera-faspex-api#getAllPackages).

| Parameter | Type  | Description                                       |
|---------|---------|---------------------------------------------------|
| `offset`| Native  | Managed by `ascli`: Offset of first package.<br/>Default: `0` |
| `limit` | Native  | Managed by `ascli`: # of packages per API call.<br/>Default: `100` |
| `q`     | Native  | General search string, case-insensitive.<br/>Matches if value is contained in one of several fields. |
| ...     | Native  | Other native parameters are supported.<br/>See API documentation. |
| `max`   | Special | Maximum number of **items** to retrieve<br/>Stop pages when the maximum is passed. |
| `pmax`  | Special | Maximum number of **pages** to request.<br/>Stop pages when the maximum is passed. |

A **Command Parameter** in last position, of type `Proc`, can be used to filter the list of packages.
The advantage of this method is that the expression can be any test, even complex, as it is Ruby code.
But the disadvantage is that the filtering is done in `ascli` and not in Faspex 5, so it is less efficient.

Examples:

- List only available packages: (filtering is done in Faspex)

  ```shell
  ascli faspex5 packages list --query=@json:'{"status":"completed"}'
  ```

- Similar, using filtering in `ascli`:

  ```shell
  ascli faspex5 packages list @ruby:'->(p){p["state"].eql?("released")}'
  ```

### Faspex 5: Browsing folder content

Several entities support folder browsing: Packages, Nodes, Shared Folders.
All support two modes: paging and legacy API.
By default, paging is used.

Option `query` is available with parameters supported by the API and `ascli`:

| Parameter | Evaluation   | Default           | Description                             |
|-----------|--------------|-------------------| ----------------------------------------|
| `paging`  | `ascli`    | `true`            | Use paging API.                         |
| `recursive`| `ascli`   | `false`           | List inside folders.                    |
| `max`     | `ascli`    | -                 | Maximum number of items.                |
| `filter`  | API          | `{"basenames":[]}`| See API doc.                       |
| `offset`  | API (legacy) | `0`               | Index of first item.                    |
| `limit`   | API (legacy) | `500`             | Number of items in one API call result. |
| `per_page`| API (paging) | `500`             | Number of items in one API call result. |

### Faspex 5: Content of a received Package

> [!NOTE]
> Listing content also applies to sent packages using `--box=outbox`.

To list the content of a received package, use command `faspex5 packages browse <PACKAGE_ID>`.
Optionally, provide a folder path.

### Faspex 5: Receive a package

To receive one, or several packages at once, use command `faspex5 packages receive`.
Provide either a single package ID, or an [Extended Value](#extended-value-syntax) `Array` of package IDs, for example, `@list:,1,2,3` as argument.

The same options as for `faspex5 packages list` can be used to select the box and filter the packages to download.
That is, options `box` and `query`, and the last **Command Parameter** `Proc` (filter).

Option `--once-only=yes` can be used, for "cargo-like" behavior.
Special package ID `INIT` initializes the persistency of already received packages when option `--once-only=yes` is used.

Special package ID `ALL` selects all packages (of the selected box).
In this case, typically, only `completed` packages should be downloaded, so use option `--query.status=completed` (or equivalently `--query=@json:'{"status":"completed"}'`).

If a package is password protected, then the content protection password is asked interactively.
To keep the content encrypted, use option: `--ts=@json:'{"content_protection":null}'`, or provide the password instead of `null`.

> [!TIP]
> If you use option `query` and/or positional `filter`, you can use the `list` command for a dry run.

### Faspex 5: List all shared inboxes and work groups

> [!NOTE]
> **Shared inboxes** (`faspex5 admin shared_inboxes`) are package recipients (dropboxes), accessible under the **Packages** app.
> They are distinct from **shared folders** (`faspex5 shared_folders`), which are node-based storage access points accessible under the **Files** app.

If you are a regular user, to list work groups you belong to:

```shell
ascli faspex5 admin workgroups list
```

If you are admin or manager, add option `--query=@json:'{"all":true}'`: this lists items you manage, even if you do not belong to them.
Example:

```shell
ascli faspex5 admin shared_inboxes list --query=@json:'{"all":true}' --fields=id,name
```

Shared inbox members can also be listed, added, removed, and external users can be invited to a shared inbox.

```shell
ascli faspex5 admin shared_inboxes invite_external_collaborator '%name:the shared inbox' @: email_address=john@example.com
```

It is equivalent to:

```shell
ascli faspex5 admin shared_inboxes invite_external_collaborator '%name:the shared inbox' @json:'{"email_address":"john@example.com"}'
```

Other payload parameters are possible for `invite_external_collaborator` in this last `Hash` **Command Parameter**:

```json
{"description":"blah","prevent_http_upload":true,"custom_link_expiration_policy":false,"invitation_expires_after_upload":false,"set_invitation_link_expiration":false,"invitation_expiration_days":3}
```

### Faspex 5: Create Metadata profile

```shell
ascli faspex5 admin metadata_profiles create @json:'{"name":"the profile","default":false,"title":{"max_length":200,"illegal_chars":[]},"note":{"max_length":400,"illegal_chars":[],"enabled":false},"fields":[{"ordering":0,"name":"field1","type":"text_area","require":true,"illegal_chars":[],"max_length":100},{"ordering":1,"name":"fff2","type":"option_list","require":false,"choices":["opt1","opt2"]}]}'
```

### Faspex 5: Create a Shared inbox with specific metadata profile

```shell
ascli faspex5 admin shared_inboxes create @json:'{"name":"the shared inbox","metadata_profile_id":1}'
```

### Faspex 5: List content in Shared folder and send package from remote source

> [!NOTE]
> **Shared folders** (`faspex5 shared_folders`) provide node-based storage access, accessible under the **Files** app.
> They are distinct from **shared inboxes** (`faspex5 admin shared_inboxes`), which are package recipients (dropboxes) accessible under the **Packages** app.

```shell
ascli faspex5 shared_folders list --fields=id,name
```

```text
╭────┬──────────────╮
│ id │ name         │
╞════╪══════════════╡
│ 2  │ Server Files │
╰────┴──────────────╯
```

```shell
ascli faspex5 shared_folders browse %name:'Server Files' /folder
```

```shell
ascli faspex5 packages send @json:'{"title":"hello","recipients":[{"name":"<RECIPIENT>"}]}' --shared-folder=%name:partages /folder/file
```

> [!TIP]
> The shared folder can be identified by its numerical `id` or by name using the [percent selector](#percent-selector): `%<FIELD>:<VALUE>`. For example: `--shared-folder=3` or `--shared-folder=%name:partages`.

`ascli` first checks that the files and folders exist in the shared folder: if one is not found, the package is not created.

The transfer is executed by the server: `ascli` waits for its end, and ends with an error if the transfer fails.

The files are encrypted at rest when a password is given: Faspex encrypts the files with it, and parameter `ear_enabled` of the package is set.

```shell
ascli faspex5 packages send @json:'{"title":"hello","recipients":[{"name":"<RECIPIENT>"}]}' --shared-folder=%name:partages /folder/file --ts.content_protection_password=<PASSWORD>
```

> [!IMPORTANT]
> With `ear_enabled` and no password, Faspex would store the files of the shared folder in clear: `ascli` refuses to send such a package.

### Faspex 5: Wait for an event of a package

Command `faspex5 packages wait <PACKAGE_ID> [<EVENT>]` ends when the event happens:

| Event               | Description                                                                                              |
|---------------------|----------------------------------------------------------------------------------------------------------|
| `uploaded`          | The files are uploaded.                                                                                  |
| `completed`         | Default. The package is processed by the server and available to its recipients.                         |
| `downloaded`        | Someone downloaded the whole package.                                                                    |
| `downloaded_by_all` | Each recipient downloaded the whole package. For a shared inbox or a workgroup: at least one member did. |

It ends with an error if the event cannot happen any more, e.g. the upload failed or the package is deleted.
A short interruption of the server does not stop the command.

```shell
ascli faspex5 packages wait <PACKAGE_ID> downloaded_by_all
```

> [!NOTE]
> `downloaded_by_all` reads the members of the shared inboxes and workgroups that are recipients: the user needs the right to list them.

To get only the current status of the upload, without waiting, use: `faspex5 packages status <PACKAGE_ID>`.

### Faspex 5: Receive all packages (cargo)

To receive all packages, only once, through persistency of already received packages:

```shell
ascli faspex5 packages receive ALL --once-only=yes --query=@json:'{"status":"completed"}'
```

To initialize, that is, skip all current packages, so that next time `ALL` is used, only newer packages are downloaded:

```shell
ascli faspex5 packages receive INIT --once-only=yes
```

### Faspex 5: Invitations

There are two types of invitations for package submission: public or private.

Public invitations are for external users; provide only the email address.

```shell
ascli faspex5 invitations create @json:'{"email_address":"john@example.com"}' --fields=access_url
```

Private invitations are for internal users: provide the user or shared inbox identifier through field `recipient_name`.

### Faspex 5: Cleanup packages

> [!WARNING]
> Operation requires admin level.

The default automated cleanup period can be displayed with:

```shell
ascli faspex5 admin configuration show --fields=days_before_deleting_package_records
```

This parameter can be modified with:

```shell
ascli faspex5 admin configuration modify @json:'{"days_before_deleting_package_records":30}'
```

To start package purge, that is, permanently remove packages marked for deletion older than `days_before_deleting_package_records`, use command:

```shell
ascli faspex5 admin clean_deleted
```

> [!NOTE]
> The expiration period taken by default is the one from `admin configuration show`.
> To use a different period than the default, specify it on command line with: `@json:'{"days_before_deleting_package_records":15}'`

To delete all packages, one can use the following command:

```shell
ascli faspex5 packages list --box=ALL --out.fields=id --format=csv | ascli faspex5 packages delete @lines:@stdin: --bulk=yes
```

> [!NOTE]
> Above command will mark all packages for deletion, and will be permanently removed after the configured period (`clean_deleted` command).
> It is possible to add a filter to the list command to only delete packages matching some criteria, for example, using `--select=@ruby:'->(p){...}'` on `packages list`.

### Faspex 5: Cleanup application events

> [!WARNING]
> Operation requires admin level, and Faspex 5.0.10 or later.

Faspex 5 deletes old application events (logins, package and configuration changes, background jobs...) with a retention policy for each event type, applied every day.
In the web UI: **Admin** &rarr; **Activity** &rarr; **Application events** &rarr; **Retention policy**.

To list the retention policies:

```shell
ascli faspex5 admin events purge policies list
```

To change the retention policy of an event type, e.g. keep successful logins for 90 days:

```shell
ascli faspex5 admin events purge policies modify %event_type:login_success @json:'{"active":true,"duration":90}'
```

`duration` is in days (1 to 1825), and `active` turns the policy on or off.

To delete events of some types older than a number of days, once (in the web UI: **Free up space**):

```shell
ascli faspex5 admin events purge once @json:'{"event_types":["login_success","login_failed"],"duration":90}'
```

The result is the number of events deleted for each type.
The event types are the ones of the retention policies: `ascli faspex5 admin events purge policies list --fields=event_type`.

### Faspex 5: Admin: Unlock user

To unlock a user, you can deactivate and then re-activate the user:

```shell
ascli faspex5 admin accounts modify %name:some.user@example.com @json:'{"account_activated":false}'
```

```shell
ascli faspex5 admin accounts modify %name:some.user@example.com @json:'{"account_activated":true}'
```

> [!TIP]
> This example uses the [percent selector](#percent-selector), but the numerical ID can be used as well.

To send a password reset link to a user, use command `faspex5 admin accounts reset_password <ACCOUNT_ID>`.

### Faspex 5: Admin: Change the preferences of users

Command `faspex5 user profile modify` changes the preferences of the user of the token only (`PUT /api/v5/account/preferences`):
`client_settings`, `rows_per_page`, `locale`, and so on.
Command `faspex5 admin accounts modify` refuses them (error 1014: unpermitted parameter).

To change them for other users, an administrator creates an API client that allows impersonation.
In the web UI: Admin &rarr; Configurations &rarr; API Clients &rarr; Create:

- **Enable JWT grant type**: checked (`allow_jwt_grant`)
- **Authentication**: **Global key** (`allow_global_key`), and paste the public key of `<PRIVATE_KEY_FILE>` in **Global public key in PEM format** (`public_key`)
- **Access**: **All users** (`access_grant_all_users`)

With the private key of this client, `ascli` gets a token for the user given in option `username`:

```shell
ascli faspex5 user profile show --auth=jwt --client-id=<CLIENT_ID> --private-key=@file:<PRIVATE_KEY_FILE> --username=<USERNAME>
```

> [!WARNING]
> The private key of this client opens a session as any user: keep it secret, or delete the client after use.

`client_settings` is a JSON object in a string, written by the web UI, and a new value replaces the previous one.
To change one key, read the value, change the key, and write the whole object.
For example, key `transferClient` is the transfer client chosen by the user, `CONNECT` or `DESKTOP`.
With options `url`, `auth`, `client_id` and `private_key` in the default preset:

```shell
ascli faspex5 user profile show --username=<USERNAME> --format=text --out.query=@ruby:'->(p){(JSON.parse(p["client_settings"]) rescue {}).merge("transferClient"=>"DESKTOP").to_json}' | ascli faspex5 user profile modify --username=<USERNAME> @: client_settings=@stdin:chomp
```

### Faspex 5: Faspex 4-style post-processing

The command `ascli faspex5 postprocessing` emulates Faspex 4 post-processing script execution in Faspex 5.
It implements a web hook for Faspex 5 and calls a script with the same environment variables as set by Faspex 4.
Environment variables are set to the values provided by the web hook, which are the same as Faspex 4 post-processing.
Only values whose key starts with `faspex_` are passed: other keys are ignored, as they could change the behavior of the script (e.g. `PATH`).
A structured value (object or array) is passed as JSON.

It allows migrating workflows from Faspex 4 to Faspex 5 while preserving scripts.
Nevertheless, in the long term, a native approach shall be considered, such as using Aspera Orchestrator or other workflow engine, using Faspex 5 native web hooks or File Processing.

It is invoked like this:

```shell
ascli faspex5 postprocessing
```

An optional positional parameter can be provided as [Extended Value](#extended-value-syntax) `Hash`:

| Field | Type | Description |
| --------------------- | --------------------- | -------------------------------------------------------------------------------- |
| `allowed_ips` | `String, Array[String]` | IP address or network (CIDR, e.g. `10.89.0.0/24`), or list of them, allowed to call the listener. Requests from any other source IP are rejected with HTTP 403. When not set, no IP restriction is applied. This parameter or `secret_token` is required when `url` is not a local address. |
| `cert` | `String` | Path to the TLS certificate file. Accepted formats: PEM (`.pem`) or PKCS12 (`.p12` / `.pfx`).<br/>Example: `/path/to/cert.pem`. |
| `chain` | `String` | Path to the PEM certificate chain file (appended as extra chain certificates).<br/>Example: `/path/to/chain.pem`. |
| `fail_on_error` | `Bool` | When `true`, return HTTP 500 if the script exits with a non-zero status code. When `false` (default), the exit code is reported in the response body but HTTP 200 is returned.<br/>Default: `false`. |
| `key` | `String` | Path to the PEM private key file, or the PKCS12 passphrase when `cert` is a `.p12`/`.pfx` file.<br/>Example: `/path/to/key.pem`. |
| `script_folder` | `String` | Folder containing the post-processing scripts. The URL path (after the base path) is appended to this folder to locate the script to execute.<br/>Default: `.`.<br/>Example: `/opt/faspex/scripts`. |
| `secret_token` | `String` | Shared secret for webhook authentication. When set, every incoming request must include `?token=<value>` in the URL; requests without the correct token are rejected with HTTP 401. Configure the Faspex webhook URL as `http://host:port/path/script.sh?token=<value>`. This parameter or `allowed_ips` is required when `url` is not a local address. Generate it with `openssl rand -hex 32`: a weak token is refused (see `secret_token_min_bits`). |
| `secret_token_min_bits` | `Integer` | Minimum estimated strength of `secret_token`, in bits (log2 of the number of guesses to find it). The strength is estimated with gem `zxcvbn` if installed, else with a built-in estimate that detects repeats, sequences, keyboard rows, words and years. `0` disables the check. A random token of 32 bytes (`openssl rand -hex 32`) is far above the default.<br/>Default: `80`. |
| `timeout_seconds` | `Integer` | Maximum time in seconds to wait for the script to complete before killing it.<br/>Default: `60`. |
| `url` | `String` | Address and port the server listens on. Use `https://` with `cert`/`key` for TLS.<br/>Default: `http://localhost:8080`. |

For details on `url` and HTTPS (`cert`, `key`, `chain`), see [Web service](#web-service).

When a request on `ascli` is received the following happens:

- If `allowed_ips` is set, `ascli` checks the source IP address of the request (else HTTP 403).
- If `secret_token` is set, `ascli` checks the `token` parameter of the URL (else HTTP 401).
- `ascli` gets the path of the URL called.
- It removes the **base path** of base URL.
- It prepends it with the value of `script_folder`.
- It executes the script at that path, if it exists (else HTTP 404) and is inside `script_folder` (else HTTP 403).
- The script is killed if it does not finish within `timeout_seconds`.
- Upon success, a success code is returned.

For example:

```shell
ascli faspex5 postprocessing @json:'{"url":"http://0.0.0.0:8080/processing","script_folder":"/opt/scripts","secret_token":"<TOKEN>"}'
```

Generate the token with `openssl rand -hex 32`.
A weak token is refused at startup: its strength is estimated in bits, and shall be at least `secret_token_min_bits`.
The estimate uses the optional gem `zxcvbn` if installed, else a built-in estimate.

In Faspex 5, the URL of the webhook endpoint shall be reachable from within Faspex containers.
For example, if `ascli` is running on the host, the URL hostname shall not be `localhost`, as this refers to the local address inside the Faspex container.
Instead, one can specify the **IP address of the host** or `host.containers.internal` (Check `podman` manual).
So, `ascli` shall listen on an address reachable from the containers: the IP address of the host, or `0.0.0.0` for all interfaces.

> [!NOTE]
> **Security**: by default the listener binds to loopback (`localhost`) and is not reachable from outside the host (see [Web service](#web-service)).
> When `url` is not a loopback address, at least one of the following protections is required:
>
> - **`secret_token`**: include the token in the Faspex webhook URL: `http://host:8080/processing/script1.sh?token=<TOKEN>`. Requests without the correct token are rejected with HTTP 401.
> - **`allowed_ips`**: restrict the listener to the known Faspex container IPs or network, e.g. `@json:'{"allowed_ips":["192.168.1.10","10.89.0.0/24"]}'`. Requests from other IPs are rejected with HTTP 403.

Define the web hook as follows:

**Webhook endpoint URI**: `http://host.containers.internal:8080/processing/script1.sh?token=<TOKEN>`

Then the post-processing script executed will be `/opt/scripts/script1.sh`.

A Ruby script can also be evaluated in the process of `ascli`, instead of being executed in a new process.
For this, add `lambda` to the query of the URL, e.g. `http://host.containers.internal:8080/processing/notify.rb?token=<TOKEN>&lambda`.
The script shall have extension `.rb`, and return a lambda, which is called with all the webhook values (`Hash`).
For example:

```ruby
->(params) { File.write('/tmp/last_package.txt', params['faspex_pkg_name']) }
```

The lambda runs with the privileges and configuration of `ascli`, and is stopped after `timeout_seconds`.

### Faspex 5: Faspex 4 Gateway

> [!NOTE]
> This is not a feature for production.
> It's provided for testing only.

For legacy Faspex client applications that use the `send` API (only) of Faspex v4, the command `gateway` provides the capability to present an API compatible with Faspex 4, and it will call the Faspex 5 API.

It takes an optional `Hash` argument:

| Field | Type | Description |
| ----------------- | ------- | -------------------------------------------------------------------------------- |
| `cert` | `String` | Path to the TLS certificate file. Accepted formats: PEM (`.pem`) or PKCS12 (`.p12` / `.pfx`).<br/>Example: `/path/to/cert.pem`. |
| `chain` | `String` | Path to the PEM certificate chain file (appended as extra chain certificates).<br/>Example: `/path/to/chain.pem`. |
| `key` | `String` | Path to the PEM private key file, or the PKCS12 passphrase when `cert` is a `.p12`/`.pfx` file.<br/>Example: `/path/to/key.pem`. |
| `password` | `String` | Password expected from clients in HTTP Basic authentication, for the above `username`. Generate it with `openssl rand -hex 32`: a weak password is refused (see `password_min_bits`).<br/>Example: `<PASSWORD>`. |
| `password_min_bits` | `Integer` | Minimum estimated strength of `password`, in bits (log2 of the number of guesses to find it). The strength is estimated with gem `zxcvbn` if installed, else with a built-in estimate that detects repeats, sequences, keyboard rows, words and years. `0` disables the check. A random password of 32 bytes (`openssl rand -hex 32`) is far above the default.<br/>Default: `80`. |
| `url` | `String` | Address and port the server listens on. Use `https://` with `cert`/`key` for TLS.<br/>Default: `http://localhost:8080`. |
| `username` | `String` | Username expected from clients in HTTP Basic authentication. Set together with `password`. When not set, requests are accepted without authentication. Mandatory when `url` is not a loopback address (`localhost`, `127.0.0.0/8`, `::1`).<br/>Example: `fx4_user`. |

For details on `url` and HTTPS (`cert`, `key`, `chain`), see [Web service](#web-service).

Example:

```shell
ascli faspex5 gateway @json:'{"url":"https://localhost:12345/aspera/faspex","username":"fx4","password":"<PASSWORD>"}'
```

Clients authenticate with HTTP Basic, as on Faspex 4, with the `username` and `password` of the gateway.
Generate the password with `openssl rand -hex 32`.
A weak password is refused at startup: its strength is estimated in bits, and shall be at least `password_min_bits`.
`username` and `password` are mandatory when `url` is not a loopback address (see [Web service](#web-service)): anyone reaching the gateway could send packages to anyone, as the Faspex 5 user.
When they are not set, requests are accepted without authentication.

There are many limitations:

- It's only to emulate the Faspex 4 `send` API (send package).
- No support for remote sources, only for an actual file transfer by the client.
- The client must use the transfer spec returned by the API (not `faspe:` URL).
- Tags returned in transfer spec must be used in transfer.
- Only a single authentication is possible (per gateway) on Faspex 5: all packages are sent by the same Faspex 5 user.

Behavior:
The API client calls the Faspex 4 API on the gateway, then the gateway transforms this into a Faspex 5 API call, which returns a transfer spec, which is returned to the calling client.
The calling client uses this to start a transfer to HSTS, which is managed by Faspex 5.

Errors are those of Faspex 4:

- A failed package creation, also with invalid parameters, is answered with HTTP code `200` and `{"error":{"code":32770,"user_message":"Package creation failed","internal_message":"<cause>"}}`.
- Other errors (credentials, endpoint, request refused) are answered with the HTTP code of the error and `{"code":<code>,"user_message":"<message>"}`.

### Faspex 5: Get Bearer token to use API

If a command is missing, then it is still possible to call the API directly on the command line using `curl`:

```shell
curl -H "Authorization: $(ascli faspex5 bearer_token --out.secrets=yes)" https://faspex5.example.com/aspera/faspex/api/v5/<API_ENDPOINT>
```

## Plugin: `shares`: IBM Aspera Shares v1

IBM Aspera Shares gives users access to folders (**shares**) of one or several transfer servers (**nodes**), with permissions per user or group.
With this plugin, a user lists, sends and receives files, and an administrator manages nodes, shares, users, groups and their permissions.

Shares supports the **Node API** for the files and transfers, and its own API for the administration, documented here:

<https://developer.ibm.com/apis/catalog/aspera--aspera-shares-api/Introduction>

### Shares: Connection

| Option     | Description |
|------------|-------------|
| `url`      | URL of Shares: `https://shares.example.com` |
| `auth`     | `basic` (default): user name and password. `web`: login with a browser, see [Authentication of SAML users](#authentication-of-saml-users) |
| `username` | Shares user |
| `password` | Password of this user |

The [wizard](#wizard) checks that the URL is Shares, and creates an [Option Preset](#option-preset) used by default for the plugin.
It tells if SAML is configured in Shares, and asks which authentication to use, unless option `auth` or `password` is given.

```shell
ascli config wizard @: url=https://shares.example.com plugin=shares
```

Without the wizard:

```shell
ascli config preset set <SHARES_PRESET> @: url=https://shares.example.com username=<USERNAME> password=<PASSWORD>
ascli config preset set default shares <SHARES_PRESET>
```

Then check the server, and the access of the user:

```shell
ascli shares health
ascli shares share list
```

- `health` needs only `url`. It displays the version, the state of the Node API of Shares, of the license, and of each node (`critical` if a node is not active).
  See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.
- `share list` displays the shares that the user can access.

### Shares: Files and transfers

The first folder of a path is the name of a share: `/` lists the shares, `/share1/folder1` is a folder of share `share1`.

```shell
ascli shares files browse /
ascli shares files browse /share1 --query.recursive=true
ascli shares files upload --to-folder=/share1/folder1 file1.pdf file2.pdf
ascli shares files download --to-folder=. /share1/folder1/file1.pdf
ascli shares files mkdir /share1/folder2
ascli shares files rename /share1/folder1 file1.pdf file3.pdf
ascli shares files delete /share1/folder1/file3.pdf
```

- The commands are those of plugin [`node`](#file-operations) (gen3): same arguments and same parameters of option `query`.
- The files are transferred directly with the node of the share, by the [transfer agent](#transfer-clients-agents): `ascp` by default.
  The system where `ascli` runs shall be able to connect to the node, not only to Shares, or use the [HTTP Gateway](#agent-http-gateway).
- `shares files sync` keeps a local folder and a folder of a share identical: see [IBM Aspera Sync](#ibm-aspera-sync).

```shell
ascli shares files sync push /data/outbox --to-folder=/share1/inbox
```

### Shares: Administration

The commands `shares admin` need an administrator of Shares; some of them are also accepted for a user who manages shares (`manage_permission`).
The payload for creation is the same as for the API: parameters are provided as a positional `Hash`.
[`help`](#schema-discovery-with-help) in place of this argument displays its fields, for shares, local users and groups, and permissions: e.g. `shares admin share create help`.

An identifier can be replaced by a name: `%name:<NAME>` for a node, share or group, `%username:<USERNAME>` for a user (but not for a user in a group: `group ... users`).

#### Shares: Nodes and shares

Attributes to create a node:

| Attribute    | Required | Default |
|--------------|----------|---------|
| `name`       | Yes      |         |
| `host`       | Yes      |         |
| `api_username` | Yes    |         |
| `api_password` | Yes    |         |
| `port`       |          | `9092`  |
| `ssl`        |          | `true`  |
| `verify_ssl` |          | `false` |
| `timeout`    |          | `30` (seconds) |
| `open_timeout` |        | `10` (seconds) |

Declare a node, then create a share in a folder of this node (`node_id` is the `id` displayed by the first command):

```shell
ascli shares admin node create @: name=node1 host=node1.example.com api_username=<USERNAME> api_password=<PASSWORD>
ascli shares admin share create @: node_id=1 name=test1 directory=test1 create_directory=true
ascli shares admin share list
```

The path `directory` is relative to the folder of the node user (`docroot`).
Without `create_directory`, the folder shall already exist.

#### Shares: Users and groups

Users and groups come from several directories, each with its own commands:

| Command       | Use |
|---------------|-----|
| `user local`  | Users whose password is in Shares: create, list, show, modify, delete |
| `user ldap`   | `add`: declare in Shares a user of an LDAP directory, given by its name |
| `user saml`   | `import`: declare a SAML user before its first login. Fields: `id`, `name_id`, and optionally `email`, `given_name`, `surname` |
| `user all`    | All the users known by Shares, whatever their directory: list, show, delete, and their settings |
| `user search` | Search in the directories, also users not yet declared in Shares |

The commands `local`, `ldap`, `all` and `search` also exist for `group`.

```shell
ascli shares admin user local create @: username=jane email=jane@example.com first_name=Jane last_name=Doe send_welcome_email=true
ascli shares admin group local create @: name=sales
ascli shares admin user all list
ascli shares admin user search list --query.name=jane
```

> [!NOTE]
> A local user has two identifiers: `id` for the commands `local`, and `user_id` for the commands `all` and for the permissions.
> Both are displayed by `user local list`. In `user all list`, the second one is `id`.

To add a local user to a local group, use `modify` with an empty `Hash`, with the identifier `id` of the user in `user local list`.
`delete` removes the user from the group, not from Shares.

```shell
ascli shares admin group local users %name:sales modify <LOCAL_USER_ID> @json:{}
ascli shares admin group local users %name:sales list
```

To add an LDAP or SAML user to a local group, use `group all users` in the same way, with the identifier of `user all list`.

`app_authorizations` gives access to the web application (`app_login`), to the API (`api_login`), and to the administration (`admin`):

```shell
ascli shares admin user all app_authorizations %username:jane show
ascli shares admin user all app_authorizations %username:jane modify @: admin=true
```

#### Shares: Permissions

Example: Grant access to a user on a share, and list user permissions on it.

```shell
user_id=$(ascli shares admin user all show %username:john@example.com --out.fields=id --out.level=data)

ascli shares admin share user_permissions %name:test1 create @json:'{"user_id":'$user_id',"browse_permission":true,"download_permission":true,"upload_permission":true}'

ascli shares admin share user_permissions %name:test1 list
```

Share permissions are granted, modified and revoked on the share, with `share user_permissions` and `share group_permissions` (`create`, `list`, `show`, `modify`, `delete`).
They are identified by the user or group identifier: e.g. `show %username:john@example.com`.
Permissions not specified on creation take their default value: only `browse_permission` is granted.
Available permissions: `browse_permission`, `download_permission`, `upload_permission`, `mkdir_permission`, `delete_permission`, `rename_permission`, `content_availability_permission`, `manage_permission`.

> [!NOTE]
> The permissions of a user or group on all shares are listed with `user all share_permissions` and `group all share_permissions`.
> These are read-only (`list` and `show`): to change them, use `share user_permissions` and `share group_permissions`.

Example: Give a user (`jane@example.com`) the same share permissions as another user (`john@example.com`), using `jq`.

```shell
new_user_id=$(ascli shares admin user all show %username:jane@example.com --out.fields=id --out.level=data)
ascli shares admin user all share_permissions %username:john@example.com list --out.format=json --out.level=data |
  jq -c '.[]' | while read -r permission; do
    ascli shares admin share user_permissions "$(jq .share_id <<< "$permission")" create @json:"$(jq -c --argjson id "$new_user_id" '{user_id: $id} + with_entries(select(.key | endswith("_permission")))' <<< "$permission")"
  done
```

#### Shares: Transfer settings

`transfer_settings` sets the target rates, the maximum rates, the policies and the encryption, for all the users, for a group or for a user.
A setting of a user or group replaces the global one, and `delete` removes all the settings of this user or group:

```shell
ascli shares admin transfer_settings show
ascli shares admin transfer_settings modify @: upload_target_rate_cap='500 Mbps' starting_policy=fair
ascli shares admin user all transfer_settings %username:jane modify @: upload_target_rate_cap='100 Mbps'
ascli shares admin user all transfer_settings %username:jane delete
```

The other administration commands are `ldap_config` (LDAP directories), `smtp_server` (sending of emails), `directory` (list of the directories) and `authenticate` (check the password of a user, and optionally that it has a permission).

### Authentication of SAML users

By default, `shares` authenticates with `username` and `password`.
A user that has only a SAML identity (no local password) can authenticate with a web browser: `--auth=web`.

```shell
ascli shares --url=https://shares.example.com --auth=web files browse /
```

Option `ui.web_auth` selects how the result of the login is received (see [Web login flow](#web-login-flow)):

- `port` (default): automatic when the browser runs on the same system as `ascli`.
  `ascli` listens on a local port (`--redirect-uri`, default: `http://localhost:12345`), opens the SAML login page of Shares (`/auth/saml`) in the browser with this URL in `RelayState`, and receives the OAuth tokens there.
  The host of `redirect_uri` shall be loopback: `localhost`, an address of `127.0.0.0/8`, or `[::1]`.
- `paste`: the browser may run on another system than `ascli` (for example, `ascli` runs on a server accessed with SSH), without tunnel.
  No local port is opened and `--redirect-uri` is not used.
  `ascli` generates a random `state` and opens the SAML login page with `RelayState` `aspera://device-code?state=<state>`.
  After login, Shares displays a code (a long text of letters, digits, `-` and `_`), and tells how long the code and the session token are valid. The user copies the code and pastes it in the prompt of `ascli` ([hidden](#hidden-input), as the code contains a token).
  The mark of the prompt becomes `✓` if the code is valid, else `✗`. A code that is not valid is asked again.
  If standard input is not a terminal, the code is read from it.
  `ascli` checks that the `state` of the code is the one it generated.
  The code is valid for **15 to 30 minutes** after its display: it is encrypted with a key derived from the `state` and from the current time in slots of 15 minutes (the previous and the next slot are also accepted).
  So the clocks of the Shares server and of the system that runs `ascli` shall be correct (less than 15 minutes apart), and the code shall be pasted soon after the login, otherwise `ascli` reports an expired code or a wrong clock, and the login shall be done again.
  The code is also protected against typing errors and modification.

The token is saved, and renewed with its refresh token: the browser is opened again only if this fails.
Shares gives a token and a refresh token that both expire after 24 hours: then a new login is needed, unless the token is refreshed before (see `token_refresh_max_age` in [HTTP socket parameters](#http-socket-parameters)).
For example, with `--http.token_refresh_max_age=12h` (or in the preset of Shares), a command executed between 12 and 24 hours after the last refresh refreshes the token: the session lasts as long as no more than 12 hours pass between two commands (24 hours minus `token_refresh_max_age`).
A higher value shortens this interval: with `24h` or more, the token is refreshed too late, when the refresh token has already expired.
The patch [`docs/shares/zz_oauth2_token_lifetimes.rb`](shares/zz_oauth2_token_lifetimes.rb) of the GitHub repository gives different lifetimes: 1 hour for the token, and 15 days for the refresh token, from the login or the last refresh (values set in the file).
`ascli` then refreshes the token when it expires: the session lasts as long as a command is executed at least once every 15 days, without `token_refresh_max_age`.
This patch is installed and removed like the patch below. It applies to all the OAuth clients of Shares: a client that does not refresh its token logs in again after 1 hour.
Option `username` is optional: with it, the token is saved for this user.

> [!IMPORTANT]
> Shares does not have the OAuth authorization code grant: both ways require a specific patch of Shares, which returns the tokens when `RelayState` is a loopback URL (`port`) or `aspera://device-code?state=<state>` (`paste`).
> The patch is the file [`docs/shares/zz_saml_cli_relay_state.rb`](shares/zz_saml_cli_relay_state.rb) of the GitHub repository.
> It is temporary code, provided until an equivalent function is officially released in Shares.
> It modifies no file of Shares: to install it, copy it to `<shares_rails_root>/config/initializers/` on the Shares server and restart Shares; to remove it, delete the file and restart Shares.
> With a Shares without the patch, `ascli` reports that no token was received.
> This feature works only with this patch: it is not a standard function of Shares, and it has not been validated on a released version of Shares yet.
> It may change with the final implementation in Shares: the `RelayState` values, the format of the code (and so its validity and its encryption) and the returned fields can differ, and `ascli` will then be adapted. Do not rely on the current format outside of `ascli`.
> The tokens given by Shares go through the browser (in the URL, or in the code): `ascli` immediately exchanges the refresh token for a new token, so that the tokens that were visible are not valid any more.

### Shares: Limits

- The API does not configure SAML, the license, the messages and the appearance: use the web interface of Shares.
- The API does not give the history of the transfers: use the web interface, or the [events of the node](#listing-transfer-events).
- For a user or group of any directory, `all` has no `create` nor `modify`: use the commands of its directory (`local`, `ldap`, `saml`).

### Tested commands for `shares`

> [!NOTE]
> Add `ascli shares` in front of the following commands:

```shell
admin authenticate @: username=my_username password=<PASSWORD>
admin directory list
admin group all list
admin group search list
admin node list
admin share list --fields=DEF,-status,status_message
admin share user_permissions %name:my_share list
admin share user_permissions %name:my_share modify %username:my_username @json:'{"browse_permission":true}'
admin transfer_settings modify @: min_connect_version=3.6.1
admin transfer_settings show --format=json
admin user all app_authorizations %username:my_username modify @: app_login=true
admin user all app_authorizations %username:my_username show
admin user all list
admin user all share_permissions %username:my_username list
admin user all share_permissions %username:my_username show %name:my_share
admin user ldap add the_name
admin user local list
admin user saml import @json:'{"id":"the_id","name_id":"the_name"}'
admin user search list
files browse /
files delete my_share_folder/new_folder
files delete my_share_folder/test_file.bin
files download --to-folder=. my_share_folder/test_file.bin
files download --to-folder=. my_share_folder/test_file.bin my_share_folder/test_file.bin --transfer.agent=httpgw --transfer.url=https://tst.example.com/path
files mkdir my_share_folder/new_folder
files sync bidi /data/local_sync --to-folder=my_share_folder/synctst @json:'{"reset":true}'
files sync push /data/local_sync --to-folder=my_share_folder/synctst
files sync push /data/local_sync --to-folder=my_share_folder/synctst @: reset=true
files upload 'faux:///test-file?1m' --to-folder=my_share_folder --transfer.agent=httpgw --transfer.url=https://tst.example.com/path --transfer.synchronous=true --transfer.api_version=v1 --transfer.upload_chunk_size=100000
files upload --to-folder=my_share_folder test_file.bin
files upload --to-folder=my_share_folder test_file.bin --transfer.agent=httpgw --transfer.url=https://tst.example.com/path
files upload send_folder --to-folder=my_share_folder --transfer.agent=httpgw --transfer.url=https://tst.example.com/path --transfer.synchronous=true --transfer.api_version=v1 --transfer.upload_chunk_size=100000
health --url=https://shares.example.com/path
info
share list
```

## Plugin: `console`: IBM Aspera Console

IBM Aspera Console monitors and controls the transfers of all the transfer servers (nodes) that it manages.
With this plugin, `ascli` lists the transfers seen by Console, shows why one failed, pauses, resumes or reruns it, and submits new transfers between two endpoints known by Console.

The transfers are executed by the nodes: `ascli` only sends requests to the Console API, and files do not go through the system where `ascli` runs.
To send or receive files of this system, use the plugin of the application (`aoc`, `faspex5`, `shares`...) or of the server (`server`, `node`).

### Console: Connection

| Option     | Description |
|------------|-------------|
| `url`      | URL of Console, with its path: `https://console.example.com/aspera/console` |
| `username` | Console user |
| `password` | Password of this user |

The API uses HTTP Basic authentication with a user of Console.
The commands give access to what this user is allowed to do in Console.

The [wizard](#wizard) finds the URL from the address of the server, checks that it is Console, and creates an [Option Preset](#option-preset) used by default for the plugin:

```shell
ascli config wizard @: url=console.example.com plugin=console
```

Without the wizard:

```shell
ascli config preset set <CONSOLE_PRESET> @: url=https://console.example.com/aspera/console username=<USERNAME> password=<PASSWORD>
ascli config preset set default console <CONSOLE_PRESET>
```

Then check the access:

```shell
ascli console health
```

Two components are displayed: `console process` (Console is started, no authentication needed) and `console api` (the API accepts the user and password).
See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.

### Console: List and filter transfers

```shell
ascli console transfer current list
```

By default, it lists the transfers of the last 24 hours, and displays `id`, `contact`, `name` and `status`.
Other fields are displayed with option `--out.fields`, for example `error_description`, `source`, `destination`, `started_at`, `bytes_transferred` (`ALL` for all fields).

Query parameters `from` and `to` select another period, of at most 24 hours: for a longer time, execute the command once per day.
They also accept the syntax of [`@date:`](#dates), for example the last 2 hours, then a given day:

```shell
ascli console transfer current list --query.from=now-2h
ascli console transfer current list --query.from='2026-02-28 00:00:00' --query.to='2026-03-01 00:00:00'
```

A date without time zone is in UTC, as for Console, e.g. `2026-02-28 12:00:00`.

Query parameter `filter` selects transfers, with this syntax:

```text
(field operator value)and(field operator value)...
```

- Fields: `started_at`, `stopped_at`, `status`, `transfer_name`, `contact`, `filename`.
- Operators: `eq`, `neq`, `gt`, `gte`, `lt`, `lte`, `contain`, `start_with`, `match_re`, `in`, `is_null`, `is_not_null`.
  Dates do not accept `contain`, `start_with` and `match_re`; `filename` does not accept `contain` and `match_re`.
- Value: a list separated by commas for `in`; for `is_null` and `is_not_null` it is not used, but an expression without value is refused: give any text.

For example, the transfers in error whose name contains `daily`, with the reason of the error:

```shell
ascli console transfer current list --query.filter='(status eq error)and(transfer_name contain daily)' --out.fields=id,name,status,error_description
```

`ascli` converts `filter` to the parameters of the API: `filter1`, `comp1`, `val1`, `filter2`... These can also be given directly in option `query`.

Console applies `filter`, before it sends the result. To compute on the result, for example to count, use [`--out.query`](#filtering-results):

```shell
ascli console transfer current list --out.query='length(@)'
```

### Console: Follow and control a transfer

The other commands take the `id` displayed by the list:

```shell
ascli console transfer current show <TRANSFER_ID>
ascli console transfer current files <TRANSFER_ID> --query.errors_only=true
```

- `show` displays the details: rates, policy, paths, number of files completed, failed and skipped, `error_description`, `session_uuid`...
- `files` lists the files. Query parameters: `errors_only`, `path_match` (text anywhere in the path), `limit` (100 by default, which is the maximum) and `offset` (number of files to skip, to get the next ones).

| Command | Action |
|---------|--------|
| `pause`, `resume`, `cancel` | Same as the buttons of the page **Activity** of Console |
| `start` | Starts now a transfer scheduled for later |
| `rerun` | Submits the same transfer again, and displays the `id` of the new one. Only for a transfer started by Console |
| `change_rate` | Changes the target and minimum rates, in kbps |
| `change_policy` | Changes the policy: `Fair`, `Fixed` or `Trickle` |

```shell
ascli console transfer current pause <TRANSFER_ID>
ascli console transfer current change_rate <TRANSFER_ID> @json:'{"target_rate_kbps":"50000","min_rate_kbps":"0"}'
ascli console transfer current change_policy <TRANSFER_ID> @: policy=Fair
```

If transfers wait in a queue of Console, `transfer queue <QUEUE_ID> list` displays them, the next one to start first, and `move_forwards` and `move_back` change the position of one of them.
The queues of a transfer (`queue_id`, position) are in field `queues` of `show`.

```shell
ascli console transfer queue <QUEUE_ID> list
ascli console transfer queue <QUEUE_ID> move_forwards <TRANSFER_ID>
```

### Console: Submit a transfer

A **simple transfer** goes from a source endpoint to a destination endpoint.
First get the identifiers of the endpoints, then submit:

```shell
ascli console endpoint list
ascli console transfer current submit @: name=daily source.endpoint_id=3 source.paths.0=/data/file1 destination.endpoint_id=4 destination.path=/in target_rate_kbps=100000
```

The result is the `id` of the new transfer: follow it with `transfer current show`.

If the endpoint has no saved credentials (`credential_type` in the list), add `password`, or `ssh_key_id` (one of `console ssh_key list`), to `source` or `destination`.
All the fields (rates, retries, encryption at rest, notifications, `scheduled_start`...) are displayed with [`help`](#schema-discovery-with-help):

```shell
ascli console transfer current submit help
```

A **smart transfer** is a template saved in Console.
The list gives those that the user is allowed to start:

```shell
ascli console transfer smart list
ascli console transfer smart submit <SMART_ID> @: source.paths.0=/data/file1
```

Give `source` only if the template lets the user choose the files when it starts, else Console refuses the request.
A template with several steps creates several transfers: one `id` per transfer is displayed.

### Console: Limits

- The Console API does not cover users, groups, nodes, reports, and the creation of endpoints and smart transfers: use the web interface of Console.
- Transfers are selected only by `id`: the syntax `%name:value` is not supported.
- `transfer smart pause` (stops the repetition of a recurring smart transfer), `admin email_server_update` and `admin nodeapi_credentials_update` (administrators only) call endpoints that exist in Console but are not in its API documentation. The content of the argument of the last two is not documented: do not use them without the help of IBM support.

### Tested commands for `console`

> [!NOTE]
> Add `ascli console` in front of the following commands:

```shell
endpoint list
health
ssh_key list
transfer current files <ID>
transfer current list --query.filter='(transfer_name contain aoc)'
transfer current list --query=@json:'{"filter1":"transfer_name","comp1":"contain","val1":"aoc"}'
transfer current show <ID>
transfer smart list
transfer smart sub <SMART_ID> @: source.paths.0=my_smart_file source_type=user_selected
```

## Plugin: `orchestrator`: IBM Aspera Orchestrator

To write workflow files without the designer, refer to the [Aspera Orchestrator Development Guide](https://github.com/laurent-martin/aspera-orchestrator-plugins-doc/blob/main/docs/orchestrator-development-guide.md): file format, graph, execution, examples and REST API.

Command `workflows development` gives access to the documentation for workflow development, read from GitHub.
Without argument, it lists the documents: the guide (`guide`), the [Action Template Reference](https://github.com/laurent-martin/aspera-orchestrator-plugins-doc/blob/main/docs/action-template-reference.md) (`templates`) and the Plugin Manual (`manual`).
After the name of a document: `toc` lists its sections, `full` displays the whole document, and `section <anchor>` displays only one section: the guide and the manual are large, use `toc` first.
It does not require access to Orchestrator.
The [MCP server](#plugin-mcp-model-context-protocol-server) instructs AI assistants to read it before writing or modifying a workflow.

```shell
ascli orchestrator workflows development guide toc
ascli orchestrator workflows development templates section customruby
```

Commands `plugins spec` display the specifications of action plugins, read from GitHub: [plugins.yml](https://github.com/laurent-martin/aspera-orchestrator-plugins-doc/blob/main/docs/plugins.yml).
For each plugin: template attributes (label, allowed values, defaults), and inputs and outputs of its steps, with the template settings they depend on.
The fields are described in section [Plugin specifications](https://github.com/laurent-martin/aspera-orchestrator-plugins-doc/blob/main/docs/orchestrator-development-guide.md#plugin-specifications) of the guide.
`toc` lists the plugins, with the anchor of their section in the Plugin Manual (`manual_anchor`, for `workflows development manual section`).
`show` with a plugin name (class name, case insensitive) displays its specification, or one section: `attributes`, `inputs` or `outputs`.
It does not require access to Orchestrator.
Option `plugin_specs` gives another URL or path of the file, for example for another version of Orchestrator.

```shell
ascli orchestrator plugins spec toc --select=@json:'{"category":"Triggers"}'
ascli orchestrator plugins spec show AmazonS3Operation --format=yaml
ascli orchestrator plugins spec show ascpclient inputs
```

### Authentication

The Orchestrator plugin supports different credentials and authentication styles configured via `--auth_style`:

- **Username / Password** (`--username` and `--password`):
  - `--auth_style=token` (default): Exchanges credentials for a JWT Bearer token via `/api/login`.
  - `--auth_style=basic`: Standard HTTP Basic Authentication.
  - `--auth_style=query`: Passes credentials in URL query parameters (`?login=...&password=...`).
- **Username / API Key** (`--username` and `--apikey`): the API key is the one of the user, so the user name is required.
  - `--auth_style=token` (default): Exchanges the API key for a JWT Bearer token via `/api/login`.
  - `--auth_style=query`: Passes the API key in URL query parameters (`?login=...&api_key=...`).

### Start a workflow

Command `workflows start` creates a work order:

```shell
ascli orchestrator workflows start <WORKFLOW_ID> [<PARAMETERS>] [<EXECUTION>]
```

- `parameters`: `Hash` of external parameters of the workflow (optional).
- `execution`: `Hash` controlling the execution of the work order (optional):

  | Key           | Type      | Description |
  |---------------|-----------|-------------|
  | `synchronous` | `Boolean` | Wait for completion of the work order (default: `false`). |
  | `step`        | `String`  | Name of the work step providing the result. |
  | `variable`    | `String`  | Name of the output variable of `step` returned as result. |

  `step` and `variable` must be provided together, and imply `synchronous`.

By default, the call is asynchronous and returns the work order information.

Example: Start workflow `1234` with parameter `Param`, wait for completion and display the value of output `Complete_status_message` of step `ResultStep`:

```shell
ascli orchestrator workflows start 1234 @json:'{"Param":"world !"}' @json:'{"step":"ResultStep","variable":"Complete_status_message"}'
```

> [!NOTE]
> Options `synchronous` and `result` (`--result=<WORK_STEP>:<VARIABLE>`) are deprecated: use `execution` instead.

### Import a workflow

Command `workflows export` displays a workflow in Orchestrator's export format (YAML).
With option `dependencies`, it saves instead a package (`.wkf`) that also contains the sub-workflows and remote nodes used by the workflow, in the folder given by option `to_folder` (default: current folder).
Command `workflows import` creates a new workflow from such a file, and displays it, including its new `id`.
The imported workflow is a draft: publish it with `workflows publish` before starting it.

Example: Copy workflow `1234` to another Orchestrator, where the imported workflow gets `id` `5678`:

```shell
ascli orchestrator workflows export 1234 --out.file=my_workflow.yml
ascli orchestrator workflows import my_workflow.yml --preset=other_orchestrator --out.fields=id
ascli orchestrator workflows publish 5678 --preset=other_orchestrator
```

Example: Save workflow `1234` with its dependencies in folder `/tmp`, and import the package:

```shell
ascli orchestrator workflows export 1234 @json:'{"dependencies":true}' --to-folder=/tmp
ascli orchestrator workflows import /tmp/Workflow_my_workflow_v100.wkf
```

Command `workflows import` always creates a new workflow.
Command `workflows import_with_constraints` imports a workflow file already present on the Orchestrator host, either as a new workflow or as a new revision of an existing workflow (`add_as_revision`), and resolves conflicts with existing global templates, sub-workflows and remote nodes.
Command `workflows import` stores each uploaded file in folder `<run_dir>/workflows/import/` of the Orchestrator host.

Example: Add the file uploaded by a previous `workflows import` as a new revision of workflow `1234`, and publish it:

```shell
ascli orchestrator workflows import_with_constraints @json:'{"filename":"/opt/aspera/orchestrator/var/run/orchestrator/workflows/import/my_workflow.yml","add_as_revision":1234}'
ascli orchestrator workflows publish 1234
```

#### Check a workflow before import

Orchestrator does not validate the graph of a workflow on import: an invalid workflow is imported, then fails to publish, or at run time.
Command `workflows check_import` checks a workflow file (`.yml`) or package (`.wkf`) with the rules of the workflow designer, and does not need access to Orchestrator:

```shell
ascli orchestrator workflows check_import my_workflow.yml
```

It displays one line per issue, or `no problem found`.
The file is read as `@file:`: at [Security Level](#security-level) `medium`, only in `allowed_paths`, and not at level `high`.
An issue has these fields:

| Field      | Description |
|------------|-------------|
| `severity` | `error`: the workflow will not import, publish or run correctly. `warning`: to check. |
| `code`     | Stable identifier of the rule, for programs, for example `graph.step_orphan`. |
| `file`     | File of the package where the issue is (only for a `.wkf`). |
| `path`     | Where in the file, for example `graph/Step[Say hello]`. |
| `message`  | Description. |

Checked: format of the file (YAML, number of elements, plain format layout), attributes, `error_free`, action template keys, XML of the graph, `Start`, `End`, `Fail` and `Error` nodes, unique step names, step template, prerequisites, `Synch_factor`, steps that have no output or no prerequisite, references to outputs and parameters.

A package (`.wkf`) whose files exceed 256 MiB once decompressed is not checked: it is reported as an issue (`package.too_large`).

With the specifications of plugins (see `plugins spec show`), it also checks action templates and the inputs of steps, for the settings of each template:

- plugin class name, attributes of the template, and their values (type, allowed values),
- required inputs not mapped (`step.input_missing`),
- inputs that the plugin does not have with this template, which Orchestrator ignores (`step.input_unknown`),
- mapped outputs that the source step does not produce (`step.output_not_produced`).

If the specifications cannot be read (option `plugin_specs`), these checks are skipped, with a warning (`plugins.specs_unavailable`).
Not checked: the plugins enabled on the server (see `workflows find_constraints`).

Command `workflows import` runs the same check, and logs the issues as warnings; it does not stop the import.
Use `--log-level=warn` to see them.

The check is done by `ascli`, behind one method that has the shape of a REST operation: the file goes in, a structure with `valid`, `file_name` and the list of `issues` comes out.
It can be replaced by a call to Orchestrator if such an API becomes available.

#### Resolve conflicts before import

The web interface of Orchestrator lists the conflicts with existing sub-workflows, global templates and remote nodes, and the plugins to enable, and asks for a choice for each of them.
Command `workflows find_constraints` does the same for a file present on the Orchestrator host (see `workflows import_with_constraints`):

```shell
ascli orchestrator workflows find_constraints /opt/aspera/orchestrator/var/run/orchestrator/workflows/import/my_workflow.yml
ascli orchestrator workflows find_constraints /opt/aspera/orchestrator/var/run/orchestrator/workflows/import/my_workflow.yml 1234
```

The optional second argument is the id of the workflow that receives the file as a new revision.
Each line is a conflict (`type`: `subwf_constraints`, `action_template_constraints`, `remote_node_constraints`), with its `name` and the possible `choices`, or a plugin to enable (`missing_plugins`).
The `type` is the key to use in the argument of `import_with_constraints`.
Orchestrator does not check that the file exists: a wrong path gives the same answer as a file without conflict.

Orchestrator does not refuse an incomplete resolution: `workflows import_with_constraints` checks with `find_constraints` first, and refuses to import in these cases:

- Plugins are not enabled and `auto_enable_missing_plugins` is not `true` (Orchestrator fails with an internal error).
- A resolution is given for some conflicts of a type, but not all (Orchestrator imports the others as copies, without error).

`auto_enable_missing_plugins` must be a boolean (`true` or `false`): Orchestrator takes the string `"false"` as true, and `ascli` refuses a string.

### Tested commands for `orchestrator`

> [!NOTE]
> Add `ascli orchestrator` in front of the following commands:

```shell
--auth_style=query workflow list
--auth_style=token workflow list
alerts list
health
info
journal files journal --query=@json:'{"details":"false"}'
monitors list node
monitors snapshot
plugins list
plugins spec show AmazonS3Operation --format=yaml
plugins spec show ascpclient inputs
plugins spec toc --select=@json:'{"category":"Triggers"}'
portlets list
processes
queues list
queues stats
tasks list
workflow check_import orch_wf_check.yml
workflow details <WORKFLOW_ID>
workflow export <WORKFLOW_ID>
workflow inputs <WORKFLOW_ID>
workflow list
workflow outputs <WORKFLOW_ID>
workflow start <SLEEP_WORKFLOW_ID> --fields=work_order.id
workflow start <WORKFLOW_ID> @: 'Param=world !'
workflow start <WORKFLOW_ID> @: 'Param=world !' END @: step=ResultStep variable=Complete_status_message
workflow status <WORKFLOW_ID>
workflow status ALL
workflow workorders <WORKFLOW_ID>
workflow workorders <WORKFLOW_ID> --fields=id --query.max_results=1
workflows development guide toc
workflows development templates section customruby
workorder cancel <ID>
workorder output <ID>
workorder reset <ID>
workorder status <ID>
workorders stats
workorders worksteps <ORCH_WF_START_SLEEP> --select.status='In Progress' --fields=id
worksteps cancel <ID>
worksteps stats
worksteps status <ID>
```

## Plugin: `cos`: IBM Cloud Object Storage

IBM Cloud Object Storage supports high-speed transfers using the FASP protocol.
These transfers leverage the same service used by Aspera on Cloud, called the Aspera Transfer Service (ATS).
You can check the list of available ATS regions here: <https://status.aspera.io>.
There are two ways to provide credentials:

- Using existing credentials

  If you already have the endpoint, API key, and Resource Instance ID (CRN), use this method.

- Using IBM Cloud Console access

  If you do not have credentials but have access to the IBM Cloud Console, use this alternative method.

### Using endpoint, API key and Resource Instance ID (CRN)

If you already have these parameters, provide the following options to `ascli`:

| Option     | Description                                       |
|------------|---------------------------------------------------|
| `bucket`   | Bucket name                                       |
| `endpoint` | Storage endpoint URL<br/>for example, `https://s3.hkg02.cloud-object-storage.appdomain.cloud` |
| `apikey`   | API Key                                           |
| `crn`      | Resource instance ID                              |

Example: Create a Default Configuration

```shell
ascli config preset set <COS_PRESET_NAME> @: bucket=mybucket endpoint=https://s3.us-east.cloud-object-storage.appdomain.cloud apikey=<API_KEY> crn=<CRN>
ascli config preset set default cos <COS_PRESET_NAME>
```

Once configured, proceed to the [transfer example](#operations-transfers).

### Using service credential file

If you are the COS administrator and do not yet have credentials,
you can create them directly from the IBM Cloud Console (Web UI):

Steps:

- &rarr; Navigation Menu
- &rarr; [Resource List](https://cloud.ibm.com/resources)
- &rarr; [Storage](https://cloud.ibm.com/objectstorage)
- &rarr; Select your storage instance
- &rarr; Service Credentials
- &rarr; New credentials (Leave default role: Writer, no special options)
- &rarr; Copy to clipboard

Save the copied JSON value to a file, for example: `$HOME/cos_service_creds.json`

Or, using the IBM Cloud CLI:

```shell
ibmcloud resource service-keys
ibmcloud resource service-key <SERVICE_KEY_NAME> --output JSON|jq '.[0].credentials'>$HOME/service_creds.json
```

> [!NOTE]
> If `jq` is not installed, you can manually extract the credentials section from the JSON output.

The service credential file consists of the following structure:

```json
{
  "apikey": "<API_KEY>",
  "cos_hmac_keys": {
    "access_key_id": "<ACCESS_KEY>",
    "secret_access_key": "<SECRET>"
  },
  "endpoints": "https://control.cloud-object-storage.cloud.ibm.com/v2/endpoints",
  "iam_apikey_description": "<DESCRIPTION>",
  "iam_apikey_name": "<NAME>",
  "iam_role_crn": "crn:v1:bluemix:public:iam::::serviceRole:Writer",
  "iam_serviceid_crn": "crn:v1:bluemix:public:iam-identity::a/xxxxxxx.....",
  "resource_instance_id": "crn:v1:bluemix:public:cloud-object-storage:global:a/xxxxxxx....."
}
```

The field mappings are as follows:

- `resource_instance_id` &rarr; option `crn`
- `apikey` &rarr; option `apikey`

> [!NOTE]
> Endpoints for regions can be found by querying the `endpoints` URL in the JSON file or from the IBM Cloud Console.

The required options for this method are:

| Option                | Description                                    |
|-----------------------|------------------------------------------------|
| `bucket`              | Bucket name                                    |
| `region`              | Bucket region<br/>for example, `eu-de`               |
| `service_credentials` | JSON information saved from IBM Cloud console. |

Example: Create a Default Configuration

```shell
ascli config preset set <COS_PRESET_NAME> @: bucket=mybucket service_credentials=@val:@json:@file:~/service_creds.json region=us-south
ascli config preset set default cos <COS_PRESET_NAME>
```

### Operations, transfers

After creating a default configuration using one of the previous methods (otherwise, specify the access options directly on the command line), you can perform a subset of `node` plugin operations, which correspond to the Node API.

```shell
ascli cos node info
ascli cos node upload 'faux:///sample1G?1g'
```

> [!NOTE]
> The file `sample1G` is a dummy file of size 1 GiB, generated using the `faux` PVCL scheme (see previous section and `man ascp`).
> To upload a real file, replace the `faux:///...` URI with the actual file path.

### Operations, objects

The objects of a bucket are managed with the S3 API of the storage, with the same options as above (the token of the API key is sent as bearer).
Commands `ls` (alias `browse`), `show`, `cat`, `mkfile`, `mkdir`, `rename` and `delete` have the names and the arguments of the commands of a node.
A key is given without leading `/` (it is ignored if present); a folder is a prefix that ends with `/`.
`bucket list` does not need option `bucket`.

```shell
ascli cos bucket list
ascli cos ls /
ascli cos ls <PREFIX>/ --query.recursive=yes --query.max=100
ascli cos show <KEY>
ascli cos cat <KEY>
ascli cos mkdir <PREFIX>
ascli cos mkfile <PREFIX>/hello.txt 'hello world'
ascli cos rename <PREFIX>/hello.txt <PREFIX>/renamed.txt
ascli cos delete <PREFIX>/renamed.txt
ascli cos delete <PREFIX>/ --recursive=yes
```

> [!NOTE]
> A prefix (key ending with `/`) is deleted only if it is empty, unless option `recursive` is set: all the objects under it are then deleted, 1000 per request.
> `rename` copies the object then deletes the source: it is not atomic, and a copy is limited to 5 GB.
> To upload or download files, use the transfer commands above.

### Tested commands for `cos`

> [!NOTE]
> Add `ascli cos` in front of the following commands:

```shell
bucket list
cat ascli_test_cos/hello.txt
delete ascli_test_cos/ --recursive=yes
delete ascli_test_cos/renamed.txt
ls /
ls ascli_test_cos/
mkdir ascli_test_cos
mkfile ascli_test_cos/hello.txt 'hello world'
node download test_file.bin --to-folder=.
node info --bucket=my_bucket --endpoint=my_endpoint --apikey=<API_KEY> --crn=<RESOURCE_INSTANCE_ID>
node info --bucket=my_bucket --region=my_region --service-credentials=@json:@file:<COS_SVC_CRED_FILE>
node info --log-level=trace2
node upload test_file.bin
rename ascli_test_cos/hello.txt ascli_test_cos/renamed.txt
show ascli_test_cos/hello.txt
```

## Plugin: `httpgw`: HTTP Gateway

The IBM Aspera HTTP Gateway receives and sends files over HTTPS on the client side, and uses FASP with the transfer server.
It is used when the client cannot use FASP: `ascp` cannot be installed, or the network blocks its ports.

This plugin only checks a gateway.
To **transfer files** through a gateway, use the command of the application (AoC, Faspex 5, Shares, Node...) with the transfer agent `httpgw`: see [Agent: HTTP Gateway](#agent-http-gateway).

### HTTP Gateway: Check a gateway

No authentication is needed, only the URL.
The scheme (`https`) and the path (`/aspera/http-gwy`) are added if they are missing:

```shell
ascli httpgw health --url=https://gateway.example.com
ascli httpgw info --url=https://gateway.example.com
```

- `health` reads the information of the gateway, and displays status `ok` or `critical` with the error: address, certificate, or not a gateway.
  See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.
- `info` displays this information, for example the `version`.

`health` does not check that the gateway can reach the transfer server: only a transfer shows it.

To save the URL, use the [wizard](#wizard):

```shell
ascli config wizard @: url=https://gateway.example.com plugin=httpgw
```

> [!NOTE]
> This URL is used only by the commands of the plugin `httpgw`.
> The transfer agent uses the URL of option `transfer` (`--transfer.url`), or, with AoC and Faspex 5, the URL of the gateway configured in the application.

### HTTP Gateway: Transfer files

For example, upload a file to Shares, then download it, through a gateway:

```shell
ascli shares files upload --to-folder=/share1 file1.pdf --transfer=httpgw --transfer.url=https://gateway.example.com
ascli shares files download --to-folder=. /share1/file1.pdf --transfer=httpgw --transfer.url=https://gateway.example.com
```

Limits of transfers through a gateway:

- The application shall authorize the transfer with a token: transfers of plugin `server`, with an SSH user, are not possible.
- Several files, or a folder, are downloaded in one `.zip` file (parameters `zip_required` and `download_name` of the [agent](#agent-http-gateway)).
- The status of an [asynchronous transfer](#asynchronous-transfer-mode) is known only while the process of `ascli` runs, for example the MCP server.

### Tested commands for `httpgw`

> [!NOTE]
> Add `ascli httpgw` in front of the following commands:

```shell
health
info
```

## Plugin: `transferd`: Transfer Daemon

Plugin `transferd` installs the IBM Aspera Transfer Daemon (`transferd`, which includes `ascp`) and runs it as a system service.
See [Installing `ascp` through `transferd`](#installing-ascp-through-transferd) and [Transfer Daemon as a system service](#transfer-daemon-as-a-system-service).

### Download the complete SDK

Command `install` extracts only the files that `ascli` needs to execute transfers, in a single folder.
To develop an application with the Transfer Daemon, command `download` extracts the complete SDK with its folders: `api` (`transferd.proto` and stub code), `etc` (sample configuration), `bin`, `lib` and `sbin` (executables):

```bash
ascli transferd download --to-folder=<PATH>
```

- The folder of option `to_folder` (default: the current folder) must be new or empty, else the command gives an error.
- The version is an optional argument, as for `install`: a version of `transferd list`, or `LATEST`.
  By default, it is the version tested with this release of `ascli`.
- Option `sdk.url` gives the archive to use, as for `install`, e.g. a local file.
- The SDK used by `ascli` (option `sdk.folder`) is not changed.

### Client commands

The plugin also has client commands for a running daemon (for example one installed with `transferd service install`):

| Command                         | Action                                                              |
|---------------------------------|---------------------------------------------------------------------|
| `info`                          | Version of the API and information on the instance of the daemon.   |
| `transfers show <transfer_id>`  | Status of a transfer: the daemon keeps it for some time after its end. |
| `transfers cancel <transfer_id>`| Stop a transfer.                                                    |

They use the options `url` (mandatory, endpoint of the daemon, e.g. `127.0.0.1:55002`), `api_key` (if the daemon enables `authentication`) and `ca_file` (if the daemon enables `tls`).
If a key is not given, it is taken from the same key of the option `--transfer`, when its agent is `transferd` (e.g. a preset used for transfers).
The options of the plugin have priority.
At [security levels](#security-level) `medium` and `high`, `ca_file` is read from the configuration only (a preset): it tells which daemon is trusted.
The daemon has no call to list the transfers.
These commands require the gem `grpc`: it is loaded only when one of them runs, so that the other commands do not need it.
If it is missing: `gem install grpc`.

```bash
ascli transferd info --url=127.0.0.1:55002 --api-key=@vault:transferd.api_key
```

Command `stop` stops a daemon that a transfer left running (parameter `stop` set to `false`, see [Agent: Transfer Daemon](#agent-transfer-daemon)), and deletes its files.
It finds the daemon by its endpoint, as the client commands: option `url`, else key `url` of option `--transfer`.
It does not need the gem `grpc`, nor the API key.
A daemon started otherwise (e.g. with `transferd service install`, or by another application) is not stopped: this command gives an error.

```bash
ascli transferd stop --url=127.0.0.1:55002
```

> [!NOTE]
> Commands `config transferd ...` and `config ascp install` are deprecated aliases of `transferd ...` and `transferd install`.

### Tested commands for `transferd`

> [!NOTE]
> Add `ascli transferd` in front of the following commands:

```shell
download --to-folder=sdk_complete
install
install --sdk.folder=sdk_test_dir
install 1.1.3
list
service configure --dry-run=yes @json:'{"service":{"user":"aspweb"},"config":{"port":55002}}'
service spec
```

## Plugin: `faspio`: Faspio Gateway

IBM Aspera faspio Gateway is a high-performance proxy that bridges traditional TCP/UDP applications with the Aspera FASP protocol, enabling secure, ultra-fast transfers over any network, even with high latency or packet loss.
It integrates seamlessly into existing workflows and supports use cases such as server-to-server transfers, database replication, and messaging systems.
Using `ascli`, you can remotely create and manage bridges on faspio Gateway, simplifying configuration and automation.

A **bridge** listens on a local address and port, and forwards the data to another host and port, usually another faspio Gateway.
For example, an application connects with TCP to the gateway near it, which sends the data with FASP to the gateway near the server, which connects with TCP to the server: there is one bridge on each gateway.

### Faspio Gateway: Connection

The REST API shall be enabled on the gateway, in section `[admin]` of its configuration file `gateway.toml`: `rest_api_enabled = true`.
Parameter `rest_api_auth` of the same section gives the authentication, and so the value of option `auth`, which is mandatory:

| `rest_api_auth` | `auth`  | Other options |
|-----------------|---------|---------------|
| `none`          | `none`  | None (development only) |
| `basic`         | `basic` | `username`, `password` |
| `oauth2`        | `jwt`   | `client_id`, `private_key`, and `passphrase` if the key is protected |

The [wizard](#wizard) checks that the URL is a faspio Gateway, asks for these values, and creates an [Option Preset](#option-preset) used by default for the plugin.
Give the scheme and port of the REST API, for example:

```shell
ascli config wizard @: url=http://127.0.0.1:8080 plugin=faspio
```

Without the wizard:

```shell
ascli config preset set <FASPIO_PRESET> @: url=https://faspio.example.com:8080 auth=basic username=<USERNAME> password=<PASSWORD>
ascli config preset set default faspio <FASPIO_PRESET>
```

With `auth=jwt`, `ascli` signs a request with the private key, and the gateway gives a token:

- [Generate a private key](#private-key), and place its public key on the gateway: `jwt_verification_key` in section `[admin.oauth2]` of `gateway.toml`.
- The gateway signs its tokens with another private key: `jwt_signing_key` in the same section, where `jwt_grant_enabled` shall be `true`.
- Set `client_id` to the same value in `gateway.toml` and in `ascli`.

```shell
ascli config preset set <FASPIO_PRESET> @: url=https://faspio.example.com:8080 auth=jwt client_id=<CLIENT_ID> private_key=@file:.../path/to/key.pem
```

### Faspio Gateway: Manage bridges

```shell
ascli faspio bridges list
ascli faspio bridges show %name:db
```

A bridge is identified by its `id` or its name (`%name:<NAME>`).
Prefer the name in scripts, and give a different name to each bridge: the gateway chooses the `id`, and it can change when the gateway restarts.
Field `source` is `static` for a bridge of `gateway.toml`, and `dynamic` for a bridge created with the API.

For example, forward the connections to local TCP port `3000` with FASP to the gateway `gw2.example.com`:

```shell
ascli faspio bridges create @json:'{"name":"db","local":{"protocol":"tcp","bind_address":"127.0.0.1","port":"3000","tls_enabled":false},"forward":{"protocol":"fasp","host":["gw2.example.com"],"port":"3994","tls_enabled":false}}'
```

- `local`: where the gateway listens. With `bind_address` `127.0.0.1`, only applications on the same system can connect, `0.0.0.0` listens on all interfaces.
- `forward`: where the gateway connects. If `host` has several addresses, the next ones are used when the first one cannot be reached.
- `port`: a text, with one port (`"3000"`) or a range (`"3000-3003"`).
- `tls_enabled` protects the connection with TLS. For `local`, the certificate is configured in `gateway.toml`.

All these fields are required. `faspio bridges create help` displays the description of each field.

The bridge starts at once, and still exists after a restart of the gateway.
To stop and delete it:

```shell
ascli faspio bridges delete %name:db
```

### Faspio Gateway: Monitor

```shell
ascli faspio health
ascli faspio metrics
```

- `health` displays `ok` if the gateway answers. The gateway does not check the credentials for this request: to check them, use `bridges list`.
  See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.
- `metrics` displays the metrics of the bridges in Prometheus format, if `prometheus_enabled = true` in `gateway.toml`.

### Faspio Gateway: Limits

- A bridge cannot be modified: delete it, then create it again.
- A static bridge can be listed and shown, but not deleted: change `gateway.toml` on the gateway.
- Other settings of `gateway.toml` (authentication, certificates, metrics) cannot be read or changed with the API.

### Tested commands for `faspio`

> [!NOTE]
> Add `ascli faspio` in front of the following commands:

```shell
bridges create @json:'{"name":"test1","local":{"protocol":"tcp","tls_enabled":false,"port":"3000","bind_address":"127.0.0.1"},"forward":{"protocol":"fasp","tls_enabled":false,"port":"3994","bind_address":"127.0.0.1","host":["10.0.0.1"]}}'
bridges delete --bulk=yes @json:<FASPIO_BCLEAN_LIST>
bridges list
bridges show 1
health
```

## Plugin: `alee`: Aspera License Entitlement Engine

Retrieve information on subscription.

### Tested commands for `alee`

> [!NOTE]
> Add `ascli alee` in front of the following commands:

```shell
entitlement
health
```

## Plugin: `preview`: Preview generator for AoC

The `preview` plugin is responsible for generating thumbnails (Office documents, images, videos) and video previews on storage, primarily for use within the Aspera on Cloud (AoC) application.
This plugin leverages the **Node API** of Aspera HSTS and requires:

- An Access Key
- The associated **storage root**

### Key Features and Options

You can configure several aspects of the preview generation process:

- File Detection Methods

  Define how new files requiring previews are identified.

- Video Preview Generation Methods
  
  Choose the approach for creating video previews (for example, transcoding options).

- Video Handling Parameters
  
  Fine-tune video processing, such as resolution, bitrate, and format.

Using `ascli` is an alternative to <https://github.com/IBM/aspera-on-cloud-file-previews>.

### Aspera Server configuration

Specify the previews folder as shown in:

<https://ibmaspera.com/help/admin/organization/installing_the_preview_maker>

By default, the `preview` plugin expects previews to be generated in a folder named `previews` located in the storage root.
On the transfer server execute:

```shell
PATH=/opt/aspera/bin:$PATH

asconfigurator -x "server;preview_dir,previews"
asnodeadmin --reload
```

> [!NOTE]
> The configuration `preview_dir` is **relative** to the storage root: no leading or trailing `/` is needed.
> Set the value to `previews`.

If another folder is configured on the HSTS, then specify it to `ascli` using the option `previews_folder`.

The HSTS Node API limits any preview file to a parameter: `max_request_file_create_size_kb` (1 KB is 1024 Bytes).
This size is internally capped to `1<<24` Bytes (16777216), that is, 16384 KB, that is, 16 MB.

To change this parameter in `aspera.conf`, use `asconfigurator`.
To display the value, use `asuserdata`:

```shell
asuserdata -a | grep max_request_file_create_size_kb
```

```text
  max_request_file_create_size_kb: "1024"
```

```shell
asconfigurator -x "server; max_request_file_create_size_kb,16384"
```

If you use a value different from `16777216`, then specify it using option `max_size`.

> [!NOTE]
> The HSTS parameter (`max_request_file_create_size_kb`) is in **kilo Bytes** while the generator parameter is in **Bytes** (factor of 1024).

### External tools: Linux

`ascli` requires the following external tools available in the `PATH`:

- **ImageMagick** v7+: `magick` (for tools: `convert` and `composite`)
- **OptiPNG** : `optipng`
- **FFmpeg** : `ffmpeg` `ffprobe`
- **LibreOffice** : `unoconv`
- **Poppler** : `pdftoppm` (recommended: PDF and office documents, see [PDF: `pdftoppm`](#pdf-pdftoppm))
- **librsvg** : `rsvg-convert`, **Ghostscript** : `gs`, and on Linux **bubblewrap** : `bwrap` (optional: SVG, PostScript and EPS, see [Sandbox: SVG, PostScript, EPS](#sandbox-svg-postscript-eps))

Installation is shown here for Red Hat/Rocky Linux.

Other OSes should work as well, but are not tested.

To check if all tools are found properly, execute:

```shell
ascli preview check
```

#### Image: ImageMagick and `optipng`

```shell
dnf install -y ImageMagick optipng
```

You may also install `ghostscript` which adds fonts to ImageMagick.
Prefer ImageMagick version >=7.
More info on ImageMagick at <https://imagemagick.org/>
Available fonts, used to generate PNG for text, can be listed with:

```shell
magick identify -list font
```

The font of option `thumb_text_font` is checked when the command starts: if it is missing, the command fails.
Set another font of the list, or skip the previews of texts: `--skip.types=@list:,plaintext`.

If your OS has only ImageMagick v6, then you can create a script called `magick` and add it to your `PATH`:

```shell
#!/bin/bash
exec "$@"
```

Make it executable:

```shell
chmod a+x /usr/local/bin/magick
```

#### Video: FFmpeg

The installation of `ffmpeg` depends on the distribution of Linux.
On Rocky Linux, you can install `ffmpeg` with:

```shell
dnf install ffmpeg-free
```

Or check which package provides it with:

```shell
dnf provides ffmpeg
```

Another method is to download and install the latest released version of `ffmpeg` with static libraries from [https://johnvansickle.com/ffmpeg/](https://johnvansickle.com/ffmpeg/)

```shell
curl -s https://johnvansickle.com/ffmpeg/releases/ffmpeg-release-amd64-static.tar.xz|(mkdir -p /opt && cd /opt && rm -f ffmpeg /usr/bin/{ffmpeg,ffprobe} && rm -fr ffmpeg-*-amd64-static && tar xJvf - && ln -s ffmpeg-* ffmpeg && ln -s /opt/ffmpeg/{ffmpeg,ffprobe} /usr/bin)
```

To uninstall above manual installation:

```shell
rm -rf /opt/ffmpeg* /usr/bin/{ffmpeg,ffprobe}
```

#### PDF: `pdftoppm`

`pdftoppm` of poppler converts the first page of PDF files, and of office documents (converted to PDF by LibreOffice): it reads only PDF.
Without it, ImageMagick converts PDF with Ghostscript (package `ghostscript`), which also runs PostScript programs, and a warning is logged.

```shell
dnf install -y poppler-utils
```

#### Sandbox: SVG, PostScript, EPS

SVG and PostScript files are like programs: they can read other files, and PostScript is a programming language.
They are converted only by a program isolated by the operating system, in a sandbox:

| Operating system | Sandbox                                                          |
|------------------|------------------------------------------------------------------|
| Linux            | `bwrap` (bubblewrap)                                             |
| macOS            | `sandbox-exec` (part of macOS)                                   |
| Windows, AIX     | None: these files get the error image, as an image that cannot be converted |

`rsvg-convert` (librsvg) converts SVG, and `gs` (Ghostscript) converts PostScript and EPS:

```shell
dnf install -y bubblewrap librsvg2-tools ghostscript
```

With `apt`: packages `bubblewrap`, `librsvg2-bin` and `ghostscript`.
On macOS, with Homebrew: `librsvg` and `ghostscript`.

The programs, and `bash` for the check of the sandbox, must be in `PATH`, and installed in the folders of the system packages (`/usr/bin`, `/usr/local/bin`), of Homebrew or of MacPorts: a program in another folder is not used.

At its first use, `ascli` checks that the sandbox works: a program in it can use its folder, but cannot read nor write another file, nor connect to the network.
If it does not work, the log tells why, and these files get the error image: they are never converted without sandbox, and there is no option for that.
`preview check` does this check too, and tells which programs are missing.

> [!NOTE]
> `bwrap` needs the user namespaces of Linux, that some systems do not allow to users other than `root` (e.g. `user.max_user_namespaces`, or Ubuntu 24.04, see below), nor do containers with their default settings.

It works with the default settings of Rocky Linux 9 (with SELinux) and Ubuntu 26.04.
On Ubuntu 24.04, AppArmor refuses it (`bwrap: loopback: Failed RTM_NEWADDR: Operation not permitted`): enable the profile that Ubuntu provides for `bwrap`:

```shell
sudo apt-get install -y apparmor-profiles
sudo cp /usr/share/apparmor/extra-profiles/bwrap-userns-restrict /etc/apparmor.d/
sudo apparmor_parser -r /etc/apparmor.d/bwrap-userns-restrict
```

To skip these files, and all other images: `--skip.types=image`.

#### Office: `unoconv` and LibreOffice

To skip office document preview generation, use option: `--skip.types=office`

The generation of previews is based on LibreOffice's `unoconv`.

- RHEL 8/Rocky Linux 8+

```shell
dnf install unoconv
```

- Amazon Linux

```shell
amazon-linux-extras enable libreoffice
yum clean metadata
yum install libreoffice-core libreoffice-calc libreoffice-opensymbol-fonts libreoffice-ure libreoffice-writer libreoffice-pyuno libreoffice-impress
wget https://raw.githubusercontent.com/unoconv/unoconv/master/unoconv
mv unoconv /usr/bin
chmod a+x /usr/bin/unoconv
```

### Configuration

The preview generator should be executed as a non-root user.
When using object storage, any user can be used, but when using local storage it is usually better to use the user `xfer`, as uploaded files are under this identity: this ensures proper access rights.
The following procedure uses `xfer` as the running user.

Like any `ascli` commands, options can be passed on command line or using a configuration [Option Preset](#option-preset).
The configuration file must be created by the same user that runs the generator, so that it is used at runtime.

The `xfer` user has a special protected shell: `aspshell`, so to update the configuration and when changing identity, specify an alternate shell.
For example:

```shell
su -s /bin/bash - xfer

ascli config preset set <PREVIEW_PRESET_NAME> @: url=https://localhost:9092 username=<ACCESS_KEY> password=<SECRET> skip.types=office lock.port=12346

ascli config preset set default preview <PREVIEW_PRESET_NAME>
```

This example assumes that Office file generation is disabled. Remove `--skip.types=office` if needed.
`lock.port` prevents concurrent execution of generation when using a scheduler.

One can check if the access key is well configured using:

```shell
ascli -P<PREVIEW_PRESET_NAME> node browse /
```

This shall list the contents of the storage root of the access key.

### Options for generated files

When generating preview files, the following options can be modified on command line (or in a preset):

| Field | Type | Description |
| ------------------- | ------------ | -------------------------------------------------------------------------------- |
| `blend_fps` | `Integer` | MP4 video preview (`blend`): frames per second.<br/>Default: `15`. |
| `blend_keyframes` | `Integer` | MP4 video preview (`blend`): number of key frames.<br/>Default: `30`. |
| `blend_pauseframes` | `Integer` | MP4 video preview (`blend`): number of pause frames (repetitions of each key frame).<br/>Default: `3`. |
| `blend_transframes` | `Integer` | MP4 video preview (`blend`): number of transition frames between key frames.<br/>Default: `5`. |
| `clips_count` | `Integer` | MP4 video preview (`clips`): number of clips.<br/>Default: `5`. |
| `clips_length` | `Integer` | Video: length (in seconds) of each clip of MP4 video preview (`clips`), and of `animated` PNG thumbnail.<br/>Default: `5`. |
| `max_size` | `Integer` | Maximum size (in bytes) of a preview file: a warning is logged if exceeded.<br/>Default: `16777216`. |
| `office_conversion` | `Enum[String]` | PNG thumbnail of office document: conversion tool.<br/>Allowed values: `soffice`, `unoconv`.<br/>Default: `soffice`. |
| `reencode_ffmpeg` | `Hash` | MP4 video preview (`reencode`): `ffmpeg` options replacing the default ones.<br/>Default: `{}`. |
| `reencode_ffmpeg.in` | `Array` | Input options. |
| `reencode_ffmpeg.out` | `Array` | Output options. |
| `thumb_img_size` | `Integer` | PNG thumbnail of image, PDF, office document or text: size (in pixels).<br/>Default: `800`. |
| `thumb_text_font` | `String` | PNG thumbnail of text: font name, as listed by `magick identify -list font`.<br/>Default: `Courier`. |
| `thumb_vid_fraction` | `Number` | PNG thumbnail of video (`fixed`): position of the snapshot, as a fraction of the video duration.<br/>Default: `0.1`. |
| `thumb_vid_scale` | `String` | PNG thumbnail of video: frame size, as `ffmpeg` scale filter argument.<br/>Default: `-1:min(ih,100)`. |
| `tool_timeout` | `Integer` | Maximum time (in seconds) of each execution of an external tool, e.g. `ffmpeg` or `soffice`. Then it is stopped, with the processes that it started, and the file gets the error image.<br/>Default: `600`. |
| `video_codec` | `String` | MP4 video preview (`reencode`): `ffmpeg` video codec, e.g. `libx264`, `h264_videotoolbox`, `h264_nvenc`. Default: first available H.264 encoder. |
| `video_conversion` | `Enum[String]` | MP4 video preview: generation method. `reencode`: re-encode the beginning of the video, `blend`: key frames with transitions, `clips`: concatenation of short clips.<br/>Allowed values: `reencode`, `blend`, `clips`.<br/>Default: `reencode`. |
| `video_png_conv` | `Enum[String]` | PNG thumbnail of video: generation method. `fixed`: single frame, `animated`: animated PNG.<br/>Allowed values: `fixed`, `animated`.<br/>Default: `fixed`. |
| `video_scale` | `String` | MP4 video preview: frame size, as `ffmpeg` scale filter argument.<br/>Default: `min(iw,360):-2`. |
| `video_start_sec` | `Integer` | Video: start offset (in seconds) of MP4 video preview and of `animated` PNG thumbnail.<br/>Default: `10`. |

For video preview with method `reencode`, the whole set of `ffmpeg` options can be overridden with option `reencode_ffmpeg`: it is a `Hash` with two keys: `in` and `out`, each is an `Array` with the native options to `ffmpeg`.
As these options can read and write any local file, `reencode_ffmpeg` is available at security level `low` only.

### Execution

`ascli` intentionally supports only a **one shot** mode (no infinite loop) in order to avoid having a hanging process or using too many resources (calling REST API too quickly during the scan or event method).
It needs to be run on a regular basis to create or update preview files.
For that use your best reliable scheduler, see [Scheduler](#scheduler).

Typically, for **Access key** access, the system/transfer user is `xfer`.
To be consistent and generate the appropriate access rights, run the generation process as user `xfer`.

To run a one-shot test using the configuration previously created:

```shell
su -s /bin/bash - xfer
```

Or:

```shell
sudo -u xfer /bin/bash
```

Then:

```shell
ascli preview scan --overwrite=always
```

When the preview generator is first executed, it creates a file `.aspera_access_key` in the previews folder, which contains the access key used.
On subsequent runs, it reads this file and checks that previews are generated for the same access key, else it fails.
This is to prevent clash of different access keys using the same root.

### Configuration for Execution in scheduler

Details are provided in section [Scheduler](#scheduler).

Shorter commands can be specified if a configuration preset was created as shown previously.

For example, the timeout value can be differentiated depending on the command: event versus scan:

```shell
case "$*" in *trev*) tmout=10m ;; *) tmout=30m ;; esac
```

### Candidate detection for creation or update (or deletion)

`ascli` generates preview files using those commands:

- `trevents` : only recently uploaded files will be tested (transfer events)
- `events` : only recently created or modified files will be tested (file events)
- `scan [path]` : generate previews for a file or recursively scan a folder. The default path is the access key&apos;s **storage root**. A file or folder can also be selected with `%id:<file_id>`.
- `test` : test using a local file

`scan`, `events` and `trevents` do not stop on a file that fails: the error is logged (level `error`), and the result of the command gives the number of previews generated, of previews replaced with the error image (the file cannot be converted), and of files that failed (no preview), for example `scan finished (previews generated: 12, files failed: 1)`.

At [security level](#security-level) `medium`, files are read and written on the local storage in `allowed_paths` and `writable_paths`.
With the access by the Node API, nothing is to be declared: files are downloaded in a temporary folder of the command.

Use `--filter` with `scan`, `events`, or `trevents` to select files by name. It accepts a glob string, a regular expression using `@re:`, or a Proc using `@ruby:`. For example:

```shell
ascli preview scan /videos --filter='*.mp4'
ascli preview scan %id:<file_id>
ascli preview scan /videos --filter='@ruby:->(f){f["name"].end_with?(".mp4")}'
```

Once candidates are selected, a preview is always generated if it does not already exist; if a preview already exists, generation depends on the value of option `overwrite`:

- `always` : preview is always generated, even if it already exists and is newer than original
- `never` : preview is generated only if it does not exist already
- `mtime` : preview is generated only if the original file is newer than the existing

The previews of deleted files are deleted:

- by `events`, with the event of the deletion of the file.
- by `scan` of the storage root (the default path): the previews of the files that no longer exist, e.g. deleted while `events` was not used.
  The preview of a file that the scan did not find (e.g. in a folder of `skip.folders`) is kept if the file exists.
  The scan of a folder or of a file does not delete previews.

`trevents` does not delete previews.

If the `scan` or `events` detection method is used, then `skip.folders` can be used to skip some folders.
It expects a list of paths relative to the storage root (docroot), starting with a slash, for example:

```shell
ascli preview scan --skip.folders=/not_here
```

The option `folder_reset_cache` forces the node service to refresh folder contents using various methods.

See the following section for details.

### Preview File types

Two types of preview can be generated:

- `png`: thumbnail
- `mp4`: video preview (only for video)

Use `skip.formats` to skip generation of formats, e.g. `--skip.formats=mp4`.

### Supported input Files types

The preview generator supports rendering of those file categories:

- `image`
- `pdf`
- `plaintext`
- `office`
- `video`

To avoid generation for some categories, specify a list using `skip.types`, for example, `--skip.types=office` or `--skip.types=@list:,office,video`.

Option `skip` groups these keys (use `--skip=help` to display its schema): options `skip_folders`, `skip_format` and `skip_types` are deprecated.

Each category has a specific rendering method to produce the PNG thumbnail.

The mp4 video preview file is only for category `video`.

By default, the Mime type used for conversion is the one returned by the Node API, based on file name extension.

It is also possible to detect the MIME type using option `detect_mime`.
To use it, set option `detect_mime` to `yes`: `--detect-mime=yes`.

In this case the `preview` command will first analyze the file content using gem `marcel`, and if no match, will try by extension.

### Restrictions on the files of the storage

The files of the storage come from anybody who can upload, and their previews can be read by the users of the storage.
So, at any security level, the tools do not choose by themselves how to read a file, and read no other local file:

- **Image**: the format is found in the content of the file, not in its name (except for [a few formats](#images-of-the-preview-server)), and given to ImageMagick.
  The formats are the same as for the images of the preview server: see [this list](#images-of-the-preview-server).
  ImageMagick reads the file through a link with a fixed name: `*`, `?`, `[...]` and `%d` in a name are not expanded.
  Other images get the error image. Fonts, and other formats that ImageMagick converts with external programs, are not previewed.
- **SVG** (also compressed: `.svgz`), **PostScript** and **EPS** (first page): converted to PNG in a sandbox, else they get the error image, see [Sandbox: SVG, PostScript, EPS](#sandbox-svg-postscript-eps).
  The program that reads the file:
  - has no network, starts no other program, does not see the other processes, and has none of the environment variables of `ascli`
  - reads only a copy of the file, in a temporary folder, and the libraries, fonts and data of the installed programs: not the storage, nor home folders, nor the configuration
  - writes only in this temporary folder
  - is stopped after 60 seconds, and cannot write a file of more than 256 MiB; on Linux, it has at most 2 GiB of memory

  Images and other files that a SVG refers to are not displayed.
  The file has at most 128 MiB, also once decompressed. The PNG is not trusted: it is checked (120 million pixels at most), then converted by ImageMagick as other images.
- **Text**: the first 100 lines (at most 64 KiB) are written to a file that ImageMagick reads as text: they are rendered as they are (invalid UTF-8 is replaced with `?`).
- **PDF**, and office documents converted to PDF: the file starts with `%PDF-`, and is converted with `pdftoppm` (see [PDF: `pdftoppm`](#pdf-pdftoppm)), else with ImageMagick and Ghostscript.
- **ImageMagick** runs with a security policy given by `ascli`: only the formats of the conversion, no external program (except Ghostscript for PDF without `pdftoppm`), no network access, no file name read in a file.
  The policies of the system and of the user (`policy.xml`, also in the folders of environment variable `MAGICK_CONFIGURE_PATH`) also apply, after this one: they can refuse more formats, but do not allow there the formats or programs that this policy refuses.
  `ascli` checks once that ImageMagick applies its policy: if not (for example on Windows, or when a policy of the system allows all formats), images, text, and PDF without `pdftoppm`, get the error image, and the log tells why.
- **Video**: `ffmpeg` and `ffprobe` read only the local file, in a format of video or audio container found in its content (MP4, QuickTime, Matroska, WebM, AVI, MPEG-TS, MPEG-PS, ASF, MXF, Ogg, FLV, DV, GXF, raw streams...): not a list of files (`concat`, HLS, DASH) nor a sequence of images, which open other files.
- **Office documents** are converted by LibreOffice with the settings of the user that runs `ascli`: keep macros disabled (the default).
- **Time**: a tool that is not finished after 600 seconds is stopped, with the processes that it started (on Windows: only the tool), and the file gets the error image.
  Option `tool_timeout` (in seconds) changes this maximum, for example if `reencode_ffmpeg` converts whole videos.
  It applies to each execution of a tool: some previews need several.
  It is available at security level `low` only, or in the configuration.

### Generation: Read source files and write preview

Thumbnails and video previews are generated using standard open source tools and stored together in the storage root under the folder specified by option `previews_folder`.
Those tools require that original files are accessible in the local file system and also write generated files on the local file system.
Nevertheless, `ascli` may or may not have direct file system access to the access key storage root.

`ascli` provides 2 ways to read and write files with the option: `root_url`:

- Using direct access to the local file system.
- Using Aspera to transfer files between the storage and the `ascli` server.

| `root_url`    | Description |
|---------------|-------------------------------------------------------------------------------|
| `<empty>`     | (Default) If the access key storage type is `local`, then the storage root is used as the main folder.<br/>This assumes that `ascli` runs on the same system as HSTS, or has access through a common "mount".<br/>Else, remote access is assumed. |
| `aspera:`     | Source files are **downloaded** to a temporary directory, and preview files are **uploaded** to the storage.<br/>Two transfers are performed using Aspera: one download transfer for source files, one upload transfer for preview files. |
| `file:///<path>` | Files are accessed from the specified path locally, see [URL of a Local File](#url-of-a-local-file). |

### Video player server

The mp4 previews above are short extracts, generated in advance.
The command `server` starts a web server that plays a whole video in a browser, also in formats that browsers do not support (for example MXF or ProRes), without preparation: `ffmpeg` transcodes it while it is watched.
It does not use the Node API, nor the other options of plugin `preview`.

It also converts images to WebP, so that a browser shows formats that it does not support, or large photos, without download of the original: see [Images](#images-of-the-preview-server).

It is intended to run close to the storage of HSTS, behind a web application that decides who can watch a video:

1. The application opens a session for a video, with the key of the server (`api_key`).
1. The server replies with the address of a playlist (HLS).
1. The application gives this address to its web page, and the browser plays it directly from the server: natively in Safari, or with a library such as `hls.js`.
1. The application closes the session, else it is closed after `idle_sec` seconds without request.

> [!NOTE]
> `ffmpeg` and `ffprobe` are required, with an H.264 encoder (see [Video: FFmpeg](#video-ffmpeg)).
> ImageMagick is required for images only (see [Image: ImageMagick and `optipng`](#image-imagemagick-and-optipng), `optipng` is not used): it is checked when the server starts, and the log tells if it is missing.

It takes an optional `Hash` argument with the following parameters:

| Field | Type | Description |
| ---------------- | ------- | -------------------------------------------------------------------------------- |
| `agent` | `Hash` | Parameters of the transfer agent `direct`, for sources of type `ascp`.<br/>Default: `{}`. |
| `allowed_origin` | `String` | Origin of the web page that plays the videos, if it is not served at the same origin as this server (header `Access-Control-Allow-Origin`).<br/>Example: `https://shares.example.com`. |
| `api_key` | `String` | Key that the application sends to open and close sessions, and to convert images (header `Authorization: Bearer`). Mandatory when `url` is not a loopback address. Generate it with `openssl rand -hex 32`: a weak key is refused (see `api_key_min_bits`).<br/>Example: `<API_KEY>`. |
| `api_key_min_bits` | `Integer` | Minimum estimated strength of `api_key`, in bits (log2 of the number of guesses to find it).<br/>Default: `80`. |
| `cert` | `String` | Path to the TLS certificate file. Accepted formats: PEM (`.pem`) or PKCS12 (`.p12` / `.pfx`).<br/>Example: `/path/to/cert.pem`. |
| `chain` | `String` | Path to the PEM certificate chain file (appended as extra chain certificates).<br/>Example: `/path/to/chain.pem`. |
| `docroot` | `String` | Local folder of the videos and images, e.g. the storage of the transfer server, mounted read-only. Paths of sources of type `file` are relative to it, and confined in it. Without it, only sources of type `ascp` are accepted.<br/>Example: `/data/aspera`. |
| `idle_sec` | `Integer` | Time in seconds after which a session without request of the player is closed.<br/>Default: `300`. |
| `key` | `String` | Path to the PEM private key file, or the PKCS12 passphrase when `cert` is a `.p12`/`.pfx` file.<br/>Example: `/path/to/key.pem`. |
| `max_images` | `Integer` | Maximum number of images converted at the same time.<br/>Default: `2`. |
| `max_sessions` | `Integer` | Maximum number of videos played at the same time.<br/>Default: `4`. |
| `threads` | `Integer` | Number of threads of `ffmpeg` for each video, and of ImageMagick for each image.<br/>Default: `4`. |
| `url` | `String` | Address and port the server listens on. Use `https://` with `cert`/`key` for TLS.<br/>Default: `http://localhost:8080`. |

For details on `url` and HTTPS, see [Web service](#web-service).

Start the server, it runs until interrupted:

```shell
ascli preview server @json:'{"url":"http://localhost:8080","api_key":"<API_KEY>","docroot":"/data/aspera"}'
```

Then, open a session:

```shell
curl -H 'Authorization: Bearer <API_KEY>' -H 'Content-Type: application/json' -d '{"type":"file","path":"/folder/video.mxf"}' http://localhost:8080/sessions
```

Endpoints:

| Verb     | Path                      | Client      | Action                                                                                          |
|----------|---------------------------|-------------|-------------------------------------------------------------------------------------------------|
| `POST`   | `/sessions`               | Application | Open a video. Returns `id`, `playlist` (path on this server), and information on the video.     |
| `DELETE` | `/sessions/{id}`          | Application | Close the session.                                                                              |
| `POST`   | `/images`                 | Application | Convert an image. Returns the image in WebP, there is no session.                               |
| `GET`    | `/play/{id}/index.m3u8`   | Browser     | Playlist, and the files it refers to. No key: the random `id` gives the right to play the video. |
| `GET`    | `/health`                 | Monitoring  | Status of the server.                                                                           |

The file [`server_api.yaml`](https://github.com/IBM/aspera-cli/blob/main/lib/aspera/plugins/preview/schemas/server_api.yaml) describes this API in detail (OpenAPI 3.1): fields, headers, statuses, error codes and limits.

The body of `POST /sessions` and `POST /images` describes the source:

| Type   | Parameters | Access |
|--------|------------|--------|
| `file` | `path` | File in the folder `docroot`. Paths leading out of it, also through symbolic links, are rejected. |
| `ascp` | `path`, `size`, and the parameters `remote_host`, `remote_user`, `ssh_port`, `fasp_port` and `token` of a download transfer spec | Only the parts of the file that are needed are downloaded from HSTS, with one `ascp` session per video or image. `ascp` must be installed. |

In case of error, the body of the response gives one of these codes:

| HTTP | Code                   | Cause                                                  |
|------|------------------------|--------------------------------------------------------|
| 400  | `invalid_request`      | The body is not JSON.                                  |
| 400  | `invalid_source`       | The description of the source is not valid.            |
| 401  | `unauthorized`         | Missing or wrong key.                                  |
| 404  | `not_found`            | No such file, or no such session.                      |
| 422  | `format_not_supported` | Not a video or an image, or a format that is not supported. |
| 502  | `source_unavailable`   | The file cannot be read, for example token refused.    |
| 503  | `engine_busy`          | `max_sessions` videos are already played, or `max_images` images are being converted. |
| 504  | `source_too_slow`      | The video could not be opened, or the image converted, in about 25 seconds. |

Supported containers: MP4, MOV, MXF, MKV, WebM, AVI, MPEG-TS, MPEG-PS and ASF (WMV).
A recording without duration (for example a live recording in MKV, WebM or WMV) is refused with `format_not_supported`.

With a source of type `ascp`, a video opens in a few seconds, and so does a jump to another time, also for a video of several hours.
Exceptions, because the file does not have the index that gives the position of its parts:

| File                                                       | Long video, with `ascp`                    |
|------------------------------------------------------------|--------------------------------------------|
| Fragmented MP4 or MOV without index (`sidx` or `mfra`)     | May not open in time (`source_too_slow`)   |
| MXF with many partitions, without Random Index Pack        | May not open in time (`source_too_slow`)   |
| MKV or WebM without cues                                   | Opens, but a jump can take minutes or fail |
| MPEG-PS                                                    | Opens, a jump takes about 10 seconds       |

The video is transcoded to H.264 (720 lines at most) and AAC stereo.
Transcoding uses a lot of CPU: adapt `max_sessions` and `threads` to the number of cores.
The transcoded parts are kept in the temporary folder until the end of the session: about 1.4 GB per hour watched.

> [!WARNING]
> An application that has the key can play any video, and see any image, of `docroot`: it shall check the rights of its users.
> When the web page is served from another origin, set `allowed_origin`.

#### Images of the preview server

```shell
curl -H 'Authorization: Bearer <API_KEY>' -H 'Content-Type: application/json' -d '{"type":"file","path":"/folder/photo.tif"}' -o photo.webp http://localhost:8080/images
```

The image is reduced to fit in 2560 x 2560 pixels, never enlarged, and turned as its EXIF orientation tells.
Colors are converted to sRGB, transparency is kept, and metadata (EXIF, GPS position) are removed.
Of a file with several images, only the first one is converted; the layers of a PSD or XCF are merged.
Headers `X-Image-Width`, `X-Image-Height` and `X-Image-Codec` describe the original.

Not available on Windows: an error is returned, and the log of the server tells why.

Supported formats, when the installed ImageMagick reads them (`magick convert -list format`):

| Use                | Formats |
|--------------------|---------|
| Web, photo         | JPEG, PNG, GIF, BMP, WebP, HEIC, AVIF, JPEG 2000, TIFF, QOI |
| Edition            | PSD, XCF |
| Cinema, HDR        | DPX, Cineon, EXR, Radiance HDR |
| Medical, astronomy | DICOM, FITS |
| Other              | TGA, ICO, CUR, PCX, SGI, Sun Raster, DDS, PBM, PGM, PPM, PAM, PFM |
| Camera RAW         | DNG, CR2, CR3, NEF, ARW, PEF, ORF, RAF, RW2 (ImageMagick built with LibRaw) |

Other formats, such as SVG, PostScript and PDF, are always refused.

The images can come from anybody, so ImageMagick (version 6 or 7) runs with restrictions:

- The format is found in the content of the file, not chosen by ImageMagick. The extension is also needed for TGA, ICO, CUR and PCX, whose content has no signature, and for DNG, CR2, NEF, ARW and PEF, whose content is TIFF.
- A security policy, given by the server, allows only these formats, and no external program nor network access.
  The policy of the system (`policy.xml`) also applies, after this one: it can refuse more formats or lower the limits, but do not allow there the formats that this policy refuses.
- An image has at most 512 MiB and 120 million pixels, and is converted in about 25 seconds, transfer included.

A conversion uses up to 2 GiB of memory for the largest images (about 10 to 16 bytes per pixel): adapt `max_images` to the memory of the server.

### Tested commands for `preview`

> [!NOTE]
> Add `ascli preview` in front of the following commands:

```shell
check --skip.types=office
events --once-only=yes --skip.types=office --log-level=info
scan %id:1 --skip.types=office --log-level=info --root-url=aspera: --ts.target_rate_kbps=1000000
scan --skip.types=office --log-level=info --skip.folders=/special/folder
server @json:'{"url":"http://localhost:12349","api_key":"<PASSWORD>","api_key_min_bits":0,"docroot":"/data"}'
show /etc/hosts --base=test
show my_docx --base=test
show my_mpg --base=test --video-png-conv=animated
show my_mpg --base=test --video-png-conv=fixed
show my_pdf --base=test
show my_small_mp4 --base=test --video-png-conv=animated
show my_small_mp4 --base=test --video-png-conv=fixed
test art/mascot.svg --base=test
test my_dcm --base=test
test my_dcm --base=test --detect-mime=yes
test my_jpg_unk --base=test --detect-mime=yes
test my_mpg mp4 --base=test --video-conversion=clips
test my_mpg mp4 --base=test --video-conversion=reencode
test my_mxf mp4 --base=test --video-conversion=blend --query.text=true --query.double=true
trevents --once-only=yes --skip.types=office --log-level=info
```

## Plugin: `mcp`: Model Context Protocol server

The `mcp` plugin starts a [Model Context Protocol (MCP)](https://modelcontextprotocol.io/) server that exposes `ascli` to AI assistants, LLM-based tools and agent builders such as [Langflow](#langflow).
The server registers a single tool, `execute_ascli_command`, which executes any `ascli` command in-process and returns the result as text.

Use it when the AI cannot execute commands, when the AI must not hold the credentials, or to give AI clients access without giving out the credentials (see [Leveraging AI Assistance](#leveraging-ai-assistance)).
Otherwise, an AI that executes `ascli` in a shell has every feature, also for remote systems, and the server only adds restrictions.

> [!IMPORTANT]
> The `mcp` and `rack` gems are required, see section [Installing Optional Gems](#installing-optional-gems).

Install them with the following command:

```shell
gem install mcp rack
```

### Usage

```shell
ascli mcp server
ascli mcp server @: instructions="Use this server to manage Aspera transfers"
ascli mcp server @: transport=http
```

### `server` command options

The `server` command accepts an optional [Hash](#extended-value-syntax) argument with the following keys.
Keys of a transport are refused with the other transport.

#### General

| Key | Type | Default | Description |
|---|---|---|---|
| `transport`        | `string` | `stdio` | Transport to use: `stdio` or `http` |
| `description`      | `string` | - | Short description of the server shown in the AI client UI |
| `instructions`     | `string` | - | Longer hint shown to the AI client describing what the server does and how to use it |
| `protocol_version` | `string` | - | MCP protocol version to advertise, for example, `2024-11-05` |
| `validate_tool_call_arguments` | `boolean` | `true` | Whether to validate tool arguments against the input schema |
| `max_text_bytes`   | `integer` | `100000` | Maximum byte size of the JSON text content for list results. Items are appended whole until the limit is reached; the full list is always available in `structuredContent` |

#### `stdio` transport

| Key | Type | Default | Description |
|-----|-----|-----|-----|
| `max_line_bytes` | `integer` | 4194304 (4 MiB) | Maximum JSON frame size in bytes |

> [!NOTE]
> **`stdio` transport and server description** - The MCP protocol does not carry a `description` field in the `initialize` handshake.
> For `stdio` servers, AI clients (Claude Desktop, VS Code, Bob, and so on) cannot retrieve the description automatically.
> Add a `"description"` field directly in the client's `mcpServers` configuration to display it in the UI.

The standard input and output of the server carry only the messages of the protocol.
What a command prints is in its result, see [Result of a command](#result-of-a-command).

#### `http` transport (Streamable HTTP)

| Key | Type | Default | Description |
|-----|-----|-----|-----|
| `url` | `string` | `http://127.0.0.1:3000` | Address and port the server listens on, without path, for example, `http://0.0.0.0:3000`. Use `https://` for TLS. |
| `cert` | `string` | - | With `https://`: path to the TLS certificate file, PEM or PKCS12 (`.p12`, `.pfx`). Without `cert` and `key`, a self-signed certificate is generated. |
| `key` | `string` | - | With `https://`: path to the PEM private key file, or the PKCS12 passphrase. |
| `chain` | `string` | - | With `https://`: path to the PEM certificate chain file. |
| `public_url` | `string` | from `url` | URL of the server for clients, used in OAuth metadata and in the URL of secret pages, for example, `https://your-server:3000`. Mandatory with `oauth` when the host of `url` is `0.0.0.0` or `::`. |
| `auth_token` | `string` | - | Static Bearer token. If set, all MCP requests must carry `Authorization: Bearer <token>`, else HTTP 401. Cannot be empty. It is also the access code asked on secret pages, and on the consent page with `oauth`. Generate it with `openssl rand -hex 32`. |
| `auth_token_min_bits` | `integer` | `80` | Minimum estimated strength of `auth_token`, in bits: a weak token is refused at startup. The estimate uses the optional gem `zxcvbn` if installed, else a built-in estimate. `0` disables the check. |
| `oauth` | `boolean` | `false` | Enable OAuth 2.0 PKCE flow with dynamic client registration. When `true`, clients register automatically and users authenticate via a browser consent page. |
| `oauth_access_token_ttl` | `integer` | `3600` | OAuth access token lifetime in seconds. |
| `oauth_refresh_token_ttl` | `integer` | `2592000` | OAuth refresh token lifetime in seconds (30 days). |
| `stateless` | `boolean` | `false` | Enable stateless mode |
| `allowed_origins` | `Array<string>` | - | List of allowed origins |
| `allowed_hosts` | `Array<string>` | - | List of allowed hostnames |
| `session_idle_timeout` | `integer` | - | Idle session timeout in seconds |
| `max_sessions` | `integer` | - | Maximum number of concurrent sessions |

> [!NOTE]
> `port` and `bind` are deprecated: use `url`, for example, `url=http://0.0.0.0:8080` instead of `port=8080 bind=0.0.0.0`.

For the addresses the server listens on, and HTTPS, see [Web service](#web-service).

### Security

> [!WARNING]
> The tool executes any `ascli` command with the credentials and presets of the user running the server.
> When the host of `url` or `public_url` is not a loopback address, `auth_token` is **mandatory**, also with `oauth`: the server refuses to start without it.

With the `http` transport:

- With `oauth`, the consent page asks for `auth_token` as access code, else anyone reaching the server could approve its own client.
  It shows where the authorization is sent (origin of `redirect_uri`): allow only if it is the expected AI client, for example `http://127.0.0.1:<port>`.
- For local-only deployments (hosts of `url` and `public_url` are loopback, see [Web service](#web-service)), `auth_token` and `oauth` are optional but recommended: on a host shared with other users, they can also reach the server.
  Without `auth_token`, the consent page only asks to click **Allow**.
- `auth_token` and `oauth` can coexist: a request is accepted if it carries a valid static token **or** a valid OAuth access token.
- A weak `auth_token` is refused at startup (see `auth_token_min_bits`): generate it with `openssl rand -hex 32`.
- On a network, use `https://` in `url` (or a reverse proxy with TLS): with `http://`, the token is sent in clear.
- `allowed_hosts` and `allowed_origins` protect against DNS rebinding but do not authenticate clients.
  They apply to all endpoints, also OAuth and secret pages, which also accept the origin of `public_url` (for a reverse proxy that changes header `Host`).

With both transports:

- Extended value `@stdin:` is refused, and so is the argument `-` (standard input, `@stdin:stream`) of `config ascp logs` and `sync logs`.
- Commands sent by the client run in the main folder of the server (option `home`, `ASCLI_HOME`, or the default one), and use its configuration file (option `config_file`) and its vault (options `vault` and `vault_password`, also when set in a preset of the server).
  The client cannot change them: these options are refused at levels `medium` and `high`.
  If the command line of the server sets option `security` to `medium` or `high`, the server cannot set them on its command line: set them in its environment, for example `ASCLI_VAULT` and `ASCLI_VAULT_PASSWORD`.
- `@secret:` is entered by the user on a web page, see [Secrets entered in a web page](#secrets-entered-in-a-web-page).
- Secrets are hidden in responses, also a value shorter than 8 characters as a word in a text (for example, a short password in an error message).
  Of a preset or an entry of the vault, the client sees the names of the values, and only the values of the URL, the user name and the comment (see [Security Level](#security-level)).
- The [Security Level](#security-level) is `high` by default: `@ruby:`, `@file:` (also in the parameters of stores of option `vault`), stores of type `command` of option `vault`, `@uri:`, `@env:`, and `@zlib:` are refused, and a secret must be the whole value: hidden in results, it cannot be processed by another extended value.
  It applies to commands sent by the client, and to presets of the server.
  The configuration of the server (presets and vault) is read-only for the client, and a secret of the configuration is sent only to a URL of the configuration: the client uses the presets of the server, but cannot send their secrets to another host.
  Commands sent by the client cannot change option `security`.
  Features that execute code, such as `notify.template` or command `config plugins create`, plugins, and writing to a file chosen by the client (option `out.file`), are refused, see [Security Level](#security-level).
  A transfer agent that runs on the system of the server, such as `direct` (the default), is refused: a transfer uses a remote agent, for example agent `node` (`--transfer=node`), which sends and receives the files on the node.
  Other files written on the system that runs the server (for example by `config download`) go only in `writable_paths`, none by default.
- The options of a command apply to this command only: the settings of the server process that they change (for example `log.level`, `log.format`, `http`, `ui`, `temp`, `parser`, `out.colors`) are set back when the command ends, also if it fails, so a command does not change the next ones, also those of other clients.
  The values of the server (given when starting it, or by its presets) are kept.
  The server runs one command at a time: the commands of the other clients wait for the end of the current one, also while it waits for the user to enter a secret (`@secret:`).
  So the time that a client can ask to wait for a request (timeouts and retries of option `http`) has a maximum, see [Security Level](#security-level).
  Key `secrets` of option `log` is available at level `low` only: a client cannot write the secrets in clear in the logs of the server.

To use another level, set option `security` when starting the server, for example:

```shell
ascli mcp server --security.level=medium --security.allowed_paths.0=$HOME/.aspera/ascli/my_private_key
```

To let the client download files to a folder of the system that runs the server, use level `medium`, which allows a local agent (for example `direct`), and give the folder:

```shell
ascli mcp server --security.level=medium --security.writable_paths.0=$HOME/Downloads/ascli
```

At level `medium`, a local agent sends only the files that are in `allowed_paths`, as for `@file:` (none by default).
Or keep the level `high`, and use agent `node`: the files are received on the node, not on the system that runs the server.

> [!NOTE]
> A level set by option also applies to the parameters of the `server` command: for example, `auth_token=@env:MCP_TOKEN` requires level `low`.
> At levels `medium` and `high`, read the token from the standard input instead, for example: `printenv MCP_TOKEN | ascli mcp server --security.level=medium @: transport=http url=http://0.0.0.0:3000 auth_token=@stdin:chomp`.
> Without option `security`, the parameters of the `server` command are not restricted.
>
> A preset created by `aoc wizard` or `faspex5 wizard` reads the private key with `@file:`.
> With level `high`, either store the key in the preset (`ascli config preset set <AOC_ORG> private_key @file:<PATH>`, without `@val:`), or use level `medium` with the key in `allowed_paths`.
>
> In the same way, a secret of a vault read from a file (for example, `token` of HashiCorp Vault: `@file:<path>`) requires level `medium` with the file in `allowed_paths`.

### HTTP endpoints

With the `http` transport, the server exposes the following endpoints:

| Endpoint | Description |
|---|---|
| `GET /` | Discovery: JSON object with `name`, `version`, and `description` of the server, no authentication |
| `POST`, `GET`, `DELETE` `/mcp` | MCP endpoint (Streamable HTTP), the URL to configure in the AI client. Requires `auth_token` or an OAuth access token, if configured |
| `GET`, `POST` `/secret/<id>` | Secret pages, see [Secrets entered in a web page](#secrets-entered-in-a-web-page) |
| `GET /.well-known/oauth-authorization-server` | With `oauth`: OAuth discovery metadata (RFC 8414) |
| `POST /oauth/register` | With `oauth`: Dynamic client registration (RFC 7591) — any client may register and receive a `client_id`. At most 100 clients are kept: beyond, the least recently used is removed. At most 10 `redirect_uris`, absolute and without fragment |
| `GET /oauth/authorize` | With `oauth`: Consent page shown to the user in a browser, with the `client_id` and where the code is sent (origin of `redirect_uri`) |
| `POST /oauth/authorize` | With `oauth`: Processes the user decision (allow/deny) and issues an authorization code |
| `POST /oauth/token` | With `oauth`: Exchanges the code for tokens (`authorization_code`) or renews them (`refresh_token`) |

AI clients that support the discovery endpoint (such as Bob) read the description from it and display it in their MCP server list without any manual configuration.

AI clients that support the MCP Authorization spec (such as Bob) detect the OAuth endpoints automatically via the `WWW-Authenticate` header returned on HTTP 401, register dynamically, and launch the browser-based login flow without any extra configuration.

### Result of a command

The commands are executed in the process of the server, which goes on after any error of a command: the client gets an error (`isError`) with its message.

What a command prints (for example, the output of `config completion`, the number of items of a folder, the URL of a login) is the last text of the result, after its data.
It is also displayed at once on the standard error of the server.
The output of a program that a command starts (for example, `async`) goes to the standard error only.
A command has no standard input: a question to the user (option `ui.interactive`) fails.

Secrets are hidden (see [Secret Vault](#secret-vault)): the values of the secrets given in a command are hidden in the result of this command, those of the configuration of the server in all results, and both in all the logs of the server.

When a command does not use all its arguments and short options, the result is an error, as on the command line, but the command was executed: the error gives what was not used, followed by the result of the command.

### Secrets entered in a web page

[Extended Value](#extended-value-syntax) `@secret:[name]` asks for a secret, for example, a password.
In MCP server mode, there is no terminal: the user enters the secret on a web page of the server instead, following the [URL mode elicitation](https://modelcontextprotocol.io/specification/2026-07-28/client/elicitation) of the MCP protocol.
The secret goes from the browser to the MCP server only: it is not sent to the MCP client or the AI model, and it is hidden in the results of the command.

`@secret:` can be used in commands sent by the AI client, for example, `--password=@secret:password`, and in presets of the user running the server.

For a command that needs a secret:

1. The server replies to the tool call with the URL of a secret page.
1. The MCP client shows the URL and asks the user for consent to open it in a browser.
1. The user enters the secret on the page and submits it, or cancels.
1. The MCP client calls the tool again, and the server executes the command with the secret.

If the command needs several secrets, these steps are repeated for each secret.

The secret page is served:

- With the `http` transport: by the MCP server, at `<public_url>/secret/<id>`.
  If `auth_token` is set, the page also asks for it as access code.
  Set `public_url` if the browser does not reach the server on the address of `url`.
- With the `stdio` transport: by a local web server on `http://127.0.0.1` with a random port, started on first use.

A secret request expires after 10 minutes.
Secrets are kept in memory only, until the command completes.

> [!NOTE]
> The MCP client must support URL mode elicitation (capability `elicitation.url`), else the command fails with an error.
> Protocol `2026-07-28` (result `input_required`) and `2025-11-25` (request `elicitation/create` from the server) are supported.
> With protocol `2025-11-25`, the `http` transport must not be `stateless`.

### Examples

Start an MCP server over `stdio` (default - suitable for use as an MCP server in an IDE or AI tool):

```shell
ascli mcp server
```

Start an MCP server over HTTP on port 8080:

```shell
ascli mcp server @: transport=http url=http://0.0.0.0:8080 auth_token=@env:MCP_TOKEN
```

Start an MCP server over HTTPS, with a certificate:

```shell
ascli mcp server @: transport=http url=https://0.0.0.0:8443 cert=<PATH>/cert.pem key=<PATH>/key.pem auth_token=@env:MCP_TOKEN
```

Start with custom instructions and a specific protocol version:

```shell
ascli mcp server @: instructions="Aspera transfer automation" protocol_version=2024-11-05
```

Start an MCP server with OAuth 2.0 PKCE authentication (for AI clients such as Bob that support the MCP Authorization spec):

```shell
ascli mcp server @: transport=http url=http://0.0.0.0:3000 public_url=http://your-server:3000 oauth=true auth_token=@env:MCP_TOKEN
```

### MCP client configuration

#### Streamable HTTP transport

##### Local server (no authentication required)

Start the server in a separate terminal first:

```shell
ascli mcp server @: transport=http
```

Then register it in the AI client's MCP configuration file.

For [**IBM Bob**](https://bob.ibm.com/docs/ide/configuration/mcp/mcp-in-bob), add to `.bob/mcp.json` in your project (or `~/.bob/mcp.json` for global configuration):

```json
{
  "mcpServers": {
    "ascli": {
      "type": "streamable-http",
      "url": "http://localhost:3000/mcp"
    }
  }
}
```

For other clients (Claude Desktop, VS Code, and so on):

```json
{
  "mcpServers": {
    "ascli": {
      "type": "http",
      "url": "http://localhost:3000/mcp"
    }
  }
}
```

##### Remote server with static token

When the server is exposed on a non-local address, `auth_token` is required.

**Option A: static Bearer token** - suitable for all MCP clients.
Set the token in the environment and start the server:

```shell
export MCP_TOKEN=$(openssl rand -hex 32)
ascli mcp server @: transport=http url=http://0.0.0.0:3000 auth_token=@env:MCP_TOKEN
```

For [**IBM Bob**](https://bob.ibm.com/docs/ide/configuration/mcp/mcp-in-bob), pass the same token in the `Authorization` header:

```json
{
  "mcpServers": {
    "ascli": {
      "type": "streamable-http",
      "url": "http://your-server:3000/mcp",
      "headers": {
        "Authorization": "Bearer <TOKEN>"
      }
    }
  }
}
```

For other clients (Claude Desktop, VS Code, and so on):

```json
{
  "mcpServers": {
    "ascli": {
      "type": "http",
      "url": "http://your-server:3000/mcp",
      "headers": {
        "Authorization": "Bearer <TOKEN>"
      }
    }
  }
}
```

##### Remote server with OAuth 2.0 PKCE

**Option B: OAuth 2.0 PKCE flow** - for AI clients that support the MCP Authorization spec (such as Bob).
No token to configure in the client: the client registers dynamically and opens a browser window for user consent on first connection.
The consent page asks for the access code: the value of `auth_token`.

Start the server with OAuth enabled:

```shell
ascli mcp server @: transport=http url=http://0.0.0.0:3000 public_url=http://your-server:3000 oauth=true auth_token=@env:MCP_TOKEN
```

For [**IBM Bob**](https://bob.ibm.com/docs/ide/configuration/mcp/mcp-in-bob), register the URL with no extra configuration:

```json
{
  "mcpServers": {
    "ascli": {
      "type": "streamable-http",
      "url": "http://your-server:3000/mcp"
    }
  }
}
```

Bob detects the OAuth endpoints via the `WWW-Authenticate` header on the first HTTP 401 response and triggers the browser-based login flow automatically.

> [!NOTE]
> With `http` transport, the client connects to a running server process.
> The server must be started and kept running independently before the AI client tries to connect.

#### `stdio` transport

The client launches `ascli` directly as a subprocess.
Add the following to the AI client's MCP configuration file.

##### IBM Bob `stdio`

For [**IBM Bob**](https://bob.ibm.com/docs/ide/configuration/mcp/mcp-in-bob), add to `.bob/mcp.json` in your project (or `~/.bob/mcp.json` for global configuration):

```json
{
  "mcpServers": {
    "ascli": {
      "type": "stdio",
      "command": "/path/to/bin/ascli",
      "args": ["mcp", "server"],
      "description": "Aspera CLI MCP server"
    }
  }
}
```

Most other clients (Claude Desktop, Cursor, and so on) use the same `mcpServers` format, VS Code uses `servers` (see below).

##### Claude Desktop `stdio`

Find the configuration file as specified in [Claude Desktop Documentation](https://modelcontextprotocol.io/docs/2026-07-28/develop/connect-local-servers).

Place this section in `mcpServers`:

```json
{
  "mcpServers": {
    "ascli": {
      "command": "ascli",
      "args": ["mcp", "server"]
    }
  },
...
}
```

##### Claude Code `stdio`

For [**Claude Code**](https://code.claude.com/docs/en/mcp), register the server with the command line (option `--scope user` for all projects):

```shell
claude mcp add ascli -- ascli mcp server
```

In a shell, Claude Code can also execute `ascli` directly: install the agent skill instead (see [Leveraging AI Assistance](#leveraging-ai-assistance)).

##### VS Code `stdio`

For **VS Code** (GitHub Copilot agent mode), add to `.vscode/mcp.json` in your workspace (or run command **MCP: Add Server**):

```json
{
  "servers": {
    "ascli": {
      "type": "stdio",
      "command": "ascli",
      "args": ["mcp", "server"]
    }
  }
}
```

##### Cursor `stdio`

For **Cursor**, add to `.cursor/mcp.json` in your project (or `~/.cursor/mcp.json` for global configuration):

```json
{
  "mcpServers": {
    "ascli": {
      "command": "ascli",
      "args": ["mcp", "server"]
    }
  }
}
```

##### Development mode for `stdio`

If the `ascli` gem is not installed and you are running directly from the source tree, Ruby will not find the `lib/` directory automatically.
Add the `RUBYLIB` environment variable pointing to the `lib/` directory of the project:

```json
{
  "mcpServers": {
    "ascli": {
      "type": "stdio",
      "command": "/path/to/aspera-cli/bin/ascli",
      "args": ["mcp", "server"],
      "env": {
        "RUBYLIB": "/path/to/aspera-cli/lib"
      }
    }
  }
}
```

#### Langflow

[Langflow](https://docs.langflow.org/) is an open-source visual builder of AI agents.
An agent built with Langflow operates IBM Aspera products with `ascli` through the **MCP Tools** component, an MCP client (`stdio`, and Streamable HTTP since Langflow 1.7): no code to write.

##### Register the server in Langflow

In Langflow, click the profile icon, select **Settings**, then **MCP Servers**, and click **Add MCP Server**.

With the `stdio` transport, when `ascli` is installed on the host of Langflow, select **STDIO**:

| Field | Value |
|-------|-------|
| **Name** | `ascli` |
| **Command** | Absolute path of `ascli`, given by `which ascli` (Windows: `where ascli`) |
| **Arguments** | `mcp`, then `server` |

With the `http` transport, for example when Langflow runs in a container (its image has no Ruby), start the server with a static token (the MCP client of Langflow does not support OAuth):

```shell
export MCP_TOKEN=$(openssl rand -hex 32)
ascli mcp server @: transport=http url=http://0.0.0.0:3000 auth_token=@env:MCP_TOKEN
```

`ascli` can also run in its own container, next to Langflow: the [container image](#container) includes the gems `mcp` and `rack`.
To keep the presets and the transferred files, mount the configuration folder and a transfer folder (see [Container: Details](#container-details)).
The transfers run in the container, with the local agent `direct`: use level `medium`, and let the agent write files in the transfer folder only (see [Security](#security)).
At level `medium`, `@env:` is refused, also in the parameters of the server: the token is read from the standard input (`@stdin:chomp`).
As user `root`, set the SDK folder of the image (`/home/cliuser/.aspera/sdk`), else `ascp` is looked for in `/root/.aspera/sdk`.
With the same variable `MCP_TOKEN`:

```shell
printenv MCP_TOKEN | podman run --interactive --rm --name ascli --publish 3000:3000 --user root --env ASCLI_HOME=/home/cliuser/.aspera/ascli --env ASCLI_SDK=/home/cliuser/.aspera/sdk --volume $HOME/.aspera/ascli:/home/cliuser/.aspera/ascli --volume $HOME/xferdir:/xferfiles docker.io/martinlaurent/ascli:latest mcp server --security.level=medium --security.writable_paths.0=/xferfiles @: transport=http url=http://0.0.0.0:3000 auth_token=@stdin:chomp
```

The agent then uploads from, and downloads to, folder `/xferfiles`.

Then, in Langflow:

1. In **Settings** > **Global Variables**, create a **Credential** variable, for example `ASCLI_MCP_TOKEN`, with value `Bearer` followed by a space and the token.
1. In **Add MCP Server**, select **HTTP/SSE**:
   - **Name**: `ascli`
   - **URL**: `http://<HOST>:3000/mcp`.
     When Langflow runs in Docker Desktop and `ascli` on the host (or with a published port): `http://host.docker.internal:3000/mcp`.
     When both containers are on the same network (option `--network`, or the same Docker Compose project): the name of the container (or of the service) of `ascli`, for example, `http://ascli:3000/mcp`.
   - **Headers**: key `Authorization`, value `ASCLI_MCP_TOKEN` (the name of the variable: Langflow replaces it with its value)

##### Add `ascli` to an agent

1. From the **MCP** sidebar, drag the server `ascli` to the flow: it adds an **MCP Tools** component.
1. In field **Tool**, select `execute_ascli_command`.
1. In the header menu of the component, enable **Tool mode**.
1. Connect the port **Toolset** of the component to the port **Tools** of the **Agent** component.

Langflow gives the model the description of the tool, but not the instructions of the server.
So that the agent uses `ascli` for requests about Aspera, and the presets for credentials, add this text to field **Agent Instructions** of the **Agent** component:

```text
For any request about IBM Aspera, use the tool execute_ascli_command: file transfer (FASP), Aspera on Cloud (aoc), Faspex 5 (faspex5), Node API (node), HSTS and SSH servers (server), Shares (shares), Orchestrator (orchestrator), Console (console), IBM Cloud Object Storage (cos).
Before a command whose syntax you have not checked in this conversation, list the commands of the plugin with ["config","commands","<PLUGIN>"], and get the fields of a Hash argument with "help" in its place.
Credentials are in presets: list them with ["config","preset","overview"] and use --preset=<PRESET_NAME>. Never ask the user for a password: if no preset fits, tell the user which preset to create.
A transfer returns immediately with a job_id: check it with ["config","agents","jobs","status","<JOB_ID>"].
Filter long lists with --query, --out.select and --out.fields.
```

##### Limits of Langflow

- **Secrets**: the MCP client of Langflow does not support URL mode elicitation: `@secret:` fails (see [Secrets entered in a web page](#secrets-entered-in-a-web-page)).
  Create the presets beforehand, with secrets in the [Secret Vault](#secret-vault).
- **Results**: Langflow gives the model the text of the result only, not `structuredContent`.
  A list larger than `max_text_bytes` (100000 bytes by default) is truncated for the model: filter it (see [Filtering results](#filtering-results)), or raise `max_text_bytes`.
- **Timeout**: a tool call fails after 180 seconds by default.
  The MCP server starts transfers in [asynchronous mode](#asynchronous-transfer-mode): a transfer returns immediately.
  For other long commands, raise **Tool Execution Timeout (seconds)** in the advanced settings of the **MCP Tools** component, or the environment variable `LANGFLOW_MCP_TOOL_EXECUTION_TIMEOUT` of Langflow.

### Tested commands for `mcp`

> [!NOTE]
> Add `ascli mcp` in front of the following commands:

```shell
server
server @: transport=http port=13777
```

### End-to-end AI testing

The file [`docs/test-mcp-with-ai.md`](test-mcp-with-ai.md) contains a step-by-step test procedure for validating the MCP server with a live AI assistant (Bob, Claude Desktop, VS Code Copilot, or any MCP-capable client).
It covers tool visibility, self-discovery, Hash schema introspection, option listing, documentation retrieval, live transfer tasks, truncation handling, error handling, and credential safety.

### MCP usage patterns for AI

> [!TIP]
> This section is for AI assistants using the MCP server.
> Follow these patterns to avoid common first-call failures and unnecessary retries.

#### Session bootstrap

Always start a session with two discovery calls before doing anything else:

```json
["config", "preset", "list"]
["config", "preset", "show", "default"]
```

The second call returns the mapping from `plugin` to `preset_name` so you know which credentials are active for each plugin.

#### Command discovery

Always use `["config", "commands", "<plugin>"]` to enumerate the commands of a plugin and their syntax.
Add command words to list only the commands under that path, e.g. `["config", "commands", "aoc", "files"]`.
A line ending with `<command...>` provides the commands of another plugin, given by `(see: ...)`.
Use option `--expand-mounts=yes` to list them in place.
Omit `<plugin>` to list the commands of all plugins (much larger result).
Never guess command names from training data: names like `shared_folders` vs `shared_inboxes` are easily confused.

#### Schema introspection for Hash arguments

Whenever a command syntax shows a Hash argument (e.g. `<account:Hash>`), call `help` in its place **before** the real call:

```json
["<plugin>", "<cmd>", ..., "help"]
```

This returns a table of field names, types, and descriptions.
Never infer field names from server error messages.

#### Secrets

To use a secret the user did not provide (password, passphrase), pass `@secret:<name>` as value.
The user enters it on a web page and you never see it: prefer it to asking for the secret in the conversation.

```json
["server", "browse", "/", "--url=ssh://host:33001", "--username=user", "--password=@secret:password"]
```

#### Async transfers and cross-call status tracking

The `direct` agent keeps transfer state in-memory.
A job started in one MCP call **cannot** be monitored in a subsequent call: the in-memory agent is gone between calls.

Use the `transferd` agent when you need to check transfer status in a later call:

```json
["server", "upload", "--transfer=transferd", "--to-folder=/dst", "/local/file"]
```

The `desktop` agent is also unaffected because it runs in an external process.

#### Workspace context for AoC

`aoc files` and `aoc packages` commands require a workspace context.
If no default workspace is configured in the preset, always add `--workspace=NAME`:

```json
["aoc", "files", "ls", "/", "--workspace=MyWorkspace"]
```

List available workspaces with `["aoc", "user", "workspaces", "list"]`.

#### Admin operations and privilege checks

Before calling any `admin` sub-command, verify that the active preset has admin rights.
`access_denied` typically means the wrong preset is active, not a syntax error.
Check with:

```json
["config", "preset", "show", "<preset_name>"]
```

## Operational Utilities

This section covers the specialized modules and utilities used to integrate `ascli` into your broader operational infrastructure.
While the core plugins handle data movement, these tools provide the "integration layer" for enterprise environments: Aspera Sync and Hot Folder enable automated, folder-based synchronization; Nagios and SMTP modules provide health monitoring and automated email alerting for transfer status; and the `asession` tool and the Ruby module `Aspera` allow integration of transfers into other programs.
Together, these features transform the CLI from a manual tool into a fully integrated component of an automated, monitored data workflow.

### IBM Aspera Sync

An interface for the `async` utility is provided in the following plugins:

- `server sync` (SSH Auth)
- `node sync` (use gen3 token)
- `aoc files sync` (uses `node` plugin with bearer token)
- `shares files sync` (uses `node` plugin with gen3 token)

The `sync` command, available in above plugins, performs the following actions:

- Start a local Sync session by executing the `async` command with the appropriate parameters.
- Get local Sync session information by accessing the Async snap database directly.
- Get local Sync session information using the `asyncadmin` command, if available.

One advantage of using `ascli` over the `async` command line is the possibility to use a configuration file, using standard options of `ascli`.
Moreover, `ascli` supports sync with applications requiring token-based authorization.

Some `sync` parameters are filled by the related plugin using transfer spec parameters (for example, including token).

> [!NOTE]
> All `sync` commands require an `async` enabled license and availability of the `async` executable (and `asyncadmin`).
> The Aspera Transfer Daemon 1.3+ includes this.

#### Quick test

Below is a simple end-to-end procedure to verify synchronization using the demo server.

1. Initialize the demo server configuration:

    ```shell
    ascli config initdemo
    ```

1. Create a local folder with a sample file to sync:

    ```shell
    mkdir foobar
    echo hello > foobar/file1
    ```

1. Create the destination folder on the remote server:

    ```shell
    ascli server -Pdemoserver mkdir /Upload/mydest1
    ```

1. Run the sync operation:

    ```shell
    ascli server -Pdemoserver sync push foobar --to-folder=/Upload/mydest1
    ```

The following sections provide additional details on available options and configuration.

#### Starting a sync session

To start a sync session, use one of the three sync directions, followed by a folder path.
For `push` and `bidi`, the path is a local folder.
For `pull`, the path is a remote folder.

The corresponding path on the opposite side is provided using the `to_folder` option.

**General syntax:**

```shell
ascli ... sync <DIRECTION> <PATH> [--to-folder=<PATH>] [<SYNC_INFO>]
```

| <DIRECTION><br/>(parameter) | <PATH><br/>(parameter)   | `to_folder`<br/>(option) |
|-----------|--------|-------------|
| `push`    | Local  | Remote      |
| `bidi`    | Local  | Remote      |
| `pull`    | Remote | Local       |

An optional positional `Hash` argument (`<SYNC_INFO>`) may be provided.
It can be expressed in one of two formats:

- `conf` format (recommended)
- `args` format (legacy)

A single sync session must use **one format exclusively**.

- If `<SYNC_INFO>` is not provided, a default configuration is automatically generated in the `conf` format (details in the next section).

- If argument `<SYNC_INFO>` is provided, the format is inferred:

  - If the `Hash` contains either key `sessions` or `instance`, the `args` format is used.
  - Otherwise, the `conf` format is used.

##### `sync_info`: `conf` format

This is the **preferred** syntax.
It is the same payload as specified on the `async` option `--conf` or in Node API `/asyncs`.

Documentation on Async Node API can be found on [IBM Developer Portal](https://developer.ibm.com/apis/catalog?search=%22aspera%20sync%20api%22).

The following parameters are automatically filled from mandatory arguments, and are not allowed:

- `direction`
- `local.path`
- `remote.path`

Parameter `name` is set to a default value if not provided in `sync_info`.
Parameter `quiet` is set to `false` if not provided in `sync_info` and a terminal is detected.

> [!NOTE]
> The configuration is passed to `async` on its command line (`--conf64`, the base64 of the JSON), which is visible to the other users of the host (for example with `ps`).
> The remote password and token (`remote.pass`, `remote.token`) are **not** put there: they are passed in the environment variables `ASPERA_SCP_PASS` and `ASPERA_SCP_TOKEN`, which `async` reads when they are absent from the configuration.
> `async` has no environment variable for the other secrets it reads only from the configuration (the proxy password, and `local.pass`): these stay in `--conf64`. They are hidden in the logs of `ascli`, but a user of the host can still read them (base64) while `async` runs. Prefer token-based authentication, or run on a host where other users are trusted.

The documentation is available in the terminal with:

```shell
ascli config sync spec
```

> [!NOTE]
> `ascli` accepts the following fields within the `sync_info` Hash.
> The options listed in the **Description** column correspond to the equivalent parameters used by the low-level `async` command.

| Field | Type | Description |
| ---------------------------------------- | ------------- | -------------------------------------------------------------------------------- |
| `ascp_dir` | `String` | Directory containing ascp executable to use.<br/>(`--ascp-dir={string}`) |
| `assume_no_mods` | `Bool` | Assume that the directory structure has not been modified.<br/>Default: `false`.<br/>(`--assume-no-mods`) |
| `checksum` | `Enum[String]` | Use the specified checksum type. Default is none on cloud storage.<br/>Allowed values: `sha1`, `md5`, `sha1_sparse`, `md5_sparse`, `none`.<br/>Default: `sha1_sparse`.<br/>(`--checksum={enum}`)(-k) |
| `clean_excluded` | `Bool` | Removes any existing entries in the snapshot database for excluded paths<br/>Default: `false`.<br/>(`--clean-excluded`) |
| `cookie` | `String` | User-defined identification string.<br/>(`--cookie={string}`) |
| `cooloff_max_seconds` | `Integer` | Wait up to the specified time for a file to stop changing before skipping synchronization of the file. 0 for disabled<br/>Default: `0`.<br/>(`--cooloff-max={integer}`) |
| `cooloff_seconds` | `Integer` | Delay the start of the transfer to confirm that the content is not changing. Value must be between 0 and 60<br/>Default: `3`.<br/>(`--cooloff={integer}`) |
| `create_dir` | `Bool` | Create the source directory, target directory, or both, if they do not exist.<br/>Default: `false`.<br/>(`--create-dir`) |
| `db_cache_size` | `Integer` | Specify DB cache size. Value must be 16000 or more.<br/>Default: `16000`.<br/>(`--db-cache-size={integer}`) |
| `db_journal_off` | `Bool` | Turn off DB journal.<br/>Default: `false`. |
| `db_sync_on` | `Bool` | Enable synchronous write in DB.<br/>Default: `false`. |
| `dedup` | `Enum[String]` | Take the specified action when async detects duplicate files on the source.<br/>Allowed values: `copy`, `inode`, `hardlink`, `none`.<br/>Default: `none`.<br/>(`--dedup={enum}`) |
| `delete_before` | `Bool` | Schedule deletes before transfers.<br/>Default: `false`.<br/>(`--delete-before`) |
| `delete_delay` | `Bool` | Delay actual deletes until the end of the synchronization.<br/>Default: `false`.<br/>(`--delete-delay`) |
| `direction` | `Enum[String]` | The direction of replication relative to the local.<br/>Allowed values: `bidi`, `pull`, `push`.<br/>Default: `push`.<br/>(`--direction={enum}`)(-K) |
| `exclude_dirs_older_than` | `Hash` | Don't scan directories with a recursive modified time older than absolute or async start time - relative_seconds |
| `exclude_dirs_older_than.absolute` | `String` | UTC timestamp (`YYYY-MM-DDTHH:mm:ssZ`). Empty value for disabled. Only one of `absolute` and `relative_seconds` can be set. |
| `exclude_dirs_older_than.relative_seconds` | `Integer` | Relative to async start time. `-1` for disabled. Issue of `async` - it passes this value on as a time since epoch, not as a duration - prefer `absolute`.<br/>Default: `-1`.<br/>(special:`--exclude-dirs-older-than={integer}`) |
| `exclude_newer_than` | `Integer` | Exclude files (not directories) with a modification time newer than this value. A negative value is relative to the current time (seconds), a positive value is seconds since the Unix epoch. `0` for disabled.<br/>Default: `0`.<br/>(`--exclude-newer-than={integer}`) |
| `exclude_older_than` | `Integer` | Exclude files (not directories) with a modification time older than this value. A negative value is relative to the current time (seconds), a positive value is seconds since the Unix epoch. `0` for disabled.<br/>Default: `0`.<br/>(`--exclude-older-than={integer}`) |
| `filters` | `Array[Hash]` | The filters allow to further specify which files have to be excluded and included from the transfer list. Each filter is defined by a rule and a value. Order of filters matters |
| `filters[].rule` | `Enum[String]` | The rule for the filter.<br/>Required.<br/>Allowed values: `include`, `exclude`, `include_from`, `exclude_from`. |
| `filters[].value` | `String` | On include or exclude, the filter's pattern. On include_from or exclude_from, the path containing filter specifications<br/>Required. |
| `ignore_delete` | `Bool` | Do not copy removals to the peer.<br/>Default: `false`.<br/>(`--ignore-delete`) |
| `ignore_mode` | `Bool` | Source files that have had their mode changed after the initial transfer will not update the destination file mode.<br/>Default: `false`.<br/>(`--ignore-mode`) |
| `ignore_remote_host_sync_name` | `Bool` | Do not check that the remote host being used for the current transfer matches the host used when the local database was created<br/>Default: `false`.<br/>(`--ignore-remote-host-sync-name`) |
| `local` | `Hash` | Required. |
| `local.pass` | `String` | Authenticate the local async with the specified password. |
| `local.path` | `String` | The directory to be synchronized on the local host.<br/>Required.<br/>(`--local-dir={string}`)(-d) |
| `local_apply_docroot` | `Bool` | Prepend the docroot to the directory on the local host.<br/>Default: `false`.<br/>(`--apply-local-docroot`) |
| `local_checksum_threads` | `Integer` | Maximum number of threads to do checksum on the local host. Value must be between 1 and 99.<br/>Default: `4`.<br/>(`--local-checksum-threads={integer}`) |
| `local_db_dir` | `String` | Use the specified database directory on the local host. Default is `.private-asp` at the root level of the synchronized directory.<br/>(`--local-db-dir={string}`)(-b) |
| `local_db_store_dir` | `String` | Store/Restore the database to/from the specified directory on the local host. The value can be an absolute path, an URI or - (use the local sync dir)<br/>(`--local-db-store-dir={string}`) |
| `local_force_stat` | `Bool` | Forces the local async to retrieve file information even when no changes are detected by the scanner or monitor.<br/>Default: `false`.<br/>(`--local-force-stat`) |
| `local_fs_threads` | `Integer` | Maximum number of threads to do file system operations on the local host. Value must be between 1 and 99.<br/>Default: `1`.<br/>(`--local-fs-threads={integer}`) |
| `local_keep_dir` | `String` | Move deleted files into the specified directory on the local host.<br/>(`--keep-dir-local={string}`) |
| `local_mount_signature` | `String` | Verify that the file system is mounted by the existence of this file on the local host.<br/>(`--local-mount-signature={string}`) |
| `local_move_cache_timeout_seconds` | `Integer` | Delay in seconds before aborting moving a file from local cache to final destination. `-1` for disabled.<br/>Default: `-1`.<br/>(`--local-move-cache-timeout={integer}`) |
| `local_preserve_acls` | `Enum[String]` | Preserve access control lists on the local host.<br/>Allowed values: `native`, `metafile`, `none`.<br/>Default: `none`.<br/>(`--preserve-acls={enum}`) |
| `local_preserve_xattrs` | `Enum[String]` | Preserve extended attributes on the local.<br/>Allowed values: `native`, `metafile`, `none`.<br/>Default: `none`.<br/>(`--preserve-xattrs={enum}`) |
| `local_scan_interval_milliseconds` | `Integer` | Enable periodic scans on the local host during a continuous sync. `-1` for disabled. On the command line, the value is a duration, e.g. `1h 30m`, `2s500ms`, `5:30`, `1d 02:00:00.250`. A plain number is in seconds. Stored in milliseconds.<br/>Default: `-1`.<br/>(`--scan-interval={integer}`) |
| `local_scan_threads` | `Integer` | Number of directory scanning threads on the local host. Value must be between 1 and 99<br/>Default: `1`.<br/>(`--scan-threads={integer}`) |
| `local_stat_cache_size` | `Integer` | Set stat cache size on the local host. 0 for disabled. Value must be between 0 and 65536.<br/>Default: `0`.<br/>(`--stat-cache-size={integer}`) |
| `log` | `Hash` |  |
| `log.level` | `Enum[String]` | Use the specified log level.<br/>Allowed values: `log`, `dbg1`, `dbg2`.<br/>Default: `log`.<br/>(special:`-D`) |
| `log.local_dir` | `String` | Use the specified logging directory on the local host.<br/>(`--alt-logdir={string}`)(-L) |
| `log.remote_dir` | `String` | Use the specified logging directory on the remote host.<br/>(`--remote-logdir={string}`)(-R) |
| `manifest_path` | `String` | A directory path where ascp will create manifest TEXT files (passed to ascp as --file-manifest-path)<br/>(`--file-manifest-path={string}`) |
| `mirror` | `Bool` | Force the pulling side to be exactly like the pushing side, removing files on the destination that don't exist on the source and resending source files that don't have an exact match on the destination. Cannot be used in bi-directional mode.<br/>Default: `false`.<br/>(`--mirror`) |
| `mode` | `Enum[String]` | Specify whether async runs continuously or not. In `one_time` mode, async stops after the first full synchronization. `continuous` supported only if the source is Windows or Linux.<br/>Allowed values: `one_time`, `continuous`.<br/>Default: `one_time`.<br/>(special:`--continuous`)(-C) |
| `monitor_buffer_size` | `Integer` | Bytes to allocate for the change monitor buffer. Applies to any Windows machine on either side. `-1` to use the computed value.<br/>Default: `-1`.<br/>(`--monitor-buffer-size={integer}`) |
| `name` | `String` | Name of the synchronization pair.<br/>Required.<br/>(`--name={string}`)(-N) |
| `no_inode` | `Bool` | Do not retrieve the inode of files and directories. Rename detection (`scan_dir_rename`, `scan_file_rename`) is then not supported.<br/>Default: `false`.<br/>(`--no-inode`) |
| `no_log` | `String` | Suppress log messages for ITEM. The only currently supported ITEM is 'stats', which suppresses both STATS and PROG log messages.<br/>(`--no-log={string}`) |
| `no_preserve_root_attrs` | `Bool` | Disable the preservation of attributes on the Sync root.<br/>Default: `false`.<br/>(`--no-preserve-root-attrs`) |
| `no_scan` | `Bool` | Skip initial scanning.<br/>Default: `false`.<br/>(`--no-scan`) |
| `notifications_sharing_retry_max` | `Integer` | Retry processing filesystem notifications up to the specified maximum number after a sharing violation.<br/>Default: `3`.<br/>(`--notifications-sharing-retry-max={integer}`) |
| `overwrite` | `Enum[String]` | Overwrite files according to the specified policy. Default is determined by the direction: `conflict` for `bidi`, otherwise `always`.<br/>Allowed values: `always`, `older`, `conflict`.<br/>(`--overwrite={enum}`)(-o) |
| `pending_max` | `Integer` | Allow the maximum number of files that are pending transfer to be no more than the specified number.<br/>Default: `2000`.<br/>(`--pending-max={integer}`) |
| `perpetual_restart_of_transfer_threads` | `Bool` | Perpetually restart transfer threads regardless of errors.<br/>Default: `false`.<br/>(`--perpetual-restart-of-transfer-threads`) |
| `preserve_access_time` | `Bool` | Preserve file access time from the source to the destination.<br/>Default: `false`.<br/>(`--preserve-access-time`) |
| `preserve_creation_time` | `Bool` | Preserve file creation time from the source to the destination.<br/>Default: `false`.<br/>(`--preserve-creation-time`) |
| `preserve_gid` | `Bool` | Preserve the file owner's GID.<br/>Default: `false`.<br/>(`--preserve-gid`)(-j) |
| `preserve_modification_time` | `Bool` | Preserve file modification time from the source to the destination.<br/>Default: `false`.<br/>(`--preserve-modification-time`) |
| `preserve_object_lock_legal_hold` | `Bool` | Preserve object lock legal hold status from the source to the destination.<br/>Default: `false`.<br/>(`--preserve-object-lock-legal-hold`) |
| `preserve_object_lock_retention` | `Bool` | Preserve object lock retention from the source to the destination.<br/>Default: `false`.<br/>(`--preserve-object-lock-retention`) |
| `preserve_object_metadata` | `Bool` | Preserve object metadata from the source to the destination.<br/>Default: `false`.<br/>(`--preserve-object-metadata`) |
| `preserve_uid` | `Bool` | Preserve the file owner's UID.<br/>Default: `false`.<br/>(`--preserve-uid`)(-u) |
| `quiet` | `Bool` | Disable progress display.<br/>Default: `true`.<br/>(`--quiet`)(-q) |
| `remote` | `Hash` | Required. |
| `remote.connect_mode` | `Enum[String]` | Define how to connect to the remote.<br/>Allowed values: `ssh`, `ws`.<br/>Default: `ssh`.<br/>(special:`--ws-connect`) |
| `remote.fingerprint` | `String` | Check it against server SSH host key fingerprint.<br/>(`--check-sshfp={string}`) |
| `remote.host` | `String` | Use the specified host name or address of the remote host.<br/>Required.<br/>(`--host={string}`) |
| `remote.pass` | `String` | Authenticate the transfer with the specified password.<br/>(`--pass={string}`)(-w) |
| `remote.path` | `String` | Synchronize the specified directory on the remote host.<br/>Required.<br/>(`--remote-dir={string}`)(-r) |
| `remote.port` | `Integer` | Use the specified TCP port for SSH. Used when connect_mode is `ssh`<br/>Default: `22`.<br/>(`--tcp-port={integer}`)(-P) |
| `remote.private_key_paths` | `Array[String]` | Authenticate with the specified SSH private key file.<br/>(`--private-key-path={array}`)(-i) |
| `remote.proxy` | `Hash` | Specify the address of the Aspera high-speed proxy server.<br/>(special:`--proxy={object}`) |
| `remote.proxy.host` | `String` | Use the specified host name or address of the proxy. |
| `remote.proxy.pass` | `String` | Authenticate to the proxy with the specified password. |
| `remote.proxy.port` | `Integer` | Use the specified port. Default is 9091 for dnat, 9092 for dnats. |
| `remote.proxy.protocol` | `Enum[String]` | The protocol to be used.<br/>Allowed values: `none`, `dnat`, `dnats`.<br/>Default: `none`. |
| `remote.proxy.user` | `String` | Authenticate to the proxy with the specified username. |
| `remote.token` | `String` | Token string passed to server's authentication service.<br/>(`--token={string}`)(-W) |
| `remote.token_node_user` | `String` | Node API user identity associated with the token. Required for node user bearer tokens |
| `remote.user` | `String` | Authenticate the transfer with the specified username.<br/>Required.<br/>(`--user={string}`) |
| `remote.ws_port` | `Integer` | Use the specified port for Websocket. Used when connect_mode is `ws`.<br/>Default: `9093`. |
| `remote_checksum_threads` | `Integer` | Maximum number of threads to do checksum on the remote host. Value must be between 1 and 99<br/>Default: `4`.<br/>(`--remote-checksum-threads={integer}`) |
| `remote_db_dir` | `String` | Use the specified database directory on the remote host. Default is `.private-asp` at the root level of the synchronized directory.<br/>(`--remote-db-dir={string}`)(-B) |
| `remote_db_store_dir` | `String` | Store/Restore the database to/from the specified directory on the remote host. The value can be an absolute path, an URI or - (use the remote sync dir).<br/>(`--remote-db-store-dir={string}`) |
| `remote_force_stat` | `Bool` | Forces the remote async to retrieve file information even when no changes are detected by the scanner or monitor.<br/>Default: `false`.<br/>(`--remote-force-stat`) |
| `remote_fs_threads` | `Integer` | Maximum number of threads to do file system operations on the remote host. Value must be between 1 and 99.<br/>Default: `1`.<br/>(`--remote-fs-threads={integer}`) |
| `remote_keep_dir` | `String` | Move deleted files into the specified directory on the remote host.<br/>(`--keep-dir-remote={string}`) |
| `remote_mount_signature` | `String` | Verify that the file system is mounted by the existence of this file on the remote host.<br/>(`--remote-mount-signature={string}`) |
| `remote_move_cache_timeout_seconds` | `Integer` | Delay in seconds before aborting moving a file from remote cache to final destination. `-1` for disabled.<br/>Default: `-1`.<br/>(`--remote-move-cache-timeout={integer}`) |
| `remote_preserve_acls` | `Enum[String]` | Preserve access control lists on the remote host. In the `conf` format, `local_preserve_acls` does not apply to the remote host, the default is `none`.<br/>Allowed values: `native`, `metafile`, `none`.<br/>Default: `none`.<br/>(`--remote-preserve-acls={enum}`) |
| `remote_preserve_xattrs` | `Enum[String]` | Preserve extended attributes on the remote host. In the `conf` format, `local_preserve_xattrs` does not apply to the remote host, the default is `none`.<br/>Allowed values: `native`, `metafile`, `none`.<br/>Default: `none`.<br/>(`--remote-preserve-xattrs={enum}`) |
| `remote_scan_interval_milliseconds` | `Integer` | Enable periodic scans on the remote host. `-1` for disabled. On the command line, the value is a duration, e.g. `1h 30m`, `2s500ms`, `5:30`, `1d 02:00:00.250`. A plain number is in seconds. Stored in milliseconds.<br/>Default: `-1`.<br/>(special:`--remote-scan-interval={integer}`) |
| `remote_scan_threads` | `Integer` | Number of directory scanning threads on the remote host. Value must be between 1 and 99.<br/>Default: `1`.<br/>(`--remote-scan-threads={integer}`) |
| `remote_stat_cache_size` | `Integer` | Set stat cache size on the remote host. 0 for disabled. Value must be between 0 and 65536.<br/>Default: `0`.<br/>(`--remote-stat-cache-size={integer}`) |
| `remove_after_transfer` | `Bool` | Remove source files after they are successfully synchronized.<br/>Default: `false`.<br/>(`--remove-after-transfer`) |
| `reset` | `Bool` | Clear the snapshot database and rescan the synchronized directories and files to create a fresh snapshot<br/>Default: `false`.<br/>(`--reset`)(-x) |
| `resume` | `Hash` | Partial transfers may exist if communication disruptions caused the underlying ascp processes to terminate early. Note that transfer resumption can only happen if the `reset` option is disabled. If an async session starts with `reset` enabled and resume enabled, transfers interrupted during that session will be resumable, but only if async is then restarted with 'reset' disabled. |
| `resume.enabled` | `Bool` | Enable the possibility of resuming individual file transfers between async sessions.<br/>Default: `false`. |
| `resume.max_age` | `Integer` | Sets the age limit in days for temporary files that will be preserved on cleanup (usually at async's start and stop) for potential transfer resume. Temp files older than the given value will be removed regardless of whether they might be resumable.<br/>Default: `5`.<br/>(`--resume-age-days={integer}`) |
| `resume.min_size` | `Integer` | This field specifies the minimum size of files that will be allowed to resume.<br/>Default: `1048576`.<br/>(`--support-resume={integer}`) |
| `resume_scan` | `Bool` | Resume the scan from where the previous execution left off.<br/>Default: `false`.<br/>(`--resume-scan`) |
| `scan_dir_rename` | `Bool` | Enable the detection of renamed directories and files compared to the previous scan, based on matching inodes<br/>Default: `false`.<br/>(`--scan-dir-rename`) |
| `scan_file_rename` | `Bool` | Enable the detection of renamed files compared to the previous scan, based on matching inodes.<br/>Default: `false`.<br/>(`--scan-file-rename`) |
| `scan_intensity` | `Enum[String]` | Scan at the set intensity. `vlow` minimizes system activity. `vhigh` maximizes system activity by continuously scanning files without rest.<br/>Allowed values: `vlow`, `low`, `medium`, `high`, `vhigh`.<br/>Default: `medium`.<br/>(`--scan-intensity={enum}`)(-H) |
| `sharing_retry_max` | `Integer` | Retry synchronizations up to the specified maximum number after a sharing violation.<br/>Default: `3`.<br/>(`--sharing-retry-max={integer}`) |
| `store_metadata_records` | `Bool` | Store the acls or xattrs in the snapshot database.<br/>Default: `false`.<br/>(`--store-metadata-records`) |
| `symbolic_links` | `Enum[String]` | Handle symbolic links with the specified method. Default is `skip` on windows, `copy` otherwise.<br/>Allowed values: `copy`, `skip`, `follow`.<br/>(`--symbolic-links={enum}`)(-n) |
| `tags` | `Hash` | User-defined metadata tags.<br/>(special:`--tags64={object}`) |
| `transfer_threads` | `Array[Hash]` | Use the specified number of dedicated transfer threads to process files smaller or equal to the specified size<br/>(special:`--transfer-threads={array}`) |
| `transfer_threads[].size` | `Integer` | Upper limit. `-1` for infinity.<br/>Default: `-1`. |
| `transfer_threads[].threads` | `Integer` | The number of threads.<br/>Required. |
| `transport` | `Hash` |  |
| `transport.cipher` | `Enum[String]` | Specify encryption algorithm for file data.<br/>Allowed values: `none`, `aes128`, `aes192`, `aes256`, `aes128cfb`, `aes192cfb`, `aes256cfb`, `aes128gcm`, `aes192gcm`, `aes256gcm`.<br/>Default: `aes128`.<br/>(`--cipher={enum}`)(-c) |
| `transport.compression` | `Enum[String]` | Compress a file before transfer using the specified MODE.<br/>Allowed values: `none`, `zlib`.<br/>Default: `none`.<br/>(`--compression={enum}`) |
| `transport.datagram_size` | `Integer` | Specify the datagram size (MTU) for FASP. By default it uses the detected path MTU. Value must be between 296 and 10000.<br/>(`--datagram-size={integer}`)(-Z) |
| `transport.min_rate` | `Integer` | Attempt to transfer no slower than the specified rate (in bps).<br/>Default: `0`.<br/>(`--min-rate={integer}`)(-m) |
| `transport.rate_policy` | `Enum[String]` | Defines how `ascp` will manage the bandwidth.<br/>Allowed values: `fair`, `fixed`, `high`, `low`.<br/>Default: `fair`.<br/>(`--rate-policy={enum}`)(-a) |
| `transport.raw_options` | `Array[String]` | Pass arbitrary arguments to `ascp`.<br/>(special:`--raw-options={array}`) |
| `transport.read_block_size` | `Integer` | Use the specified block size (in bytes) for reading. Default is determined by `aspera.conf`. Value must be between 1 and 16777216.<br/>(`--read-block-size={integer}`)(-g) |
| `transport.rexmsg_size` | `Integer` | Use the specified size (in bytes) for a retransmission request. Default is determined by `aspera.conf`. Value must be between 1 and 1440.<br/>(`--rexmsg-size={integer}`)(-X) |
| `transport.target_rate` | `Integer` | Transfer no faster than the specified rate (in bps). A string with suffix `k`, `m` or `g` is converted to bps by `ascli` (e.g. `100m`).<br/>Default: `10000000`.<br/>(`--target-rate={integer}`)(-l) |
| `transport.udp_port` | `Integer` | Use the specified UDP port for FASP data transfer.<br/>Default: `33001`.<br/>(`--udp-port={integer}`)(-O) |
| `transport.write_block_size` | `Integer` | Use the specified block size (in bytes) for writing. Default is determined by `aspera.conf`. Value must be between 1 and 16777216.<br/>(`--write-block-size={integer}`)(-G) |
| `watchd` | `Hash` | When connection is configured, `asperawatchd` is used to detect the changes on the source directory.<br/>(special:`--watchd={object}`) |
| `watchd.datastore` | `Enum[String]` | Specify the type of datastore, `none` for disabled.<br/>Allowed values: `none`, `redis`, `scalekv`.<br/>Default: `none`. |
| `watchd.domain` | `String` | Specify the domain. Default is the current username. |
| `watchd.host` | `String` | Use the specified host name or address to connect to the datastore. |
| `watchd.port` | `Integer` | Use the specified port.<br/>Default: `31415`. |
| `write_gid` | `String` | Try to write files as the specified group.<br/>(`--write-gid={string}`) |
| `write_uid` | `String` | Try to write files as the specified user.<br/>(`--write-uid={string}`) |

##### `sync_info`: `args` format

This is the **legacy** syntax.
`ascli` defines a JSON equivalent to regular `async` options.
It is based on a JSON representation of `async` command line options.
Technically, it allows definition of multiple sync sessions in a single command, but `ascli` only accepts a single session for consistency with the previous syntax.

This format is selected if the `sync_info` `Hash` has either key `sessions` or `instance`.

The following parameters are automatically filled from mandatory arguments, and are not allowed:

- `direction`
- `local_dir`
- `remote_dir`

Parameter `name` is set to a default value if not provided in `sync_info`.

Parameter `symbolic_links` (`copy`, `skip`, `follow`) is option `--symbolic-links` of `async`.

#### Sync management and monitoring: `admin`

The `admin` command provides subcommands to inspect the state of an Async sync session.
Most subcommands read the local snap database (`snap.db`) directly - no server connection is required.
The exception is `status`, which calls the `asyncadmin` utility available only on server products.

The snap database is opened **read-only** (even with option `sql`), so the `admin` subcommands never modify it, even while `async` is synchronizing.

These commands can also be run from the `config` plugin:

```shell
ascli config sync admin
```

**Prerequisites:** Most `admin` subcommands require the `sqlite3` gem:

```shell
gem install sqlite3
```

**Usage:** All `admin` subcommands share the same argument structure:

```shell
ascli ... sync admin <COMMAND> <FOLDER> [<SYNC_INFO>]
```

- `<COMMAND>` - one of the subcommands listed below.
- `<FOLDER>` - path to the local database folder (a folder containing a `.private-asp` subfolder). By default this is the local synchronized folder; if a separate database folder was configured, specify that path instead.
- `[<SYNC_INFO>]` - optional `Hash` to identify the session. If the folder contains only one session it is selected automatically; otherwise provide `@: name=<SESSION_NAME>`.

The only exception is `find`, which takes a plain directory path and lists all `<SESSION_NAME>` found inside it.

**Subcommands:**

| Command     | Uses          | Description                                                                                            |
|-------------|---------------|--------------------------------------------------------------------------------------------------------|
| `find`      | filesystem    | Search a directory for existing sync sessions and list their names and paths                           |
| `status`    | `asyncadmin`  | Retrieve the status of a running sync session (requires a server-side product)                         |
| `meta`      | `sqlite3`     | Display session metadata from `sync_snapmeta_table`                                                    |
| `counters`  | `sqlite3`     | Display synchronization counters from `sync_snap_counters_table`                                       |
| `file_info` | `sqlite3`     | List the synchronization state of each file from `sync_snapdb_table` (state, record ID, path, message) |
| `overview`  | `sqlite3`     | List all tables and their columns in the snap database                                                 |
| `query`     | `sqlite3`     | Execute an arbitrary SQL statement against the snap database and return the result rows                |

The `query` subcommand requires `--sql` with the full SQL statement to execute.
The sqlite3-based subcommands (`meta`, `counters`, `file_info`) accept `--sql` optionally to append a SQL fragment (for example, a `WHERE` or `ORDER BY` clause):

```shell
ascli ... sync admin query <FOLDER> --sql="SELECT * FROM sync_snapdb_table WHERE state=20"
ascli ... sync admin file_info <FOLDER> --sql="WHERE state=20"
ascli ... sync admin file_info <FOLDER> --sql="WHERE state=20 ORDER BY f_meta_path"
```

**Snap database schema:** The snap database (`snap.db`) contains the following tables:

**`sync_snapmeta_table`** - one row per session, written at start and updated at stop:

| Field | Type | Description |
| ----------------------- | ------------ | -------------------------------------------------------------------------------- |
| `ascp_sids` | `String` | Last known FASP (ascp) session IDs. |
| `byte_peerxfer` | `Integer` | Number of bytes transferred by the peer. |
| `byte_synced` | `Integer` | Number of bytes successfully synchronized. |
| `byte_xferres` | `Integer` | Number of bytes for which transfer was resumed. |
| `checksum` | `Enum[String]` | Checksum algorithm.<br/>Allowed values: `sha1`, `md5`, `sha1_sparse`, `md5_sparse`, `none`. |
| `cip_true_val` | `Integer` | Candidate-in-progress counter true value (internal). |
| `condition` | `Enum[String]` | Last known session condition.<br/>Allowed values: `running`, `stopped`. |
| `dbversion` | `String` | Database schema version. |
| `direction` | `Enum[String]` | Sync direction.<br/>Allowed values: `push`, `pull`, `bidi`. |
| `exclude_dirs_older_than` | `Integer` | Exclude directories with modification time older than this epoch value (0 = disabled). |
| `file_peerxfer` | `Integer` | Number of files transferred by the peer. |
| `file_synced` | `Integer` | Number of files successfully synchronized. |
| `file_xferres` | `Integer` | Number of files for which transfer was resumed. |
| `filters` | `String` | Active include/exclude filter patterns. |
| `inode_format` | `String` | Inode format used by the session. |
| `ldir` | `String` | Local directory path. |
| `max_recid` | `Integer` | Highest record ID allocated in the snapshot table. |
| `pairname` | `String` | Sync session name. |
| `path_peerxfer` | `Integer` | Number of paths transferred by the peer. |
| `path_synced` | `Integer` | Number of paths successfully synchronized. |
| `path_xferres` | `Integer` | Number of paths for which transfer was resumed. |
| `rdir` | `String` | Remote directory path. |
| `rhost` | `String` | Remote host. |
| `scn_true_val` | `Integer` | Scan counter true value (internal). |
| `start_time` | `String` | Session start timestamp. |
| `stop_time` | `String` | Session stop timestamp (written when session ends). |
| `sync_point` | `Integer` | Synchronization point sequence number. |
| `sync_uuid` | `String` | UUID identifying this sync pair. |

**`sync_snap_counters_table`** - one row, updated live during a session:

| Field | Type | Description |
| ------------------------ | ------- | ------------------------------------------------ |
| `conflict` | `Integer` | Number of paths in the `Conflict` state. |
| `error` | `Integer` | Number of paths in the `Error` state. |
| `files_conflict` | `Integer` | Number of files in the `Conflict` state. |
| `files_error` | `Integer` | Number of files in the `Error` state. |
| `files_pending` | `Integer` | Number of files still pending synchronization. |
| `files_potential_conflict` | `Integer` | Number of files in the `Potential conflict` state. |
| `files_syncd` | `Integer` | Number of files in the `Syncd` state. |
| `pending` | `Integer` | Number of paths still pending synchronization. |
| `potential_conflict` | `Integer` | Number of paths in the `Potential conflict` state. |
| `syncd` | `Integer` | Number of paths in the `Syncd` state. |
| `unused` | `Integer` | Reserved (unused counter slot). |

**`sync_snapdb_table`** - one row per tracked file or directory:

| Field | Type | Description |
| ---------------------- | ------- | -------------------------------------------------------------------------------- |
| `c_cont_csum` | `String` | Current content — checksum. |
| `c_cont_mtime` | `Integer` | Current content — modification time (epoch). |
| `c_cont_size` | `Integer` | Current content — file size in bytes. |
| `c_cont_timestamp` | `Integer` | Current content — internal timestamp. |
| `c_meta_atime` | `Integer` | Current metadata — access time (epoch). |
| `c_meta_attrs` | `String` | Current metadata — file attributes. |
| `c_meta_ctime` | `Integer` | Current metadata — change time (epoch). |
| `c_meta_gid` | `Integer` | Current metadata — group ID (Unix). |
| `c_meta_mtime` | `Integer` | Current metadata — modification time (epoch). |
| `c_meta_object_metadata` | `String` | Current metadata — object metadata (JSON). |
| `c_meta_ol_legal_hold` | `Integer` | Current metadata — object lock legal hold flag. |
| `c_meta_ol_mode` | `Integer` | Current metadata — object lock mode. |
| `c_meta_ol_retain_until` | `Integer` | Current metadata — object lock retain-until date (epoch). |
| `c_meta_parentrid` | `Integer` | Current metadata — parent record ID. |
| `c_meta_path` | `String` | Current metadata — file path as known to the snapshot. |
| `c_meta_type` | `Integer` | Current metadata — file type (file, directory, …). |
| `c_meta_uid` | `Integer` | Current metadata — user ID (Unix). |
| `c_meta_xattrs` | `Integer` | Current metadata — extended attributes (not used). |
| `c_meta_xattrs_cksum` | `String` | Current metadata — checksum of extended attributes. |
| `candidate_in_prog` | `Integer` | Set to 1 when this record is currently in the candidate transfer list. |
| `commit_version` | `Integer` | Local commit version for this entry. |
| `f_cont_csum` | `String` | Filesystem content — checksum. |
| `f_cont_mtime` | `Integer` | Filesystem content — modification time (epoch). |
| `f_cont_size` | `Integer` | Filesystem content — file size in bytes. |
| `f_cont_timestamp` | `Integer` | Filesystem content — internal timestamp. |
| `f_meta_atime` | `Integer` | Filesystem metadata — access time (epoch). |
| `f_meta_attrs` | `String` | Filesystem metadata — file attributes. |
| `f_meta_ctime` | `Integer` | Filesystem metadata — change time (epoch). |
| `f_meta_gid` | `Integer` | Filesystem metadata — group ID (Unix). |
| `f_meta_mtime` | `Integer` | Filesystem metadata — modification time (epoch). |
| `f_meta_object_metadata` | `String` | Filesystem metadata — object metadata (JSON). |
| `f_meta_ol_legal_hold` | `Integer` | Filesystem metadata — object lock legal hold flag. |
| `f_meta_ol_mode` | `Integer` | Filesystem metadata — object lock mode. |
| `f_meta_ol_retain_until` | `Integer` | Filesystem metadata — object lock retain-until date (epoch). |
| `f_meta_parentrid` | `Integer` | Filesystem metadata — parent record ID. |
| `f_meta_path` | `String` | Filesystem metadata — file path as seen on disk (displayed by `file_info`). |
| `f_meta_type` | `Integer` | Filesystem metadata — file type. |
| `f_meta_uid` | `Integer` | Filesystem metadata — user ID (Unix). |
| `f_meta_xattrs` | `Integer` | Filesystem metadata — extended attributes (not used). |
| `f_meta_xattrs_cksum` | `String` | Filesystem metadata — checksum of extended attributes. |
| `message` | `String` | Error or status message associated with this entry. |
| `meta_lastreq_no` | `Integer` | Sequence number of the last metadata request sent. |
| `meta_lastresp_no` | `Integer` | Sequence number of the last metadata response received. |
| `nodeid` | `Integer` | Local filesystem node ID. |
| `p_cont_csum` | `String` | Pending content — checksum. |
| `p_cont_mtime` | `Integer` | Pending content — modification time (epoch). |
| `p_cont_size` | `Integer` | Pending content — file size in bytes. |
| `p_cont_timestamp` | `Integer` | Pending content — internal timestamp. |
| `pcr_reqno` | `Integer` | Peer content request sequence number. |
| `peer_commit_version` | `Integer` | Peer commit version for this entry. |
| `peer_nodeid` | `Integer` | Peer filesystem node ID. |
| `peer_rid` | `Integer` | Peer record ID for this entry. |
| `pp_cont_csum` | `String` | Peer pending content — checksum. |
| `pp_cont_mtime` | `Integer` | Peer pending content — modification time (epoch). |
| `pp_cont_size` | `Integer` | Peer pending content — file size in bytes. |
| `pp_cont_timestamp` | `Integer` | Peer pending content — internal timestamp. |
| `record_id` | `Integer` | Primary key (auto-increment). |
| `recursive_mtime` | `Integer` | Most recent modification time across all descendants (directories only). |
| `scn_completed` | `Integer` | Set to 1 when the scan of this directory entry has completed. |
| `scn_not_visited` | `Integer` | Set to 1 when the scanner has not yet visited this entry in the current scan pass. |
| `scn_required` | `Integer` | Set to 1 when a rescan of this entry is required. |
| `state` | `Integer` | Sync state of the entry.<br/><br/>\| Value \| Name              \|<br/>\|-------\|-------------------\|<br/>\| 0     \| Nil               \|<br/>\| 1–18  \| Pending (variant) \|<br/>\| 19    \| Syncd             \|<br/>\| 20    \| Error             \|<br/>\| 21    \| Conflict          \|<br/>\| 22    \| PotentialConflict \|<br/>\| 23–24 \| Pending (variant) \| |
| `tobe_deleted` | `Integer` | Set to 1 when the record is flagged for deletion (garbage collection pending). |
| `version` | `Integer` | Schema version field (not used). |

#### Sync log analysis: `logs`

The `logs` command reads the `async` log files of the local host and reports only the **notable** events, skipping the bulk of the log (synchronized files, transfers, periodic statistics):

- File conflicts and errors: a `SYNC FILE STOP` line with `status=CONFLICT` or `status=ERROR` (a conflict is reported until both copies are identical).
- Unsupported file-system events (`Unsupported file system event`).
- Session lifecycle: session `start`, `stop` and `idle`.
- Any `ERR`-level line (for example a connection or algorithm error).

```shell
ascli ... sync logs [<PATHS>...]
```

- `<PATHS>` - one or more `async` log files (`gzip` is supported), folders (only the `async*.log` files in them are read), or `-` for the standard input.
- When no path is given, the log at the default location of the local host is read: `~/Library/Logs/Aspera/async.log` on macOS, the `syslog` files on Linux and Unix (`async` logs to `syslog`); on Windows `async` logs in its own working folder, so a path must be given.

The result is a list with the fields: `time`, `level`, `session` (pair name), `kind`, `path`, `status` and `detail`. Filter it with the standard output options, for example to show only conflicts:

```shell
ascli config sync logs --out.select=@json:'{"kind":"file conflict"}'
```

> **Note:** as for any command that reads a local path chosen by the client, the paths are checked against the security level (option `security`): reading is refused at level `high` and limited to `allowed_paths` at level `medium` (see [Security Level](#security-level)).

### Hot folder

`ascli` does **not** have a standalone `hotfolder` command.
Instead, you create a Hot Folder by combining the upload or download commands with specific transfer-spec parameters and an OS scheduler (like `cron` or Task Scheduler).

#### Requirements

`ascli` may be used as a simple hot folder engine.
A hot folder is defined as a tool that:

- Locally (or remotely) detects new files in a top folder
- Sends detected files to a remote (respectively, local) repository
- Only sends new files, and does not re-send already sent files
- Optionally: sends only files that are not still **growing**
- Optionally: after transfer of files, deletes or moves to an archive

In addition: the detection should be made **continuously** or on specific time/date.

#### Setting up a hot folder

The general idea is to rely on:

- Existing `ascp` features for detection and transfer
- `ascli` configuration capabilities and server-side knowledge
- The OS scheduler for reliability and continuous operation

##### `ascp` features

Useful `ascp` features are available as arguments (see the `ascp` manual):

- Sending only **new** files
  - Option `-k 1,2,3` (`resume_policy`)
- Remove or move files after transfer:
  - `--remove-after-transfer` (`remove_after_transfer`)
  - `--move-after-transfer` (`move_after_transfer`)
  - `--remove-empty-directories` (`remove_empty_directories`)
- Send only files not modified since the last X seconds:
  - `--exclude-newer-than` (`exclude_newer_than`)
  - `--exclude-older-than` (`exclude_older_than`)
- Top level folder should not be created on destination
  - `--src-base` (`src_base`)

> [!NOTE]
> `ascli` takes transfer parameters exclusively as a [**transfer-spec**](#transfer-specification), with `ts` option.

> [!NOTE]
> Usual native `ascp` arguments are available as standard [**transfer-spec**](#transfer-specification) parameters, but not special or advanced options.

> [!TIP]
> Only for the [`direct`](#agent-direct) and [`transferd`](#agent-transfer-daemon) transfer agents (not others, like connect or node), native `ascp` arguments can be provided with parameter `ascp_args` of option `transfer`.

##### Server side and configuration

Virtually any transfer on a **repository** on a regular basis might emulate a hot folder.

> [!NOTE]
> File detection is not based on events (`inotify`, and so on), but on a simple folder scan on source side.

> [!TIP]
> Options may be saved in an [Option Preset](#option-preset) and used with `-P`.

##### Scheduling

Once `ascli` command line arguments are defined, run the command using the OS native scheduler, for example, every minute or every 5 minutes.
See [Scheduler](#scheduler) (and option [`lock`](#option-lock)).

#### Example: Upload hot folder

```shell
ascli server upload source_hot --to-folder=/Upload/target_hot --lock.port=12345 --ts=@json:'{"remove_after_transfer":true,"remove_empty_directories":true,"exclude_newer_than":-8,"src_base":"source_hot"}'
```

The local folder (here, relative path: `source_hot`) is sent (upload) to an Aspera server.
Source files are deleted after transfer.
Growing files will be sent only once they do not grow anymore (based on an 8-second cool-off period).
If a transfer takes more than the execution period, then the subsequent execution is skipped (option `lock`) preventing multiple concurrent runs.

#### Example: Unidirectional synchronization (upload) to server

```shell
ascli server upload source_sync --to-folder=/Upload/target_sync --lock.port=12345 --ts=@json:'{"resume_policy":"sparse_csum","exclude_newer_than":-8,"src_base":"source_sync"}'
```

This can also be used with other folder-based applications: Aspera on Cloud, Shares, Node.

#### Example: Unidirectional synchronization (download) from Aspera on Cloud Files

```shell
ascli aoc files download . --to-folder=. --lock.port=12345 --progress-bar=no --out.level=data --ts=@json:'{"resume_policy":"sparse_csum","target_rate_kbps":50000,"exclude_newer_than":-8,"delete_before_transfer":true}'
```

> [!NOTE]
> Option `delete_before_transfer` will delete files locally, if they are not present on remote side.

> [!NOTE]
> Options `progress_bar` and `--out.level` limit output for headless operation (for example, a cron job).

### Health check and Nagios

Most plugins provide a `health` command that checks the health status of the application.
Example:

```shell
ascli console health
```

```text
╭────────┬─────────────┬────────────╮
│ status │ component   │ message    │
╞════════╪═════════════╪════════════╡
│ ok     │ console api │ accessible │
╰────────┴─────────────┴────────────╯
```

Typically, the health check uses the REST API of the application, with the following exception: the `server` plugin checks health by issuing a transfer to the server (`server health transfer`).

`ascli` can be called by Nagios to check the health status of an Aspera server.
The output can be made compatible with Nagios with option `--format=nagios`:

```shell
ascli server health transfer --to-folder=/Upload --format=nagios --progress-bar=no
```

```text
OK - [transfer:ok]
```

### SMTP for email notifications

`ascli` can send emails.
To do so, set up the SMTP configuration with option `smtp`.

The `smtp` option is a `Hash` ([Extended Value](#extended-value-syntax)) with the following fields:

| Field | Type | Description |
| ----------------- | ------------ | -------------------------------------------------------------------------------- |
| `auth` | `Enum[String]` | Login method of `username` on the SMTP server: with `password`, or with an OAuth token for `xoauth2` (see `oauth`).<br/>Allowed values: `login`, `plain`, `cram_md5`, `xoauth2`.<br/>Default: `login`. |
| `domain` | `String` | Email domain of the user. Defaults to the domain part of `from_email`.<br/>Example: `gmail.com`. |
| `from_email` | `String` | Sender address (used in `From:` header and as reply-to). Defaults to `username` when defined.<br/>Example: `johnny@example.com`. |
| `from_name` | `String` | Display name of the sender. Defaults to the local-part of `from_email`.<br/>Example: `John Wayne`. |
| `oauth` | `Hash` | For `auth` `xoauth2`: parameters of the OAuth token creator, `grant_method` (e.g. `generic`, `jwt`) and its parameters (e.g. `base_url`, `grant_type`, `auth`, `params` for `generic`, `payload`, `max_lifetime_sec` for `jwt`). |
| `oauth.private_key` | `String` | For `grant_method` `jwt`: private key, PEM format: the value, or `@file:<path>`. |
| `password` | `String` | Password for the above `username`.<br/>Example: `<PASSWORD>`. |
| `port` | `Integer` | Port for the SMTP service.<br/>Defaults: `587` (TLS), `465` (SSL), `25` (plain).<br/>Example: `587`. |
| `server` | `String` | SMTP server address.<br/>Required.<br/>Example: `smtp.gmail.com`. |
| `ssl` | `Bool` | Enable `TLS/SSL` (port 465).<br/>Default: `false`. |
| `tls` | `Bool` | Enable `STARTTLS` (port 587).<br/>Default: `true`. |
| `username` | `String` | User to authenticate on the SMTP server. Leave empty for open (unauthenticated) relay.<br/>Example: `john@example.com`. |

#### Login methods

Without `username`, no login is done (e.g. an SMTP relay that accepts the IP address of the sender).

With `username`, the login method is given by `auth`:

- `login` (default), `plain`, `cram_md5`: login with `password`.
- `xoauth2`: login with an OAuth token instead of a password.
  `oauth` gives the parameters to get the token: `grant_method` (e.g. `generic`) and the parameters of this method (e.g. `base_url`, `grant_type`, `auth`, `params`).
  With `generic`, the client authenticates with HTTP Basic (`auth`), or, if the server requires it, in the body of the request: `client_id` and `client_secret` in `params`, without `auth`.
  The key `auth` of `oauth` is the authentication to the token endpoint (e.g. HTTP Basic with the client ID and secret), not the login method on the SMTP server.
  The token is cached (option `cache_tokens`) for the sender and the client, and renewed when it expires.
  If the SMTP server refuses the token, a new token is obtained, and the login is tried once more.

#### Example of configuration: Gmail

With a Google account with 2-Step Verification, create an app password (Google Account, Security, App passwords), and use it as `password`:

```shell
ascli config preset set smtp_google server smtp.gmail.com
ascli config preset set smtp_google username john@gmail.com
ascli config preset set smtp_google password <APP_PASSWORD>
```

or

```shell
ascli config preset set smtp_google @json:'{"server":"smtp.gmail.com","username":"john@gmail.com","password":"<APP_PASSWORD>"}'
```

or

```shell
ascli config preset set smtp_google @: server=smtp.gmail.com username=john@gmail.com password=<APP_PASSWORD>
```

#### Example of configuration: Google Workspace

With Google Workspace, a service account can send emails on behalf of a user of the domain, without the password of the user: `xoauth2`, with a token obtained with a JWT signed with the private key of the service account (`grant_method` `jwt`).
Google refuses a JWT valid more than one hour: set `max_lifetime_sec` to `3600`.

```shell
ascli config preset set smtp_workspace @json:'{
  "server": "smtp.gmail.com",
  "username": "<SENDER_EMAIL>",
  "auth": "xoauth2",
  "oauth": {
    "grant_method": "jwt",
    "base_url": "https://oauth2.googleapis.com",
    "private_key": "@file:<PRIVATE_KEY_FILE>",
    "max_lifetime_sec": 3600,
    "payload": {
      "iss": "<SERVICE_ACCOUNT_EMAIL>",
      "sub": "<SENDER_EMAIL>",
      "scope": "https://mail.google.com/",
      "aud": "https://oauth2.googleapis.com/token"
    }
  }
}'
```

`private_key` is the private key in PEM format: the value, or `@file:<PATH>` to read it from a file (only `@file:` is supported in this key).
It is refused at [Security Level](#security-level) `medium` and `high`.

The administrators set up the service account once (see [Using OAuth 2.0 for Server to Server Applications](https://developers.google.com/identity/protocols/oauth2/service-account)):

1. In Google Cloud console: create a service account, and a key of type JSON for it.
   The key file gives the email of the service account (`client_email`) and the private key (`private_key`), extracted for instance with:

   ```shell
   jq -r .private_key <KEY_FILE>.json > <PRIVATE_KEY_FILE>
   ```

2. In the Admin console of Google Workspace: give the service account domain-wide delegation (Security, Access and data control, API controls), with its client ID and the scope `https://mail.google.com/`.

#### Example of configuration: Microsoft 365

Microsoft 365 turns off the login with a password (Basic authentication) for SMTP: by default from the end of January 2027, and for good later.
Use OAuth instead (`xoauth2`), with an application of Microsoft Entra ID that gets its token with its client ID and secret (grant type `client_credentials`):

```shell
ascli config preset set smtp_m365 @json:'{
  "server": "smtp.office365.com",
  "username": "<SENDER_EMAIL>",
  "auth": "xoauth2",
  "oauth": {
    "grant_method": "generic",
    "grant_type": "client_credentials",
    "base_url": "https://login.microsoftonline.com/<TENANT_ID>/oauth2/v2.0",
    "auth": {"type": "basic", "username": "<CLIENT_ID>", "password": "<CLIENT_SECRET>"},
    "params": {"scope": "https://outlook.office365.com/.default"}
  }
}'
```

The administrator of the tenant sets up the application and the mailbox of the sender once (see [Authenticate an SMTP connection with OAuth](https://learn.microsoft.com/en-us/exchange/client-developer/legacy-protocols/how-to-authenticate-an-imap-pop-smtp-application-by-using-oauth), the part about the client credentials grant flow):

1. In Microsoft Entra ID: register an application, create a client secret, add the API permission `SMTP.SendAsApp` (API `Office 365 Exchange Online`, application permission), and grant admin consent.
2. In Exchange Online PowerShell: register the service principal of the application, with the object ID of the enterprise application (not of the app registration), and give it access to the mailbox of the sender:

   ```powershell
   New-ServicePrincipal -AppId <CLIENT_ID> -ObjectId <OBJECT_ID>
   Add-MailboxPermission -Identity <SENDER_EMAIL> -User <SERVICE_PRINCIPAL_ID> -AccessRights FullAccess
   ```

3. Allow SMTP AUTH for the mailbox of the sender:

   ```powershell
   Set-CASMailbox -Identity <SENDER_EMAIL> -SmtpClientAuthenticationDisabled $false
   ```

Set this configuration as global default, for instance:

```shell
ascli config preset set cli_default smtp @val:@preset:smtp_google
ascli config preset set default config cli_default
```

#### Email templates

Sent emails are built using a template that uses the [`ERB`](https://www.tutorialspoint.com/ruby/eruby.htm) syntax.

The template is the full SMTP message, including headers.

The following variables are defined by default:

- `from_name`
- `from_email`
- `to`

Other variables are defined depending on context.

#### Test

Check settings with `smtp_settings` command.
Send test email with `email_test`.
With `xoauth2`, `smtp_settings` does not get a token: `email_test` checks the login.

```shell
ascli config smtp_settings --smtp=@preset:smtp_google
ascli config email_test --smtp=@preset:smtp_google --notify.to=sample.dest@example.com
```

> [!NOTE]
> Like other `Hash` options, a value of `smtp` given on the command line is merged with the one of the global default preset, if any: keys that it does not set (for example, `from_email` or `password`) come from the default.
> To test a configuration alone, skip the default presets with `-N`: `ascli -N config email_test --smtp=@preset:smtp_google ...`

#### Notifications for transfer status

An e-mail notification can be sent upon transfer success and failure (one email per transfer job, one job being possibly multi session, and possibly after retry).

To activate, set the recipient with option `notify`, key `to`, e.g. `--notify.to=<EMAIL>`.

A default e-mail template is used, but it can be overridden with `notify.template`.

| Field | Type | Description |
| -------- | ------ | -------------------------------------------------------------------------------- |
| `template` | `String` | ERB template of the email, with its headers, instead of the default template of the command. Use `@file:` to read it from a file. |
| `to` | `String` | Recipient of notifications. Notifications are sent only when it is set. |

Options `notify_to` and `notify_template` are deprecated: use `notify.to` and `notify.template`.

The environment provided contains the following additional variables:

- `subject` : a default subject including transfer status
- `status` : global status of transfer
- `ts` : the [**transfer-spec**](#transfer-specification) used for the transfer
- `from_email` : email of sender (from `smtp` configuration)
- `from_name` : name of sender (from `smtp` configuration)
- `to` : recipient of the email (from `notify.to`)

Example of template:

```text
From: <%=from_name%> <<%=from_email%>>
To: <<%=to%>>
Subject: <%=subject%>

Transfer is: <%=status%>
```

### Tool: `asession`

This gem comes with a second executable tool providing a simplified standardized interface to start a FASP session: `asession`.

It aims at simplifying the startup of a FASP session from a programmatic standpoint as formatting a [**transfer-spec**](#transfer-specification) is:

- Common to Aspera Node API (HTTP POST /ops/transfer)
- Common to Aspera Connect API (browser JavaScript `startTransfer`)
- Generated by using any third-party language-specific JSON library

Ideally, IBM will integrate this directly into `ascp`, making this tool redundant.

Integration with any language is possible, provided that the language can spawn a subprocess, write to its STDIN, read from STDOUT, and generate and parse JSON.

`asession` expects a single argument: a session specification that contains parameters and a [**transfer-spec**](#transfer-specification).

If no argument is provided, it assumes a value of: `@json:@stdin:`, that is, JSON on stdin.

> [!NOTE]
> If JSON is the format, specify `@json:` to tell `asession` to decode the `Hash` using JSON syntax.

During execution, it generates all low level events, one per line, in JSON format on stdout.

Top level parameters supported by `asession`:

| Parameter          | Description                                                            |
|--------------------|------------------------------------------------------------------------|
| `spec`             | The [**transfer-spec**](#transfer-specification)                       |
| `agent`            | Same parameters as `transfer` option for agent `direct`                |
| `loglevel`         | Log level of `asession`                                                |
| `file_list_folder` | The folder used to store (for garbage collection) generated file lists.<br/>Default: `[system tmp folder]/[username]_asession_filelists` |

#### Comparison of interfaces

| Feature/Tool | Transfer Daemon | FASPManager | `ascp` | `asession` |
|------------|-------------|-------------|-------------|-------------|
| status | Supported | Deprecated | Supported | Deprecated |
| language integration | Many | C/C++<br/>C#/.net<br/>Go<br/>Python<br/>java<br/> | Any | Any |
| required additional components to `ascp` | Daemon | Library<br/>(+headers) | - | Ruby<br/>Aspera gem |
| startup | Daemon | API | Command line arguments | JSON on stdin<br/>(standard APIs:<br/>JSON.generate<br/>Process.spawn) |
| events | Poll | Callback | Possibility to open management port<br/>and proprietary text syntax | JSON on stdout |
| platforms | Like `ascp` and `transferd` | Like `ascp` and lib (if compiled) | Any with `ascp` | Any with Ruby and `ascp` |

#### Simple session

Create a file `session.json` with:

```json
{"remote_host":"demo.asperasoft.com","remote_user":"asperaweb","ssh_port":33001,"remote_password":"<PASSWORD>","direction":"receive","destination_root":"./test.dir","paths":[{"source":"/aspera-test-dir-tiny/200KB.1"}],"resume_level":"none"}
```

Then start the session:

```shell
asession < session.json
```

#### Asynchronous commands and Persistent session

`asession` also supports asynchronous commands (on the management port).
Instead of the traditional text protocol as described in `ascp` manual, the format for commands is: one single line per command, formatted in JSON, where parameters shall be **snake** style, for example: `LongParameter` &rarr; `long_parameter`

This is particularly useful for a persistent session (with the [**transfer-spec**](#transfer-specification) parameter: `"keepalive":true`)

```text
asession
{"remote_host":"demo.asperasoft.com","ssh_port":33001,"remote_user":"asperaweb","remote_password":"<PASSWORD>","direction":"receive","destination_root":".","keepalive":true,"resume_level":"none"}
{"type":"START","source":"/aspera-test-dir-tiny/200KB.2"}
{"type":"DONE"}
```

(events from FASP are not shown in above example.
They would appear after each command)

#### Help

```shell
asession -h
USAGE
    asession
    asession -h|--help
    asession [<session spec extended value>]
    
    If no argument is provided, default will be used: @json:@stdin
    -h, --help display this message
    <session spec extended value> a dictionary (Hash)
    The value can be either:
       the JSON description itself, e.g. @json:'{"xx":"yy",...}'
       @json:@stdin, if the JSON is provided from stdin
       @json:@file:<path>, if the JSON is provided from a file
    The following keys are recognized in session spec:
       spec : mandatory, contains the transfer spec
       loglevel : modify log level (to stderr)
       agent : modify transfer agent parameters, e.g. ascp_args
       file_list_folder : location of temporary files
       sdk : location of SDK (ascp)
    Asynchronous commands can be provided on STDIN, examples:
       {"type":"START","source":"/aspera-test-dir-tiny/200KB.2"}
       {"type":"START","source":"xx","destination":"yy"}
       {"type":"DONE"}
EXAMPLES
    asession @json:'{"spec":{"remote_host":"demo.asperasoft.com","remote_user":"asperaweb","ssh_port":33001,"remote_password":"<PASSWORD>","direction":"receive","destination_root":"./test.dir","paths":[{"source":"/aspera-test-dir-tiny/200KB.1"}]}}'
    echo '{"spec":{"remote_host":...}}'|asession @json:@stdin:

```

### Ruby Module: `Aspera`

Main components:

- `Aspera` generic classes for REST and OAuth
- `Aspera::Plugins::Direct::Agent`: Starting and monitoring transfers using `ascp`.
- `Aspera::Plugins::<Name>`: the code of each product (bundle `lib/aspera/plugins/<name>/`): `Api` (client of the product API, e.g. `Aspera::Plugins::Node::Api`), `Agent`, `Commands`. The files other than `commands.rb` do not use the command line: `require 'aspera/plugins/<name>/api'`.
- `Aspera::Agent::Factory.instance.create(<AGENT>, <OPTIONS>)`: creates a transfer agent by its name (`direct`, `node`, ...).
- `Aspera::Cli`: `ascli`.

Working examples can be found in repo: <https://github.com/laurent-martin/aspera-api-examples> in Ruby examples.

## Common problems

`ascli` detects common problems and provides hints to solve them.

### Error: "Remote host is not who we expected"

Cause: `ascp` >= 4.x checks fingerprint of the highest server host key, including ECDSA.
`ascp` < 4.0 (3.9.6 and earlier) supports only RSA (and ignores ECDSA presented by the server).
`aspera.conf` supports a single fingerprint.

Workaround on client side: To ignore the certificate (SSH fingerprint) add option on client side (this option can also be added permanently to the configuration file):

```shell
--ts=@json:'{"sshfp":null}'
```

Workaround on server side: Either remove the fingerprint from `aspera.conf`, or keep only RSA host keys in `sshd_config`.

References: ES-1944 in the release notes of 4.1, and the [HSTS admin manual section "Configuring Transfer Server Authentication With a Host-Key Fingerprint"](https://www.ibm.com/docs/en/ahts/4.2?topic=upgrades-configuring-ssh-server).

### Error: "can't find header files for ruby"

Some Ruby gems dependencies require compilation of native parts (C).
This also requires Ruby header files.
If Ruby was installed as a Linux package, then also install the Ruby development package:
`ruby-dev` or `ruby-devel`, depending on distribution.

### Private key type: `ed25519`

Keys of type `ed25519` and keys in the OpenSSH format are supported by `net-ssh` using the Ruby `openssl` gem (>= 3.2.0): the `ed25519` gem is not needed.
Only OpenSSH private keys protected by a passphrase require the `bcrypt_pbkdf` gem, which requires compilation of native code:

```shell
gem install bcrypt_pbkdf
```

If the gem is missing, then loading such a key fails with an error mentioning `bcrypt_pbkdf`.

If the OpenSSL backend does not support Ed25519, then the following message is displayed:

```text
OpenSSH keys only supported if ED25519 is available (NotImplementedError)
net-ssh requires openssl >= 3.2.0 and a crypto backend with Ed25519 enabled for ed25519 support.
```

To ignore the `ed25519` keys of the default identities (`~/.ssh/id_ed25519`), set env var `ASCLI_ENABLE_ED25519` to `false`.

In addition, if **JRuby** is used, host keys of type: `ecdsa-sha2` and `ecdh-sha2` are also deactivated by default.
To activate, set env var `ASCLI_ENABLE_ECDSHA2` to `true`.

### JRuby: `net-ssh`: Unsupported algorithm

JRuby may not implement all the algorithms supported by OpenSSH.

Add the following to option `ssh`:

```json
{"host_key":["rsa-sha2-512","rsa-sha2-256"],"kex":["curve25519-sha256","diffie-hellman-group14-sha256"],"encryption": ["aes256-ctr", "aes192-ctr", "aes128-ctr"]}
```

For example:

```shell
--ssh=@json:'{"host_key":["rsa-sha2-512","rsa-sha2-256"],"kex":["curve25519-sha256","diffie-hellman-group14-sha256"],"encryption": ["aes256-ctr", "aes192-ctr", "aes128-ctr"]}'
```

### Error: "SSL_read: unexpected eof while reading"

Newer OpenSSL libraries expect a clean SSL close.
To deactivate this error, enable option `IGNORE_UNEXPECTED_EOF` in key `ssl_options` of option `http`.

```shell
--http.ssl_options=@list:,IGNORE_UNEXPECTED_EOF
```

### Error: `ascp`: `/lib64/libc.so.6`: version `GLIBC_2.28` not found

This happens on Linux x86 if you try to install `transferd` on a Linux version too old to support a newer `ascp` executable.

Workaround: Install an older version of `transferd`:

```shell
ascli transferd install 1.1.2
```

See [Single file executable](#single-file-executable).

### Error: Cannot rename partial file

This is an error coming from `ascp` when it is configured to use a partial file name, and at the end of the transfer, the partial file, now complete, does not exist anymore.

This often happens when two transfers start in parallel for the same file:

- Session 1 starts for file1, it creates file: file1.partial and fills it.
- Session 2 starts for file1 (same), it creates file: file1.partial and fills it.
- Session 1 finishes, and renames file1.partial to file1.
- Session 2 finishes, and tries to rename file1.partial to file1, but it fails as it does not exist anymore...

By default, `ascli` creates a configuration file `~/.aspera/sdk/aspera.conf` like this:

```xml
<?xml version='1.0' encoding='UTF-8'?>
<CONF version="2">
<default>
    <file_system>
        <resume_suffix>.aspera-ckpt</resume_suffix>
        <partial_file_suffix>.partial</partial_file_suffix>
    </file_system>
</default>
</CONF>
```

In container, this is located in `/ibm_aspera`.

One possibility to avoid that error is to disable partial filename suffix... But that only hides the problem.

For example, when using the container, override that file with a volume and remove the line for extension.
Another possibility is to add this option: `--transfer=@json:'{"ascp_args":["--partial-file-suffix="]}'` : this overrides the value in config file.

> [!NOTE]
> If one relies on `--lock.port` when using containers to avoid parallel transfers in a cron job, this may be the cause, as `lock.port` does not lock across containers.
> Use `--lock.file` instead, with a file in a volume shared by the containers (see [Option: `lock`](#option-lock)).

## Security and Trust

This section is for security and compliance reviewers who evaluate `ascli` before its use in an organization.
It summarizes how `ascli` protects credentials, communications and the system that runs it, and how the project is developed and released.
The detailed reasoning is in the [Security Assurance Case](ASSURANCE_CASE.md).

### Protection by area

| Area | How `ascli` protects it | Details |
| ---- | ------------------------ | ------- |
| Credentials | Secret values are hidden in logs, results and error messages. Secrets can be kept in a vault instead of the configuration file: encrypted file, HashiCorp Vault, OpenBao, AWS Secrets Manager, Azure Key Vault, CyberArk, Keeper, 1Password, KeePass, macOS keychain, Windows Credential Manager, Linux Secret Service. The configuration folder is readable only by the current user. | [Secret Vault](#secret-vault) |
| Communications | API calls use HTTPS, and the certificate of the server is verified by default (disabled only with `--tls.insecure=yes`). | [SSL CA certificate bundle](#configuring-the-ssl-ca-certificate-bundle) |
| File transfers | Transfers use the IBM Aspera transfer engine (`ascp`), with the encryption in transit and at rest defined by the server and the transfer specification. | [Transfer Specification](#transfer-specification) |
| Execution by a client that is not fully trusted (AI assistant, program that builds commands) | A security level restricts what commands can do: reading local files, executing code, writing files. The MCP server uses level `high` by default, and the client cannot change it. | [Security Level](#security-level) |
| AI assistants (MCP server) | The AI client cannot execute code, cannot write files outside the folders that the user allows, and never sees secrets. Over HTTP, a token is mandatory when the server is not on the loopback address, and OAuth 2.0 with PKCE is supported. | [MCP server security](#security) |
| Local web servers (login, MCP over HTTP) | They listen on the loopback address by default, with authentication and protection against cross-site requests. | [Web service](#web-service) |
| Usage data | `ascli` sends no usage data (no telemetry). It connects to the servers given in commands and presets, and to public IBM and GitHub locations only for the commands that download from them (for example `transferd install`, development guides). Every 7 days by default, it checks RubyGems for a new version (option `version_check_days`, `0` to disable). | [Configuration](#plugin-config-configuration) |

### Supply chain

- The gem is signed: its signature can be verified at installation, see [Verifying gem installation signature](#verifying-gem-installation-signature).
- Publishing the gem on RubyGems requires multi-factor authentication.
- Release packages (gem, single executable, portable packages, container image) are built by GitHub Actions from the repository.
- Dependencies are gems, updated with Renovate.
- The source code is analyzed by CodeQL and RuboCop in continuous integration, and tested by unit and integration tests, including tests of the security levels (coverage is shown in the README badge).

### Project practices

- Open source, Apache 2.0 license, developed in the [IBM GitHub organization](https://github.com/IBM/aspera-cli).
- [OpenSSF Best Practices](https://www.bestpractices.dev/projects/5861): silver badge.
- Vulnerabilities are reported and handled as described in [SECURITY.md](../SECURITY.md).
- Roles, decisions and continuity of the project: [GOVERNANCE.md](../GOVERNANCE.md).
- Structure of the code: [ARCHITECTURE.md](ARCHITECTURE.md).

## About

### Hootput, the mascot

![Hootput the Owl](art/mascot.svg)

Hootput lives in the terminal, watching over every command with wide, unblinking eyes.
Known for concise output and sharp insight, this owl thrives where others get lost in the dark.
It doesn't chatter; it hoots: clear, precise, and always on time.

Like `ascli`, Hootput is built for action: launching transfers, parsing options, and navigating APIs without hesitation.
Light on feathers but heavy on wisdom, it turns complexity into simple one-liners.
When you hear Hootput's call, you know your data is already in flight.

### History

When I joined Aspera, there was only one CLI: `ascp`, the implementation of the FASP protocol, but there was no CLI to access the various existing products (Server, Faspex, Shares).
At some point, Serban (founder) provided a shell script able to create a Faspex package using the Faspex REST API.
Since all products relate to file transfers using FASP (`ascp`), I thought it would be interesting to have a unified CLI for FASP transfers.
Also, because `ascp` already existed, I conceived an extended tool: `eascp.pl`, which accepted all `ascp` options for transfers but was also able to transfer to Faspex and Shares (the destination was a kind of URI for the applications).

There were a few pitfalls:

- `eascp.pl` was written in the aging `perl` language, while most Aspera web application products (other than the Transfer Server) are written in `ruby`.
- It was only for transfers and was not able to call other product APIs.

So, it evolved into `ascli`:

- Portable: works on platforms supporting `ruby` (and `ascp`)
- Easy to install with the `gem` utility
- Supports transfers with multiple [Transfer Agents](#transfer-clients-agents); this is why transfer parameters moved from the `ascp` command line to the [**transfer-spec**](#transfer-specification) (more reliable, more standard)
- `ruby` is consistent with other Aspera products

Over time, a supported command-line tool `aspera` was developed in C++ and later deprecated.
It had the advantage of being relatively easy to install as a single executable (still using `ascp`), but it was too limited in scope and lacked many of the features of this CLI.

Enjoy a coffee on me:

```shell
ascli config coffee
ascli config coffee --ui=text
ascli config coffee --ui=text --out.img.text=true
```

### References

Ruby gem: [https://rubygems.org/gems/aspera-cli](https://rubygems.org/gems/aspera-cli)

Ruby Doc: [https://ibm.biz/ascli-doc](https://ibm.biz/ascli-doc)

[Aspera APIs on IBM developer](https://developer.ibm.com/apis/catalog/?search=aspera)
