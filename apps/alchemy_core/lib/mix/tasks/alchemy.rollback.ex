defmodule Mix.Tasks.Alchemy.Rollback do
  use Mix.Task

  @recursive true
  @shortdoc "Rolls back core or plugin migrations by version"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")

    if Mix.Project.config()[:app] == :alchemy_core do
      {opts, []} =
        OptionParser.parse!(args, strict: [repo: :string, step: :integer, quiet: :boolean])

      repo = Module.concat([Keyword.get(opts, :repo, "Alchemy.Repo")])
      apps = AlchemyCore.Migrator.configured_plugins()
      step = Keyword.get(opts, :step, 1)
      log = not Keyword.get(opts, :quiet, false)

      case Ecto.Migrator.with_repo(repo, fn repo ->
             AlchemyCore.Migrator.rollback(repo, apps, step: step, log: log)
           end) do
        {:ok, {:ok, _migrations}, _started} -> :ok
        {:ok, {:error, error}, _started} -> Mix.raise(Exception.message(error))
        {:error, error} -> Mix.raise(inspect(error))
      end
    end
  end
end
