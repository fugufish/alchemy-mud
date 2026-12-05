defmodule Alchemy.Release do
  @moduledoc "Migration entry points for releases."

  alias AlchemyCore.Migrator

  def migrate do
    run(fn repo, apps -> Migrator.up(repo, apps) end)
  end

  def rollback(step \\ 1) do
    run(fn repo, apps -> Migrator.rollback(repo, apps, step: step) end)
  end

  def migrations do
    run(fn repo, apps -> Migrator.status(repo, apps) end)
  end

  defp run(fun) do
    for app <- [:alchemy_core, :alchemy_runtime] do
      case Application.load(app) do
        :ok -> :ok
        {:error, {:already_loaded, ^app}} -> :ok
        {:error, reason} -> raise "could not load #{app}: #{inspect(reason)}"
      end
    end

    apps = Migrator.configured_plugins()

    case Ecto.Migrator.with_repo(Alchemy.Repo, fn repo -> fun.(repo, apps) end) do
      {:ok, {:ok, result}, _started} -> {:ok, result}
      {:ok, {:error, error}, _started} -> raise error
      {:error, reason} -> raise "could not start migration repo: #{inspect(reason)}"
    end
  end
end
