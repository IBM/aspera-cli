## Plugin: `transferd`: Transfer Daemon

Plugin `transferd` installs the IBM Aspera Transfer Daemon (`transferd`, which includes `ascp`) and runs it as a system service.
See [Installing `ascp` through `transferd`](#installing-ascp-through-transferd) and [Transfer Daemon as a system service](#transfer-daemon-as-a-system-service).

### Download the complete SDK

Command `install` extracts only the files that <%=tool%> needs to execute transfers, in a single folder.
To develop an application with the Transfer Daemon, command `download` extracts the complete SDK with its folders: `api` (`transferd.proto` and stub code), `etc` (sample configuration), `bin`, `lib` and `sbin` (executables):

```bash
<%=cmd%> transferd download --to-folder=<%=ph :path%>
```

- The folder of option `to_folder` (default: the current folder) must be new or empty, else the command gives an error.
- The version is an optional argument, as for `install`: a version of `transferd list`, or `LATEST`.
  By default, it is the version tested with this release of <%=tool%>.
- Option `sdk.url` gives the archive to use, as for `install`, e.g. a local file.
- The SDK used by <%=tool%> (option `sdk.folder`) is not changed.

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
<%=cmd%> transferd info --url=127.0.0.1:55002 --api-key=@vault:transferd.api_key
```

Command `stop` stops a daemon that a transfer left running (parameter `stop` set to `false`, see [Agent: Transfer Daemon](#agent-transfer-daemon)), and deletes its files.
It finds the daemon by its endpoint, as the client commands: option `url`, else key `url` of option `--transfer`.
It does not need the gem `grpc`, nor the API key.
A daemon started otherwise (e.g. with `transferd service install`, or by another application) is not stopped: this command gives an error.

```bash
<%=cmd%> transferd stop --url=127.0.0.1:55002
```

> [!NOTE]
> Commands `config transferd ...` and `config ascp install` are deprecated aliases of `transferd ...` and `transferd install`.

<%=include_commands_for_plugin(:transferd)%>

