defmodule AlchemyCore.Migrator.Error do
  @moduledoc "Failure while resolving or running migration sources."
  defexception [:reason, owners: [], version: nil]

  @type t :: %__MODULE__{reason: term(), owners: [atom()], version: integer() | nil}

  @impl Exception
  def message(%__MODULE__{reason: :version_collision, owners: [owner, owner], version: version}) do
    "migration version #{version} is declared more than once by #{owner}"
  end

  def message(%__MODULE__{reason: :version_collision, owners: [first, second], version: version}) do
    "migration version #{version} is declared by both #{first} and #{second}"
  end

  def message(%__MODULE__{reason: {:plugin_load, error}}), do: Exception.message(error)

  def message(%__MODULE__{reason: {:invalid_migrations_source, value}, owners: [owner]}),
    do: "invalid migrations source for #{owner}: #{inspect(value)}"

  def message(%__MODULE__{reason: {:missing_migrations_dir, path}, owners: [owner]}),
    do: "missing migrations directory for #{owner}: #{path}"

  def message(%__MODULE__{reason: :missing_migration_file, version: version}),
    do: "migration file for version #{version} is missing"

  def message(%__MODULE__{reason: {:invalid_step, value}}),
    do: "invalid rollback step: #{inspect(value)} (expected a non-negative integer)"

  def message(%__MODULE__{reason: reason}), do: "migration failed: #{inspect(reason)}"
end

