defmodule AlchemyCore.RulesetSelection.Error do
  @moduledoc """
  Startup failure while choosing the single active ruleset.

  Raised by exiting the plugin supervisor with `{:shutdown, error}`. The
  message names the configured key, and each loaded owner and key, so the
  registration can be corrected.

    * `:duplicate_rulesets` - more than one `:rulesets` registration is
      loaded. `registrations` lists them. This fails even when game features
      are disabled.
    * `:missing_ruleset` - game features are enabled and nothing is
      registered. `key` is the configured ruleset key.
    * `:ruleset_key_mismatch` - the only registration's key differs from
      `key`. `registration` is that entry.
    * `:module_not_loaded` - the selected module could not be loaded.
    * `:missing_callbacks` - `missing` lists `{name, arity}` pairs the
      selected module does not export.
  """

  @type reason ::
          :duplicate_rulesets
          | :missing_ruleset
          | :ruleset_key_mismatch
          | :module_not_loaded
          | :missing_callbacks

  @type t :: %__MODULE__{
          reason: reason(),
          key: atom() | nil,
          registration: Alchemy.Plugin.Registration.t() | nil,
          registrations: [Alchemy.Plugin.Registration.t()],
          missing: [{atom(), arity()}]
        }

  defexception [
    :reason,
    :key,
    :registration,
    registrations: [],
    missing: []
  ]

  @impl Exception
  def message(%__MODULE__{reason: :duplicate_rulesets, registrations: registrations}) do
    "more than one :rulesets registration is loaded: #{identities(registrations)}"
  end

  def message(%__MODULE__{reason: :missing_ruleset, key: key}) do
    "game features are enabled but no :rulesets registration is loaded " <>
      "for configured key #{inspect(key)}"
  end

  def message(%__MODULE__{reason: :ruleset_key_mismatch, key: key, registration: registration}) do
    "configured ruleset key #{inspect(key)} does not match the loaded registration " <>
      identity(registration)
  end

  def message(%__MODULE__{reason: :module_not_loaded, registration: registration}) do
    "ruleset #{identity(registration)} module #{inspect(registration.module)} could not be loaded"
  end

  def message(%__MODULE__{
        reason: :missing_callbacks,
        registration: registration,
        missing: missing
      }) do
    callbacks = Enum.map_join(missing, ", ", fn {name, arity} -> "#{name}/#{arity}" end)

    "ruleset #{identity(registration)} module #{inspect(registration.module)} " <>
      "is missing Alchemy.Ruleset callbacks: #{callbacks}"
  end

  def message(%__MODULE__{reason: reason}) do
    "ruleset selection failed: #{inspect(reason)}"
  end

  defp identities(registrations) do
    registrations
    |> Enum.map(&identity/1)
    |> join_identities()
  end

  defp identity(%{key: key, owner: owner}), do: "#{inspect(key)} owned by #{inspect(owner)}"

  defp join_identities([one]), do: one

  defp join_identities([first, second]), do: "#{first} and #{second}"

  defp join_identities(items) do
    {leading, [last]} = Enum.split(items, -1)
    Enum.map_join(leading, ", ", & &1) <> ", and " <> last
  end
end

defmodule AlchemyCore.RulesetSelection do
  @moduledoc """
  Chooses the single active ruleset while the plugin supervisor starts.

  `select/2` runs once from `AlchemyCore.PluginSupervisor.init/1`, after the
  loader has succeeded and the protected registry table exists. It reads
  `:game_features_enabled` and `:ruleset` from the `:alchemy_runtime`
  application env once. Later config changes do not reselect; a supervisor
  restart reads them again and revalidates before restoring the entry.

  More than one `:rulesets` registration fails regardless of the flag. The
  message names every owner and key. The loader still owns duplicate
  same-key errors; this module only sees keys the loader already accepted.

  When game features are enabled, zero registrations fail and name the
  configured key (default `:open_legend`), a sole different key fails and
  names both keys, and a selected module that is not loaded or that omits
  `Alchemy.Ruleset` callbacks fails. A matching module is stored at
  `{:__active__, :ruleset}`.

  When game features are disabled, nothing is stored. Zero or one
  registration is allowed, including a module that does not implement the
  behaviour. Only `true` enables game features.

  A failure exits the caller with `{:shutdown, exception}`.
  """

  alias AlchemyCore.RulesetSelection.Error

  @active_key {:__active__, :ruleset}
  @default_ruleset :open_legend

  @doc """
  Validates `registrations` and stores the active ruleset in `table`.

  `table` is the named protected ETS table owned by the calling plugin
  supervisor. Returns `:ok`, or exits with `{:shutdown, exception}`.
  """
  @spec select(atom(), [Alchemy.Plugin.Registration.t()]) :: :ok
  def select(table, registrations) when is_atom(table) and is_list(registrations) do
    enabled = Application.get_env(:alchemy_runtime, :game_features_enabled, false) == true
    key = Application.get_env(:alchemy_runtime, :ruleset, @default_ruleset)

    registrations
    |> Enum.filter(&(&1.type == :rulesets))
    |> Enum.sort_by(&{&1.owner, &1.key})
    |> choose(table, enabled, key)
  end

  defp choose([_, _ | _] = rulesets, _table, _enabled, _key) do
    abort(%Error{reason: :duplicate_rulesets, registrations: rulesets})
  end

  defp choose(_rulesets, _table, false, _key), do: :ok

  defp choose([], _table, true, key) do
    abort(%Error{reason: :missing_ruleset, key: key})
  end

  defp choose([%{key: key} = registration], table, true, key) do
    store(table, registration)
  end

  defp choose([registration], _table, true, key) do
    abort(%Error{reason: :ruleset_key_mismatch, key: key, registration: registration})
  end

  defp store(table, registration) do
    case callbacks(registration.module) do
      :ok ->
        true = :ets.insert(table, {@active_key, registration})
        :ok

      {:error, reason, missing} ->
        abort(%Error{reason: reason, registration: registration, missing: missing})
    end
  end

  defp callbacks(module) when is_atom(module) do
    required = Alchemy.Ruleset.behaviour_info(:callbacks)

    if Code.ensure_loaded?(module) do
      case Enum.reject(required, fn {name, arity} -> function_exported?(module, name, arity) end) do
        [] -> :ok
        missing -> {:error, :missing_callbacks, Enum.sort(missing)}
      end
    else
      {:error, :module_not_loaded, []}
    end
  end

  defp callbacks(_module), do: {:error, :module_not_loaded, []}

  defp abort(%Error{} = error), do: exit({:shutdown, error})
end
