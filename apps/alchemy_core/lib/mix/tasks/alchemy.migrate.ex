defmodule Mix.Tasks.Alchemy.Migrate do
  use Mix.Task

  @recursive true
  @shortdoc "Runs core and configured plugin migrations"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")

    if Mix.Project.config()[:app] == :alchemy_core do
      {opts, []} = OptionParser.parse!(args, strict: [repo: :string, quiet: :boolean])
      repo = Module.concat([Keyword.get(opts, :repo, "Alchemy.Repo")])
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
end
