# Alchemy World

`alchemy_world` registers durable world, area, zone, and room containers. The
`alchemy` release includes it with `:load`; it is not enabled by default.
Outside tests, set the comma-separated `ALCHEMY_PLUGINS` list before starting
the release. Include `alchemy_telnet` if the telnet listener should remain
enabled:

```sh
ALCHEMY_PLUGINS=alchemy_world,alchemy_telnet bin/alchemy start
```

## Spawn a hierarchy

Use `AlchemyWorld.spawn(type, parent, components, opts \\ [])`. The only valid
chain is **world → area → zone → room**: a world has a `nil` parent, and each
other type requires a persisted parent at the preceding level. The call
returns `{:ok, id}` or `{:error, reason}`. `opts` accepts `registry:` and
`repo:`; `repo:` defaults to `Alchemy.Repo` and is used for the parent lookup
and core spawn. Uppercase UUID parent IDs are canonicalised to lowercase.
Call it as `AlchemyWorld.spawn/4`; don't `import AlchemyWorld`, because its
`spawn` clashes with `Kernel.spawn/3`.

```elixir
{:ok, world} = AlchemyWorld.spawn(:world, nil, %{slug: %{value: "main"}})
{:ok, area} = AlchemyWorld.spawn(:area, world, %{slug: %{value: "coast"}})
{:ok, zone} = AlchemyWorld.spawn(:zone, area, %{slug: %{value: "harbor"}})
{:ok, _room} = AlchemyWorld.spawn(:room, zone, %{slug: %{value: "pier"}})
```

Top-level component keys must be atoms, and each must be registered on the
type; component fields accept atom or string keys. `:slug` is required on every type as
`%{value: nonblank_string}` and is stored unchanged. `:description` is
optional on every type as `%{name: string, long_text: string}`; omitted fields
default to `""`. `:region_meta` is optional on areas and zones as
`%{scope: string_or_nil, tags: map}`; its defaults are `nil` and `%{}`. Tag
values must be JSON scalars (string, number, boolean, or `nil`), or nested
lists and maps of those values. Tag keys, including nested keys, are
normalised to strings.

Worlds, areas, and zones have a `{3, 5}` restart budget. Rooms have `{10, 5}`.
These are static `{max_restarts, max_seconds}` values.

The plugin rejects invalid input before core spawn:

- `{:error, {:unknown_entity_type, {:world, type}}}` for a type outside the
  four above, or one missing from the selected registry.
- `{:error, {:unknown_component, {:world, type}, key}}` for a component key
  not registered on that type, such as `:region_meta` on a world or room. A
  string top-level key is always unknown.
- `{:error, {:component_cast, :slug, {:invalid_slug, reason}}}` for a missing or
  invalid slug. Non-map `components` input gives `reason == :not_a_map`.
- `{:error, {:invalid_parent, expected, actual}}` for an invalid parent.
  `expected` is `nil` for a world and otherwise the required parent type.
  `actual` is `:missing` for a nil, malformed, or absent ID; a type atom for
  a wrong-depth world parent; or the stored `{owner_plugin, type}` strings
  for a foreign plugin parent.
- `{:error, {:db, error}}` when the parent lookup query fails.

Core spawn and storage errors are returned unchanged. Calling
`Alchemy.Entity.Spawn.spawn/4` directly bypasses the plugin's parent rule,
although core still rejects a missing slug.

W1 covers registration, components, and the spawn boundary. Exits, import,
and slug uniqueness, plus boot/readiness and movement, belong to W2–W8.
