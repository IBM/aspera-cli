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
<%=cmd%> config wizard @: url=https://shares.example.com plugin=shares
```

Without the wizard:

```shell
<%=cmd%> config preset set <%=ph :shares_preset%> @: url=https://shares.example.com username=<%=ph :username%> password=<%=ph :password%>
<%=cmd%> config preset set default shares <%=ph :shares_preset%>
```

Then check the server, and the access of the user:

```shell
<%=cmd%> shares health
<%=cmd%> shares share list
```

- `health` needs only `url`. It displays the version, the state of the Node API of Shares, of the license, and of each node (`critical` if a node is not active).
  See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.
- `share list` displays the shares that the user can access.

### Shares: Files and transfers

The first folder of a path is the name of a share: `/` lists the shares, `/share1/folder1` is a folder of share `share1`.

```shell
<%=cmd%> shares files browse /
<%=cmd%> shares files browse /share1 --query.recursive=true
<%=cmd%> shares files upload --to-folder=/share1/folder1 file1.pdf file2.pdf
<%=cmd%> shares files download --to-folder=. /share1/folder1/file1.pdf
<%=cmd%> shares files mkdir /share1/folder2
<%=cmd%> shares files rename /share1/folder1 file1.pdf file3.pdf
<%=cmd%> shares files delete /share1/folder1/file3.pdf
```

- The commands are those of plugin [`node`](#file-operations) (gen3): same arguments and same parameters of option `query`.
- The files are transferred directly with the node of the share, by the [transfer agent](#transfer-clients-agents): `ascp` by default.
  The system where <%=tool%> runs shall be able to connect to the node, not only to Shares, or use the [HTTP Gateway](#agent-http-gateway).
- `shares files sync` keeps a local folder and a folder of a share identical: see [IBM Aspera Sync](#ibm-aspera-sync).

```shell
<%=cmd%> shares files sync push /data/outbox --to-folder=/share1/inbox
```

### Shares: Administration

The commands `shares admin` need an administrator of Shares; some of them are also accepted for a user who manages shares (`manage_permission`).
The payload for creation is the same as for the API: parameters are provided as a positional `Hash`.
[`help`](#schema-discovery-with-help) in place of this argument displays its fields, for shares, local users and groups, and permissions: e.g. `shares admin share create help`.

An identifier can be replaced by a name: `%name:<%=ph :name%>` for a node, share or group, `%username:<%=ph :username%>` for a user (but not for a user in a group: `group ... users`).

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
<%=cmd%> shares admin node create @: name=node1 host=node1.example.com api_username=<%=ph :username%> api_password=<%=ph :password%>
<%=cmd%> shares admin share create @: node_id=1 name=test1 directory=test1 create_directory=true
<%=cmd%> shares admin share list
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
<%=cmd%> shares admin user local create @: username=jane email=jane@example.com first_name=Jane last_name=Doe send_welcome_email=true
<%=cmd%> shares admin group local create @: name=sales
<%=cmd%> shares admin user all list
<%=cmd%> shares admin user search list --query.name=jane
```

> [!NOTE]
> A local user has two identifiers: `id` for the commands `local`, and `user_id` for the commands `all` and for the permissions.
> Both are displayed by `user local list`. In `user all list`, the second one is `id`.

To add a local user to a local group, use `modify` with an empty `Hash`, with the identifier `id` of the user in `user local list`.
`delete` removes the user from the group, not from Shares.

```shell
<%=cmd%> shares admin group local users %name:sales modify <%=ph :local_user_id%> @json:{}
<%=cmd%> shares admin group local users %name:sales list
```

To add an LDAP or SAML user to a local group, use `group all users` in the same way, with the identifier of `user all list`.

`app_authorizations` gives access to the web application (`app_login`), to the API (`api_login`), and to the administration (`admin`):

```shell
<%=cmd%> shares admin user all app_authorizations %username:jane show
<%=cmd%> shares admin user all app_authorizations %username:jane modify @: admin=true
```

#### Shares: Permissions

Example: Create a share, grant access to a user and list user permissions on it.

```shell
<%=cmd%> shares admin share create @json:'{"node_id":1,"name":"test1","directory":"test1","create_directory":true}'

user_id=$(<%=cmd%> shares admin user all show %username:john@example.com --out.fields=id --out.level=data)

<%=cmd%> shares admin share user_permissions %name:test1 create @json:'{"user_id":'$user_id',"browse_permission":true,"download_permission":true,"upload_permission":true}'

<%=cmd%> shares admin share user_permissions %name:test1 list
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
new_user_id=$(<%=cmd%> shares admin user all show %username:jane@example.com --out.fields=id --out.level=data)
<%=cmd%> shares admin user all share_permissions %username:john@example.com list --out.format=json --out.level=data |
  jq -c '.[]' | while read -r permission; do
    <%=cmd%> shares admin share user_permissions "$(jq .share_id <<< "$permission")" create @json:"$(jq -c --argjson id "$new_user_id" '{user_id: $id} + with_entries(select(.key | endswith("_permission")))' <<< "$permission")"
  done
```

#### Shares: Transfer settings

`transfer_settings` sets the target rates, the maximum rates, the policies and the encryption, for all the users, for a group or for a user.
A setting of a user or group replaces the global one, and `delete` removes all the settings of this user or group:

