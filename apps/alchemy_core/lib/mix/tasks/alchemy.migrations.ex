defmodule Mix.Tasks.Alchemy.Migrations do
  use Mix.Task

  @recursive true
  @shortdoc "Lists core and configured plugin migration status"

  @impl Mix.Task
  def run(args) do
    Mix.Task.run("app.config")

    if Mix.Project.config()[:app] == :alchemy_core do
      {opts, []} = OptionParser.parse!(args, strict: [repo: :string, quiet: :boolean])
      repo = Module.concat([Keyword.get(opts, :repo, "Alchemy.Repo")])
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
end
