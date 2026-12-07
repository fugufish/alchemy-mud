defmodule AlchemyCore.TestEntityStoreRepo do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :alchemy_core,
    adapter: Ecto.Adapters.Postgres
end

defmodule AlchemyCore.EntityStoreCase do
  @moduledoc false

  # Scratch database for entity migration rollback. Must be called from the
  # test process: start_repo!/0 registers the repo with that process.
  # Application config is written before the repo is supervised.

  @database "alchemy_test_entities"

  def start_repo! do
    config = repo_config()
    refuse_remote!(config)
    recreate_database!(config, @database)
    Application.put_env(:alchemy_core, AlchemyCore.TestEntityStoreRepo, config)
    ExUnit.Callbacks.start_supervised!(AlchemyCore.TestEntityStoreRepo)
    AlchemyCore.TestEntityStoreRepo
  end

  defp repo_config do
    case Application.get_env(:alchemy_core, Alchemy.Repo) do
      config when is_list(config) ->
        Keyword.merge(config, database: @database, pool: DBConnection.ConnectionPool)

      other ->
        raise "Alchemy.Repo is not configured: #{inspect(other)}"
    end
  end

  defp refuse_remote!(config) do
    unless local_database?(config) do
      raise "refusing non-local database host"
    end
  end

  defp local_database?(config) do
    hostname = Keyword.get(config, :hostname)
    socket_dir = Keyword.get(config, :socket_dir)

    hostname in ["localhost", "127.0.0.1"] or
      (is_binary(socket_dir) and String.starts_with?(socket_dir, "/"))
  end

  defp recreate_database!(config, database) do
    {:ok, conn} =
      config
      |> connection_opts("postgres")
      |> Postgrex.start_link()

    try do
      Postgrex.query!(
        conn,
        "DROP DATABASE IF EXISTS #{quote_ident(database)} WITH (FORCE)",
        []
      )

      Postgrex.query!(conn, "CREATE DATABASE #{quote_ident(database)}", [])
    after
      GenServer.stop(conn)
    end
  end

  defp connection_opts(config, database) do
    config
    |> Keyword.take([:hostname, :port, :socket_dir, :username, :password])
    |> Keyword.put(:database, database)
  end

  defp quote_ident(name) do
    if not Regex.match?(~r/^[a-z_][a-z0-9_]*$/, name) do
      raise "refusing database name #{inspect(name)}"
    end

    ~s("#{name}")
  end
end
