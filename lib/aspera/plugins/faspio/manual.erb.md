## Plugin: `faspio`: Faspio Gateway

IBM Aspera faspio Gateway is a high-performance proxy that bridges traditional TCP/UDP applications with the Aspera FASP protocol, enabling secure, ultra-fast transfers over any network, even with high latency or packet loss.
It integrates seamlessly into existing workflows and supports use cases such as server-to-server transfers, database replication, and messaging systems.
Using <%=tool%>, you can remotely create and manage bridges on faspio Gateway, simplifying configuration and automation.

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
<%=cmd%> config wizard @: url=http://127.0.0.1:8080 plugin=faspio
```

Without the wizard:

```shell
<%=cmd%> config preset set <%=ph :faspio_preset%> @: url=https://faspio.example.com:8080 auth=basic username=<%=ph :username%> password=<%=ph :password%>
<%=cmd%> config preset set default faspio <%=ph :faspio_preset%>
```

With `auth=jwt`, <%=tool%> signs a request with the private key, and the gateway gives a token:

- [Generate a private key](#private-key), and place its public key on the gateway: `jwt_verification_key` in section `[admin.oauth2]` of `gateway.toml`.
- The gateway signs its tokens with another private key: `jwt_signing_key` in the same section, where `jwt_grant_enabled` shall be `true`.
- Set `client_id` to the same value in `gateway.toml` and in <%=tool%>.

```shell
<%=cmd%> config preset set <%=ph :faspio_preset%> @: url=https://faspio.example.com:8080 auth=jwt client_id=<%=ph :client_id%> private_key=@file:.../path/to/key.pem
```

### Faspio Gateway: Manage bridges

```shell
<%=cmd%> faspio bridges list
<%=cmd%> faspio bridges show %name:db
```

A bridge is identified by its `id` or its name (`%name:<%=ph :name%>`).
Prefer the name in scripts, and give a different name to each bridge: the gateway chooses the `id`, and it can change when the gateway restarts.
Field `source` is `static` for a bridge of `gateway.toml`, and `dynamic` for a bridge created with the API.

For example, forward the connections to local TCP port `3000` with FASP to the gateway `gw2.example.com`:

```shell
<%=cmd%> faspio bridges create @json:'{"name":"db","local":{"protocol":"tcp","bind_address":"127.0.0.1","port":"3000","tls_enabled":false},"forward":{"protocol":"fasp","host":["gw2.example.com"],"port":"3994","tls_enabled":false}}'
```

- `local`: where the gateway listens. With `bind_address` `127.0.0.1`, only applications on the same system can connect, `0.0.0.0` listens on all interfaces.
- `forward`: where the gateway connects. If `host` has several addresses, the next ones are used when the first one cannot be reached.
- `port`: a text, with one port (`"3000"`) or a range (`"3000-3003"`).
- `tls_enabled` protects the connection with TLS. For `local`, the certificate is configured in `gateway.toml`.

All these fields are required. `faspio bridges create help` displays the description of each field.

The bridge starts at once, and still exists after a restart of the gateway.
To stop and delete it:

```shell
<%=cmd%> faspio bridges delete %name:db
```

### Faspio Gateway: Monitor

```shell
<%=cmd%> faspio health
<%=cmd%> faspio metrics
```

- `health` displays `ok` if the gateway answers. The gateway does not check the credentials for this request: to check them, use `bridges list`.
  See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.
- `metrics` displays the metrics of the bridges in Prometheus format, if `prometheus_enabled = true` in `gateway.toml`.

### Faspio Gateway: Limits

- A bridge cannot be modified: delete it, then create it again.
- A static bridge can be listed and shown, but not deleted: change `gateway.toml` on the gateway.
- Other settings of `gateway.toml` (authentication, certificates, metrics) cannot be read or changed with the API.

<%=include_commands_for_plugin(:faspio)%>

