defmodule Alchemy.Plugin.Manifest do
  @moduledoc """
  Declarative description of one plugin.

  The module that returns this struct is named by the plugin application's
  `:plugin_manifest` environment key. `id` is the plugin ID. `requires` lists
  plugin IDs that must be configured. `registrations` are typed registry
  entries owned by this plugin. `children` defaults to `[]` and holds the
  plugin's supervisor child specs; core does not start those children while
  resolving the manifest. `contract_version` must equal
  `Alchemy.Plugin.contract_version/0`. `migrations` defaults to the app's
  `priv/repo/migrations`; an explicit path may be relative to the app or absolute.

  There is no replacement policy in v1. Duplicate plugin IDs are startup
  errors, never last-wins.
  """

  defstruct [
    :id,
    :version,
    :contract_version,
    requires: [],
    registrations: [],
    children: [],
    migrations: nil
  ]

  @type t :: %__MODULE__{
          id: atom(),
          version: String.t(),
          requires: [atom()],
          contract_version: pos_integer(),
          registrations: [Alchemy.Plugin.Registration.t()],
          children: [term()],
          migrations: Path.t() | nil
        }
end
