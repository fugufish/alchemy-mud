defmodule AlchemyCore.PluginWorkerSupervisor do
  @moduledoc """
  Supervises the workers of one plugin.

  Workers are permanent and restarted `:one_for_one`. Their child IDs are
  `{plugin_id, child_id}`. When workers crash more than `max_restarts` times
  within `max_seconds`, this supervisor exits with `:shutdown`.
  `AlchemyCore.PluginSupervisor` starts it as a temporary child, so the
  subtree stays down and the rest of core keeps running.

  A worker's tagged `{:plugin_unavailable, reason}` startup refusal skips
  this plugin subtree. Other startup errors still abort core startup.
  """

  use Supervisor

  require Logger

  @max_restarts 3
  @max_seconds 5

  @doc """
  Child spec for `plugin_id`'s subtree under `AlchemyCore.PluginSupervisor`.
  """
  @spec child_spec({atom(), [Supervisor.child_spec() | {module(), term()} | module()]}) ::
          Supervisor.child_spec()
  def child_spec({plugin_id, specs}) do
    %{
      id: {:plugin, plugin_id},
      start: {__MODULE__, :start_link, [{plugin_id, specs}]},
      restart: :temporary,
      type: :supervisor,
      shutdown: :infinity
    }
  end

  def start_link({plugin_id, specs}) do
    case Supervisor.start_link(__MODULE__, {plugin_id, specs}) do
      {:error, {:shutdown, {:failed_to_start_child, _id, {:plugin_unavailable, reason}}}} ->
        Logger.warning("plugin #{inspect(plugin_id)} unavailable: #{inspect(reason)}")
        :ignore

      result ->
        result
    end
  end

  @impl true
  def init({plugin_id, specs}) do
    specs
    |> Enum.map(&worker_spec(plugin_id, &1))
    |> Supervisor.init(
      strategy: :one_for_one,
      max_restarts: @max_restarts,
      max_seconds: @max_seconds
    )
  end

  defp worker_spec(plugin_id, spec) do
    %{id: id} = base = Supervisor.child_spec(spec, [])
    Supervisor.child_spec(base, id: {plugin_id, id}, restart: :permanent)
  end
end
