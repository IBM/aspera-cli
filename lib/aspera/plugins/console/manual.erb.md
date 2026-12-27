## Plugin: `console`: IBM Aspera Console

IBM Aspera Console monitors and controls the transfers of all the transfer servers (nodes) that it manages.
With this plugin, <%=tool%> lists the transfers seen by Console, shows why one failed, pauses, resumes or reruns it, and submits new transfers between two endpoints known by Console.

The transfers are executed by the nodes: <%=tool%> only sends requests to the Console API, and files do not go through the system where <%=tool%> runs.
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
<%=cmd%> config wizard @: url=console.example.com plugin=console
```

Without the wizard:

```shell
<%=cmd%> config preset set <%=ph :console_preset%> @: url=https://console.example.com/aspera/console username=<%=ph :username%> password=<%=ph :password%>
<%=cmd%> config preset set default console <%=ph :console_preset%>
```

Then check the access:

```shell
<%=cmd%> console health
```

Two components are displayed: `console process` (Console is started, no authentication needed) and `console api` (the API accepts the user and password).
See [Health check and Nagios](#health-check-and-nagios) to use it in a monitoring tool.

### Console: List and filter transfers

```shell
<%=cmd%> console transfer current list
```

By default, it lists the transfers of the last 24 hours, and displays `id`, `contact`, `name` and `status`.
Other fields are displayed with option `--out.fields`, for example `error_description`, `source`, `destination`, `started_at`, `bytes_transferred` (`ALL` for all fields).

Query parameters `from` and `to` select another period, of at most 24 hours: for a longer time, execute the command once per day.
They also accept the syntax of [`@date:`](#dates), for example the last 2 hours, then a given day:

```shell
<%=cmd%> console transfer current list --query.from=now-2h
<%=cmd%> console transfer current list --query.from='2026-02-28 00:00:00' --query.to='2026-03-01 00:00:00'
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
<%=cmd%> console transfer current list --query.filter='(status eq error)and(transfer_name contain daily)' --out.fields=id,name,status,error_description
```

<%=tool%> converts `filter` to the parameters of the API: `filter1`, `comp1`, `val1`, `filter2`... These can also be given directly in option `query`.

Console applies `filter`, before it sends the result. To compute on the result, for example to count, use [`--out.query`](#option---outquery-jmespath-expression):

```shell
<%=cmd%> console transfer current list --out.query='length(@)'
```

### Console: Follow and control a transfer

The other commands take the `id` displayed by the list:

```shell
<%=cmd%> console transfer current show <%=ph :transfer_id%>
<%=cmd%> console transfer current files <%=ph :transfer_id%> --query.errors_only=true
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
<%=cmd%> console transfer current pause <%=ph :transfer_id%>
<%=cmd%> console transfer current change_rate <%=ph :transfer_id%> @json:'{"target_rate_kbps":"50000","min_rate_kbps":"0"}'
<%=cmd%> console transfer current change_policy <%=ph :transfer_id%> @: policy=Fair
```

If transfers wait in a queue of Console, `transfer queue <%=ph :queue_id%> list` displays them, the next one to start first, and `move_forwards` and `move_back` change the position of one of them.
The queues of a transfer (`queue_id`, position) are in field `queues` of `show`.

```shell
<%=cmd%> console transfer queue <%=ph :queue_id%> list
<%=cmd%> console transfer queue <%=ph :queue_id%> move_forwards <%=ph :transfer_id%>
```

### Console: Submit a transfer

A **simple transfer** goes from a source endpoint to a destination endpoint.
First get the identifiers of the endpoints, then submit:

```shell
<%=cmd%> console endpoint list
<%=cmd%> console transfer current submit @: name=daily source.endpoint_id=3 source.paths.0=/data/file1 destination.endpoint_id=4 destination.path=/in target_rate_kbps=100000
```

The result is the `id` of the new transfer: follow it with `transfer current show`.

If the endpoint has no saved credentials (`credential_type` in the list), add `password`, or `ssh_key_id` (one of `console ssh_key list`), to `source` or `destination`.
All the fields (rates, retries, encryption at rest, notifications, `scheduled_start`...) are displayed with [`help`](#schema-discovery-with-help):

```shell
<%=cmd%> console transfer current submit help
```

A **smart transfer** is a template saved in Console.
The list gives those that the user is allowed to start:

```shell
<%=cmd%> console transfer smart list
<%=cmd%> console transfer smart submit <%=ph :smart_id%> @: source.paths.0=/data/file1
```

Give `source` only if the template lets the user choose the files when it starts, else Console refuses the request.
A template with several steps creates several transfers: one `id` per transfer is displayed.

### Console: Limits

- The Console API does not cover users, groups, nodes, reports, and the creation of endpoints and smart transfers: use the web interface of Console.
- Transfers are selected only by `id`: the syntax `%name:value` is not supported.
- `transfer smart pause` (stops the repetition of a recurring smart transfer), `admin email_server_update` and `admin nodeapi_credentials_update` (administrators only) call endpoints that exist in Console but are not in its API documentation. The content of the argument of the last two is not documented: do not use them without the help of IBM support.

<%=include_commands_for_plugin(:console)%>

