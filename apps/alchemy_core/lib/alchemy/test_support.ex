defmodule Alchemy.TestSupport do
  @moduledoc """
  Sets up `Alchemy.Repo` for tests in core and plugin applications.

  `setup_database!/1` migrates core and the given plugin apps, then leaves
  the SQL sandbox in `:manual` mode. Calling it again in the same VM is safe:
  the pool is returned to `:auto` before migrating, including after another
  umbrella app's helper left it in `:manual`.
  """

  @doc """
  Migrates pending core and plugin migrations, then enables sandbox manual mode.

  Raises unless the configured pool is `Ecto.Adapters.SQL.Sandbox` and the
  database host is local (`localhost`, `127.0.0.1`, or a socket directory).
  A migrator error stops the suite with that error's message.
  """
  @spec setup_database!([atom()]) :: :ok
  def setup_database!(apps) when is_list(apps) do
    config = Alchemy.Repo.config()

    unless config[:pool] == Ecto.Adapters.SQL.Sandbox do
      raise "Alchemy.Repo pool must be Ecto.Adapters.SQL.Sandbox"
    end

    unless local_database?(config) do
      raise "refusing non-local database host"
    end

    :ok = Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :auto)

    case AlchemyCore.Migrator.up(Alchemy.Repo, apps, log: false) do
      {:ok, _ran} -> :ok
      {:error, error} -> raise error
    end

    :ok = Ecto.Adapters.SQL.Sandbox.mode(Alchemy.Repo, :manual)
  end

  defp local_database?(config) do
    hostname = Keyword.get(config, :hostname)
    socket_dir = Keyword.get(config, :socket_dir)

    hostname in ["localhost", "127.0.0.1"] or
      (is_binary(socket_dir) and String.starts_with?(socket_dir, "/"))
  end
end