```shell
<%=cmd%> shares admin transfer_settings show
<%=cmd%> shares admin transfer_settings modify @: upload_target_rate_cap='500 Mbps' starting_policy=fair
<%=cmd%> shares admin user all transfer_settings %username:jane modify @: upload_target_rate_cap='100 Mbps'
<%=cmd%> shares admin user all transfer_settings %username:jane delete
```

The other administration commands are `ldap_config` (LDAP directories), `smtp_server` (sending of emails), `directory` (list of the directories) and `authenticate` (check the password of a user, and optionally that it has a permission).

### Authentication of SAML users

By default, `shares` authenticates with `username` and `password`.
A user that has only a SAML identity (no local password) can authenticate with a web browser: `--auth=web`.

```shell
<%=cmd%> shares --url=https://shares.example.com --auth=web files browse /
```

Option `ui.web_auth` selects how the result of the login is received (see [Web login flow](#web-login-flow)):

- `port` (default): automatic when the browser runs on the same system as <%=tool%>.
  <%=tool%> listens on a local port (`--redirect-uri`, default: `http://localhost:12345`), opens the SAML login page of Shares (`/auth/saml`) in the browser with this URL in `RelayState`, and receives the OAuth tokens there.
  The host of `redirect_uri` shall be loopback: `localhost`, an address of `127.0.0.0/8`, or `[::1]`.
- `paste`: the browser may run on another system than <%=tool%> (for example, <%=tool%> runs on a server accessed with SSH), without tunnel.
  No local port is opened and `--redirect-uri` is not used.
  <%=tool%> generates a random `state` and opens the SAML login page with `RelayState` `aspera://device-code?state=<state>`.
  After login, Shares displays a code (a long text of letters, digits, `-` and `_`), and tells how long the code and the session token are valid. The user copies the code and pastes it in the prompt of <%=tool%> ([hidden](#hidden-input), as the code contains a token).
  The mark of the prompt becomes `✓` if the code is valid, else `✗`. A code that is not valid is asked again.
  If standard input is not a terminal, the code is read from it.
  <%=tool%> checks that the `state` of the code is the one it generated.
  The code is valid for **15 to 30 minutes** after its display: it is encrypted with a key derived from the `state` and from the current time in slots of 15 minutes (the previous and the next slot are also accepted).
  So the clocks of the Shares server and of the system that runs <%=tool%> shall be correct (less than 15 minutes apart), and the code shall be pasted soon after the login, otherwise <%=tool%> reports an expired code or a wrong clock, and the login shall be done again.
  The code is also protected against typing errors and modification.

The token is saved, and renewed with its refresh token: the browser is opened again only if this fails.
Shares gives a token and a refresh token that both expire after 24 hours: then a new login is needed, unless the token is refreshed before (see `token_refresh_max_age` in [HTTP socket parameters](#http-socket-parameters)).
For example, with `--http.token_refresh_max_age=12h` (or in the preset of Shares), a command executed between 12 and 24 hours after the last refresh refreshes the token: the session lasts as long as no more than 12 hours pass between two commands (24 hours minus `token_refresh_max_age`).
A higher value shortens this interval: with `24h` or more, the token is refreshed too late, when the refresh token has already expired.
The patch [`docs/shares/zz_oauth2_token_lifetimes.rb`](shares/zz_oauth2_token_lifetimes.rb) of the GitHub repository gives different lifetimes: 1 hour for the token, and 15 days for the refresh token, from the login or the last refresh (values set in the file).
<%=tool%> then refreshes the token when it expires: the session lasts as long as a command is executed at least once every 15 days, without `token_refresh_max_age`.
This patch is installed and removed like the patch below. It applies to all the OAuth clients of Shares: a client that does not refresh its token logs in again after 1 hour.
Option `username` is optional: with it, the token is saved for this user.

> [!IMPORTANT]
> Shares does not have the OAuth authorization code grant: both ways require a specific patch of Shares, which returns the tokens when `RelayState` is a loopback URL (`port`) or `aspera://device-code?state=<state>` (`paste`).
> The patch is the file [`docs/shares/zz_saml_cli_relay_state.rb`](shares/zz_saml_cli_relay_state.rb) of the GitHub repository.
> It is temporary code, provided until an equivalent function is officially released in Shares.
> It modifies no file of Shares: to install it, copy it to `<shares_rails_root>/config/initializers/` on the Shares server and restart Shares; to remove it, delete the file and restart Shares.
> With a Shares without the patch, <%=tool%> reports that no token was received.
> This feature works only with this patch: it is not a standard function of Shares, and it has not been validated on a released version of Shares yet.
> It may change with the final implementation in Shares: the `RelayState` values, the format of the code (and so its validity and its encryption) and the returned fields can differ, and <%=tool%> will then be adapted. Do not rely on the current format outside of <%=tool%>.
> The tokens given by Shares go through the browser (in the URL, or in the code): <%=tool%> immediately exchanges the refresh token for a new token, so that the tokens that were visible are not valid any more.

### Shares: Limits

- The API does not configure SAML, the license, the messages and the appearance: use the web interface of Shares.
- The API does not give the history of the transfers: use the web interface, or the [events of the node](#listing-transfer-events).
- For a user or group of any directory, `all` has no `create` nor `modify`: use the commands of its directory (`local`, `ldap`, `saml`).

<%=include_commands_for_plugin(:shares)%>

