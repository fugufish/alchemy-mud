defmodule AlchemyCore.TestNotifierRepo do
  @moduledoc false
  use Ecto.Repo, otp_app: :alchemy_core, adapter: Ecto.Adapters.Postgres
end

defmodule AlchemyCore.NotifierCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      use ExUnit.Case, async: false
      import AlchemyCore.NotifierCase
      alias AlchemyCore.Notifier
      alias AlchemyCore.TestNotifierRepo, as: Repo
    end
  end

  setup _context do
    config =
      Alchemy.Repo.config()
      |> Keyword.put(:database, "alchemy_test")
      |> Keyword.put(:pool, DBConnection.ConnectionPool)

    previous_repo_config = Application.get_env(:alchemy_core, AlchemyCore.TestNotifierRepo)
    Application.put_env(:alchemy_core, AlchemyCore.TestNotifierRepo, config)

    repo =
      case AlchemyCore.TestNotifierRepo.start_link() do
        {:ok, pid} -> pid
        {:error, {:already_started, pid}} -> pid
      end

    Process.unlink(repo)

    {:ok, instances} = Agent.start(fn -> [] end)
    Process.put(:notifier_test_instances, instances)
    clean(AlchemyCore.TestNotifierRepo)

    on_exit(fn ->
      try do
        Enum.each(Agent.get(instances, & &1), &stop_instance/1)
      after
        clean(AlchemyCore.TestNotifierRepo)
        if Process.alive?(repo), do: GenServer.stop(repo, :normal, 5_000)
        Agent.stop(instances)

        if previous_repo_config do
          Application.put_env(:alchemy_core, AlchemyCore.TestNotifierRepo, previous_repo_config)
        else
          Application.delete_env(:alchemy_core, AlchemyCore.TestNotifierRepo)
        end
      end
    end)

    {:ok, repo: repo}
  end

  # Above the 15s receiver barriers so a blocked deliver/2 can finish before stop gives up.
  defp stop_instance(pid) do
    if Process.alive?(pid) do
      try do
        GenServer.stop(pid, :normal, 20_000)
      catch
        :exit, _ ->
          if Process.alive?(pid), do: Process.exit(pid, :kill)
      end
    end
  end

  def start_notifier(opts \\ []) do
    {:ok, pid} =
      AlchemyCore.Notifier.start_link(Keyword.merge([repo: AlchemyCore.TestNotifierRepo], opts))

    Process.unlink(pid)

    Agent.update(Process.get(:notifier_test_instances), &[pid | &1])
    pid
  end

  def enqueue_inbound(route \\ unique_route(), payload \\ %{}) do
    {:ok, result} =
      AlchemyCore.Notifier.enqueue(
        %{
          direction: :inbound,
          route_key: route,
          message_type: :command,
          payload: payload,
          schema_version: 1
        },
        repo: AlchemyCore.TestNotifierRepo
      )

    result
  end

  def unique_route, do: "test:#{System.unique_integer([:positive, :monotonic])}"

  def clean(repo) do
    case repo.query("SELECT to_regclass('notifier_messages')") do
      {:ok, %{rows: [[nil]]}} -> :ok
      {:ok, _} -> repo.query!("TRUNCATE notifier_messages, notifier_routes CASCADE")
      {:error, error} -> raise error
    end
  rescue
    error in Postgrex.Error ->
      if error.postgres && error.postgres.code == :undefined_table do
        :ok
      else
        reraise error, __STACKTRACE__
      end
  end
end
