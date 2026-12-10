defmodule AlchemyCore.PluginSupervisor do
  @moduledoc """
  Loads the configured plugins and supervises their workers.

  `init/1` passes `Application.get_env(:alchemy_runtime, :plugins, [])` to
  `AlchemyCore.PluginLoader.load/1`. A validation error aborts startup with
  `{:shutdown, %AlchemyCore.PluginLoader.Error{}}`, before any registry write
  or worker start, so the listener that follows this stage never starts.

  After a successful load and before creating any table, it resolves command
  verbs with `AlchemyCore.CommandVerbTable.build/2` and
  `Application.get_env(:alchemy_runtime, :command_overrides, %{})`; an error
  aborts startup with `{:shutdown, %AlchemyCore.PluginLoader.Error{}}`.

  On success this process creates the named `:protected` ETS table read by
  `AlchemyCore.PluginRegistry` and inserts the complete registration
  snapshot plus one `{{:__verb__, verb}, entry}` row per resolved verb. It
  then calls `AlchemyCore.RulesetSelection.select/2`, which validates
  `:rulesets` and, when game features are enabled, stores the chosen
  registration. After selection it reads `:alchemy_runtime, :content` once
  per `init/1` (default `[]`), validates the whole batch against that
  registration, and publishes it under `:__content__` rows. A restart reads
  and validates the configured batch again.
  A selection or content validation failure exits with
  `{:shutdown, exception}` before any handler install or worker start. It
  then passes the `:event_handlers` registrations to
  `AlchemyCore.EventBus.install_plugin_handlers/1`, together with the
  synthetic handlers of its `:scheduled_systems` registrations; an error
  there aborts startup with `{:shutdown, reason}` before any worker start.
  It then hands the whole `:scheduled_systems` set to
  `AlchemyCore.TickScheduler.activate_plugin_systems/2`, ignoring an exit
  when the scheduler is down (it reloads them on restart). Finally it
  starts one `AlchemyCore.PluginWorkerSupervisor` for each plugin that
  declares children. The table is created even when no plugins are
  configured. The `:table` start option selects the table name; the default
  is `AlchemyCore.PluginRegistry.table_name/0`.
  """

  use Supervisor, restart: :permanent

  alias AlchemyCore.CommandVerbTable
  alias AlchemyCore.ContentCompatibility
  alias AlchemyCore.ContentRegistry
  alias AlchemyCore.EventBus
  alias AlchemyCore.PluginLoader
  alias AlchemyCore.PluginRegistry
  alias AlchemyCore.PluginWorkerSupervisor
  alias AlchemyCore.RulesetSelection
  alias AlchemyCore.TickScheduler
  alias AlchemyCore.TickScheduler.SystemSubscription

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl true
  def init(opts) do
    table = Keyword.get(opts, :table, PluginRegistry.table_name())

    case PluginLoader.load(Application.get_env(:alchemy_runtime, :plugins, [])) do
      {:ok, snapshot} ->
        verbs = build_verb_table(snapshot)
        install(table, snapshot.registrations, verbs)
        :ok = RulesetSelection.select(table, snapshot.registrations)
        content = Application.get_env(:alchemy_runtime, :content, [])
        validate_and_publish_content(table, content)
        install_event_handlers(snapshot.registrations)
        activate_scheduled_systems(snapshot.registrations)

        snapshot.children
        |> Enum.reject(&(&1.specs == []))
        |> Enum.map(&PluginWorkerSupervisor.child_spec({&1.id, &1.specs}))
        |> Supervisor.init(strategy: :one_for_one)

      {:error, error} ->
        exit({:shutdown, error})
    end
  end

  defp validate_and_publish_content(table, content) do
    {registration, key} =
      case PluginRegistry.fetch(:__active__, :ruleset, table) do
        {:ok, selected} -> {selected, selected.key}
        :error -> {nil, Application.get_env(:alchemy_runtime, :ruleset, :open_legend)}
      end

    case ContentCompatibility.validate(content, registration, key) do
      {:ok, records} -> ContentRegistry.publish(table, records)
      {:error, error} -> exit({:shutdown, error})
    end
  end

  # Ordinary handlers and the synthetic handlers of scheduled systems go in
  # one plugin snapshot, so neither set can replace the other.
  defp install_event_handlers(registrations) do
    registrations
    |> Enum.filter(&(&1.type == :event_handlers))
    |> Kernel.++(SystemSubscription.plugin_handlers(registrations))
    |> EventBus.install_plugin_handlers()
    |> case do
      :ok -> :ok
      {:error, reason} -> exit({:shutdown, reason})
    end
  end

  # A scheduler that is down reloads these from the registry in its init/1.
  defp activate_scheduled_systems(registrations) do
    registrations
    |> Enum.filter(&(&1.type == :scheduled_systems))
    |> TickScheduler.activate_plugin_systems()
  catch
    :exit, _reason -> :ok
  end

  # Runs before the registry table exists, so a conflict leaves nothing visible.
  defp build_verb_table(snapshot) do
    descriptors =
      for %{type: :commands} = registration <- snapshot.registrations do
        %{registration: registration, requires: Map.fetch!(snapshot.requires, registration.owner)}
      end

    case CommandVerbTable.build(
           descriptors,
           Application.get_env(:alchemy_runtime, :command_overrides, %{})
         ) do
      {:ok, verbs} -> verbs
      {:error, error} -> exit({:shutdown, error})
    end
  end

  defp install(table, registrations, verbs) do
    :ets.new(table, [:named_table, :protected, :set, read_concurrency: true])

    true =
      :ets.insert(
        table,
        Enum.map(registrations, &{{&1.type, &1.key}, &1}) ++
          Enum.map(verbs, fn {verb, entry} -> {{:__verb__, verb}, entry} end)
      )

    :ok
  end
end
