defmodule Mix.Tasks.Alchemy.Migrations do
  use Mix.Task

  @recursive true
  @shortdoc "Lists core and configured plugin migration status"

  @moduledoc """
  Prints the status, version, owner, and name of core and configured plugin migrations.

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

      case Ecto.Migrator.with_repo(repo, fn repo -> AlchemyCore.Migrator.status(repo, apps) end) do
        {:ok, {:ok, migrations}, _started} ->
          unless Keyword.get(opts, :quiet, false) do
            Enum.each(migrations, fn migration ->
              Mix.shell().info(
                "#{migration.status} #{migration.version} #{migration.owner} #{migration.name}"
              )
            end)
          end

        {:ok, {:error, error}, _started} ->
          Mix.raise(Exception.message(error))

        {:error, error} ->
          Mix.raise(inspect(error))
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
