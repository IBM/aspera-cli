# TODO

Ideas and TODO list.
Add improvement ideas here.

## Preview: deletion of orphaned preview files

`preview events` deletes the previews of deleted files (event `file.deleted`).
`preview scan` does not: the previews of files deleted while no event was processed stay in the preview folder.

## Architecture: replace custom OAuth client with `oauth2` gem

Evaluate replacing the custom OAuth 2.0 implementation with the standard
[`oauth2`](https://github.com/oauth-xx/oauth2) gem.

## Add `description:` to all `Argument` declarations

The `description` field is user-facing (shown in `--help` output) and should be present on
every `Argument`. Arguments that already carry a `schema:` key or whose name is
self-explanatory are lower priority, but all should have explicit descriptions eventually.

Example fix:

```ruby
# Before
{name: :async_id, type: :identifier, lookup: :async_lookup}

# After
{name: :async_id, description: 'Async operation identifier', type: :identifier, lookup: :async_lookup}
```

## DSL: Scoped options declaration and contextual documentation

Improve the DSL to distinguish between global CLI options, plugin-level options, and command-scoped options:

- **DSL declaration**: Allow options to be declared with reduced/specific scopes (e.g., at command/subtree level via `command(..., options: [...])` or `scope:` parameter on `option`) in addition to global and plugin-wide options.
  E.g. `CommandSpec` attribute `options:`: an Array of option names and/or option sources (`options: [BasicAuth]`, `options: %i[url username]`).
- **Dispatch**: when the command is reached, declare its options (skip those already declared, like `Base.declare_options`) and parse them before the action.
- **Contextual `--help`**: In `--help` output, display only options relevant to the targeted command/path (command-specific, plugin-wide, and global sections); also `config commands`.
- **Documentation generation**: Enhance documentation generator to display scoped options only under the concerned commands.
- **Use it**: look for options used by a single command (or subtree) that could be attached to it instead of the plugin.
