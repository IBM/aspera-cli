# Roadmap

Direction of `ascli`, from December 2026: medium term (about six months) and long term (one to two years).
The changes of each version are in [CHANGELOG.md](CHANGELOG.md); the detailed list of tasks is kept by the maintainer.
Suggestions are welcome as [GitHub issues](https://github.com/IBM/aspera-cli/issues).

## Medium term

- **Command line usability**: a description for every command and argument in `--help`; options attached to the commands that use them, with a help limited to the command; output consistent with the manual; better shell completion.
- **Aspera on Cloud administration**: the remaining administration resources and their actions (distribution lists, integration profiles, email templates, join requests of shared inboxes, invitations, rules of network policies), described in the OpenAPI description, so that `help` shows their fields.
- **Email notifications**: OAuth 2 login to SMTP servers, needed for Microsoft 365, where password login ends.
- **Operations**: a lock that also works across containers (lock file); control of the Transfer Daemon started by `ascli` (stop, cleanup of its files) and of asynchronous transfer jobs; Transfer Daemon as a system service.
- **MCP server security**: the remaining checks of credentials and endpoints at security levels `medium` and `high`; limits of the local web servers.
- **Diagnosis of transfers**: more diagnostics of `ascp` logs, with recommendations; improvements of the logs of `ascli`.
- **Quality**: unit tests without server for every plugin and secret store; tests on Windows; test coverage measured in CI; verified downloads in the build; software bill of materials and provenance of the releases.
- **Documentation of plugins**: the same commands for every plugin, built-in or external, installed or still in a market: its documentation (`README.md` of the bundle, or its section of the manual), table of contents and sections, a reference of its commands and options generated from their declaration, and its agent skill (`SKILL.md`). A bundle provides plain Markdown files, read without running its code, optionally generated at build time from ERB templates, with helpers of the plugin API (e.g. reference of the commands, version).
- **Documentation**: complete sections for Console, Shares, HTTP Gateway, faspio Gateway and Faspex 4; getting started guides for administrators, developers and AI agents.

## Long term

- **AI agents without secrets**: credentials that neither the MCP server nor the AI client see: login of the user through the AI client, signing keys used inside a vault, tokens obtained on behalf of the user.
- **Configuration of transfer servers**: read and modify `aspera.conf` with structured values, validated and documented by its schema, as a base for a REST API.
- **Plugin framework**: a framework independent of Aspera products, where external plugins bring their own commands, transfer agents, schemas and documentation.
- **API coverage kept up to date**: new APIs of the products detected from their OpenAPI descriptions.
- **Standard libraries**: evaluate standard gems where they fit (OAuth 2 client), and HTTP/2.

## Not planned

- A graphical user interface: `ascli` is a command line tool and an MCP server.
- A replacement of the FASP transfer engine (`ascp`, Transfer Daemon) or of the Aspera applications: `ascli` uses them.
- Support of the Aspera products themselves: a problem of a product is for IBM support (see [BUGS.md](BUGS.md)).
