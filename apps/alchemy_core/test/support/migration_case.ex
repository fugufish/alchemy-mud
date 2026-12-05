defmodule AlchemyCore.TestScratchRepo do
  @moduledoc false

  use Ecto.Repo,
    otp_app: :alchemy_core,
    adapter: Ecto.Adapters.Postgres
end

defmodule AlchemyCore.MigrationCase do
  @moduledoc false

  # Scratch database for migrator scenarios. Must be called from the test
  # process: start_scratch_repo!/0 registers the repo with that process.

  @database "alchemy_test_migrator"

  def migrator! do
    module = Module.concat(["AlchemyCore", "Migrator"])

    ExUnit.Assertions.assert(
      Code.ensure_loaded?(module),
      "expected #{inspect(module)} to be compiled and loadable"
    )

    module
  end

  def reset_scratch_db! do
    config = scratch_config()
    refuse_remote!(config)
    recreate_database!(config, @database)
    Application.put_env(:alchemy_core, AlchemyCore.TestScratchRepo, config)
    :ok
  end

  def start_scratch_repo! do
    reset_scratch_db!()
    ExUnit.Callbacks.start_supervised!(AlchemyCore.TestScratchRepo)
    AlchemyCore.TestScratchRepo
  end

  def schema_versions(repo) do
    if table_exists?(repo, "schema_migrations") do
      %{rows: rows} = repo.query!("SELECT version FROM schema_migrations")
      Enum.map(rows, fn [version] -> version end)
    else
      []
    end
  end

  def table_exists?(repo, table) when is_binary(table) do
    %{rows: [[exists?]]} =
      repo.query!("SELECT to_regclass($1) IS NOT NULL", [table])

    exists?
  end

  def scratch_config do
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
