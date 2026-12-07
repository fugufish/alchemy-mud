defmodule AlchemyCore.NotifierUnavailableTest do
  use AlchemyCore.NotifierCase, async: false

  test "enqueue returns a bounded error when its configured postgres endpoint is unavailable" do
    {:ok, socket} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, {_ip, port}} = :inet.sockname(socket)
    :ok = :gen_tcp.close(socket)

    config =
      Alchemy.Repo.config()
      |> Keyword.put(:port, port)
      |> Keyword.put(:pool, DBConnection.ConnectionPool)
      |> Keyword.put(:pool_size, 1)
      |> Keyword.put(:timeout, 250)

    previous_repo_config = Application.get_env(:alchemy_core, AlchemyCore.UnavailableNotifierRepo)
    Application.put_env(:alchemy_core, AlchemyCore.UnavailableNotifierRepo, config)
    {:ok, repo} = AlchemyCore.UnavailableNotifierRepo.start_link()

    on_exit(fn ->
      if Process.alive?(repo) do
        try do
          GenServer.stop(repo)
        catch
          :exit, _ -> :ok
        end
      end

      if previous_repo_config do
        Application.put_env(
          :alchemy_core,
          AlchemyCore.UnavailableNotifierRepo,
          previous_repo_config
        )
      else
        Application.delete_env(:alchemy_core, AlchemyCore.UnavailableNotifierRepo)
      end
    end)

    attrs = %{
      direction: :inbound,
      route_key: unique_route(),
      message_type: :command,
      payload: %{},
      schema_version: 1
    }

    result = AlchemyCore.Notifier.enqueue(attrs, repo: AlchemyCore.UnavailableNotifierRepo)
    assert match?({:error, _reason}, result)
    refute match?({:ok, _result}, result)
  end
end

defmodule AlchemyCore.UnavailableNotifierRepo do
  use Ecto.Repo, otp_app: :alchemy_core, adapter: Ecto.Adapters.Postgres
end
