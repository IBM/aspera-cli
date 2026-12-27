## Plugin: `httpgw`: HTTP Gateway

The IBM Aspera HTTP Gateway receives and sends files over HTTPS on the client side, and uses FASP with the transfer server.
It is used when the client cannot use FASP: `ascp` cannot be installed, or the network blocks its ports.

This plugin only checks a gateway.
To **transfer files** through a gateway, use the command of the application (AoC, Faspex 5, Shares, Node...) with the transfer agent `httpgw`: see [Agent: HTTP Gateway](#agent-http-gateway).

### HTTP Gateway: Check a gateway

No authentication is needed, only the URL.
The scheme (`https`) and the path (`/aspera/http-gwy`) are added if they are missing:

```shell
<%=cmd%> httpgw health --url=https://gateway.example.com
<%=cmd%> httpgw info --url=https://gateway.example.com
```

- `health` reads the information of the gateway, and displays status `ok` or `critical` with the error: address, certificate, or not a gateway.
  See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.
- `info` displays this information, for example the `version`.

`health` does not check that the gateway can reach the transfer server: only a transfer shows it.

To save the URL, use the [wizard](#wizard):

```shell
<%=cmd%> config wizard @: url=https://gateway.example.com plugin=httpgw
```

> [!NOTE]
> This URL is used only by the commands of the plugin `httpgw`.
> The transfer agent uses the URL of option `transfer` (`--transfer.url`), or, with AoC and Faspex 5, the URL of the gateway configured in the application.

### HTTP Gateway: Transfer files

For example, upload a file to Shares, then download it, through a gateway:

```shell
<%=cmd%> shares files upload --to-folder=/share1 file1.pdf --transfer=httpgw --transfer.url=https://gateway.example.com
<%=cmd%> shares files download --to-folder=. /share1/file1.pdf --transfer=httpgw --transfer.url=https://gateway.example.com
```

Limits of transfers through a gateway:

- The application shall authorize the transfer with a token: transfers of plugin `server`, with an SSH user, are not possible.
- Several files, or a folder, are downloaded in one `.zip` file (parameters `zip_required` and `download_name` of the [agent](#agent-http-gateway)).
- The status of an [asynchronous transfer](#asynchronous-transfer-mode) is known only while the process of <%=tool%> runs, for example the MCP server.

<%=include_commands_for_plugin(:httpgw)%>

