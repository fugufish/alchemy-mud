defmodule Mix.Tasks.Alchemy.Migrate do
  use Mix.Task

  @recursive true
  @shortdoc "Runs core and configured plugin migrations"

  @moduledoc """
  Runs core migrations, then configured plugin migrations in dependency order.

  Accepts `--repo` (default `Alchemy.Repo`) and `--quiet`.
  """

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")

    if Mix.Project.config()[:app] == :alchemy_core do
      {opts, argv} = OptionParser.parse!(args, strict: [repo: :string, quiet: :boolean])
      reject_argv!(argv)
      repo = load_repo!(Keyword.get(opts, :repo, "Alchemy.Repo"))
      apps = AlchemyCore.Migrator.configured_plugins()
      log = not Keyword.get(opts, :quiet, false)

      case Ecto.Migrator.with_repo(repo, fn repo ->
             AlchemyCore.Migrator.up(repo, apps, log: log)
           end) do
        {:ok, {:ok, _migrations}, _started} -> :ok
        {:ok, {:error, error}, _started} -> Mix.raise(Exception.message(error))
        {:error, error} -> Mix.raise(inspect(error))
      end
    end
  end

  defp reject_argv!([]), do: :ok

  defp reject_argv!(argv) do
    Mix.raise("unexpected arguments: #{Enum.join(argv, " ")}")
  end

  defp load_repo!(name) do
    repo = Module.concat([name])

    case Code.ensure_loaded(repo) do
      {:module, _} -> repo
      {:error, reason} -> Mix.raise("could not load #{inspect(repo)}, error: #{inspect(reason)}")
    end
  end
end