defmodule AlchemyCore.Migrator do
  @moduledoc """
  Runs core and configured plugin migrations in dependency order.

  Ecto and Postgrex exceptions from `up/3` are raised, not wrapped. Sources
  already applied stay applied if a later source fails.
  """

  alias AlchemyCore.Migrator.Error
  alias AlchemyCore.PluginLoader

  @type source :: %{owner: atom(), path: Path.t()}

  def configured_plugins, do: Application.get_env(:alchemy_runtime, :plugins, [])

  @spec sources([atom()]) :: {:ok, [source()]} | {:error, Error.t()}
  def sources(apps) do
    case PluginLoader.load(apps) do
      {:error, error} ->
        {:error, %Error{reason: {:plugin_load, error}}}

      {:ok, %{ids: ids}} ->
        manifests =
          Map.new(apps, fn app ->
            module = Application.fetch_env!(app, :plugin_manifest)
            manifest = module.manifest()
            {manifest.id, {app, manifest.migrations}}
          end)

        Enum.reduce_while(ids, {:ok, []}, fn id, {:ok, collected} ->
          {app, value} = Map.fetch!(manifests, id)

          case plugin_source(app, id, value) do
            {:ok, nil} -> {:cont, {:ok, collected}}
            {:ok, source} -> {:cont, {:ok, [source | collected]}}
            {:error, error} -> {:halt, {:error, error}}
          end
        end)
        |> case do
          {:ok, plugins} ->
            {:ok,
             [
               %{owner: :alchemy_core, path: Ecto.Migrator.migrations_path(Alchemy.Repo)}
               | Enum.reverse(plugins)
             ]}

          error ->
            error
        end
    end
  end

  @spec up(Ecto.Repo.t(), [atom()], Keyword.t()) :: {:ok, [map()]} | {:error, Error.t()}
  def up(repo, apps, opts \\ []) do
    with {:ok, sources} <- sources(apps),
         {:ok, _owners} <- owners(sources) do
      ran =
        Enum.flat_map(sources, fn %{owner: owner, path: path} ->
          Ecto.Migrator.run(repo, path, :up, Keyword.merge(opts, all: true))
          |> Enum.map(&%{owner: owner, version: &1})
        end)

      {:ok, ran}
    end
  end

  @spec rollback(Ecto.Repo.t(), [atom()], Keyword.t()) :: {:ok, [map()]} | {:error, Error.t()}
  def rollback(repo, apps, opts \\ []) do
    step = Keyword.get(opts, :step, 1)

    with :ok <- valid_step(step),
         {:ok, sources} <- sources(apps),
         {:ok, owners} <- owners(sources) do
      paths = Enum.map(sources, & &1.path)

      missing =
        repo
        |> Ecto.Migrator.migrations(paths)
        |> Enum.filter(fn {state, _, _} -> state == :up end)
        |> Enum.sort_by(fn {_, version, _} -> -version end)
        |> Enum.take(step)
        |> Enum.find(fn {_, version, _} -> not Map.has_key?(owners, version) end)

      case missing do
        {_, version, _} ->
          {:error, %Error{reason: :missing_migration_file, version: version}}

        nil ->
          run_opts =
            opts |> Keyword.drop([:all, :to, :to_exclusive, :step]) |> Keyword.put(:step, 1)

          ran =
            Enum.flat_map(List.duplicate(:step, step), fn _ ->
              Ecto.Migrator.run(repo, paths, :down, run_opts)
            end)

          {:ok, Enum.map(ran, &%{owner: Map.fetch!(owners, &1), version: &1})}
      end
    end
  end

  defp valid_step(step) when is_integer(step) and step >= 0, do: :ok
  defp valid_step(step), do: {:error, %Error{reason: {:invalid_step, step}}}

  @spec status(Ecto.Repo.t(), [atom()]) :: {:ok, [map()]} | {:error, Error.t()}
  def status(repo, apps) do
    with {:ok, sources} <- sources(apps),
         {:ok, owners} <- owners(sources) do
      paths = Enum.map(sources, & &1.path)

      entries =
        Ecto.Migrator.migrations(repo, paths)
        |> Enum.map(fn {state, version, name} ->
          %{
            version: version,
            name: name,
            owner: Map.get(owners, version, :unknown),
            status: state
          }
        end)

      {:ok, entries}
    end
  end

  defp plugin_source(app, owner, nil) do
    case app_dir(app) do
      {:ok, dir} ->
        path = Path.join(dir, "priv/repo/migrations")
        if File.dir?(path), do: {:ok, %{owner: owner, path: path}}, else: {:ok, nil}

      :error ->
        {:ok, nil}
    end
  end

  defp plugin_source(app, owner, path) when is_binary(path) do
    if Path.type(path) == :absolute do
      validate_source(owner, path)
    else
      case app_dir(app) do
        {:ok, dir} -> validate_source(owner, Path.join(dir, path))
        :error -> {:error, %Error{reason: {:invalid_migrations_source, path}, owners: [owner]}}
      end
    end
  end

  defp plugin_source(_app, owner, value) do
    {:error, %Error{reason: {:invalid_migrations_source, value}, owners: [owner]}}
  end

  defp validate_source(owner, path) do
    if File.dir?(path) do
      {:ok, %{owner: owner, path: path}}
    else
      {:error, %Error{reason: {:missing_migrations_dir, path}, owners: [owner]}}
    end
  end

  defp app_dir(app) do
    try do
      {:ok, Application.app_dir(app)}
    rescue
      ArgumentError -> :error
    end
  end

  defp owners(sources) do
    Enum.reduce_while(sources, {:ok, %{}}, fn %{owner: owner, path: path}, {:ok, seen} ->
      files = Path.wildcard(Path.join([path, "**", "*.{ex,exs}"]))

      Enum.reduce_while(files, {:ok, seen}, fn file, {:ok, seen} ->
        base = Path.basename(file)

        case Integer.parse(Path.rootname(base)) do
          {version, "_" <> _name} ->
            if Path.extname(base) == ".exs" do
              case Map.fetch(seen, version) do
                :error ->
                  {:cont, {:ok, Map.put(seen, version, owner)}}

                {:ok, first} ->
                  {:halt,
                   {:error,
                    %Error{reason: :version_collision, owners: [first, owner], version: version}}}
              end
            else
              {:cont, {:ok, seen}}
            end

          _ ->
            {:cont, {:ok, seen}}
        end
      end)
      |> case do
        {:ok, seen} -> {:cont, {:ok, seen}}
        error -> {:halt, error}
      end
    end)
  end
end
