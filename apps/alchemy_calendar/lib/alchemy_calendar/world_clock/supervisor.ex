defmodule AlchemyCalendar.WorldClock.Supervisor do
  @moduledoc """
  Owns the per-world clock workers.

  Starts a unique-key `Registry` and a `DynamicSupervisor`. Workers start
  lazily on first use; nothing is read from the database at startup.

  Options:

    * `:name` - the supervisor name; the registry and worker supervisor
      names derive from it. Defaults to this module.
    * `:monotonic_now` - `(-> integer)` milliseconds for running elapsed time.
    * `:utc_now` - `(-> DateTime.t())` for UTC anchors and jump classification.
    * `:checkpoint_interval_ms` - positive integer, or `:infinity` to arm
      no checkpoint timer. Defaults to 1000.
    * `:storage` - the module used for clock reads and writes.
    * `:before_commit` - `(-> term)` called inside an admin transaction
      after its writes are staged; it may call `Alchemy.Repo.rollback/1`.
    * `:large_forward_utc_seconds` - positive integer threshold above which
      a forward UTC jump is reported. Defaults to the
      `:alchemy_calendar, :large_forward_utc_seconds` application env.

  The resolved options are stored in the registry metadata and read by
  every worker start with `config/1`.
  """

  use Supervisor

  @config_key :world_clock_config

  @doc "Starts the clock supervisor, its registry and its worker supervisor."
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    config = resolve_config(opts)
    Supervisor.start_link(__MODULE__, config, name: config.name)
  end

  @doc "The resolved options of the clock supervisor `name`."
  @spec config(atom()) :: map()
  def config(name \\ __MODULE__) do
    {:ok, config} = Registry.meta(registry(name), @config_key)
    config
  end

  @doc "The registry name for the clock supervisor `name`."
  @spec registry(atom()) :: atom()
  def registry(name \\ __MODULE__), do: Module.concat(name, Registry)

  @doc "The worker `DynamicSupervisor` name for the clock supervisor `name`."
  @spec dynamic_supervisor(atom()) :: atom()
  def dynamic_supervisor(name \\ __MODULE__), do: Module.concat(name, Workers)

  @impl true
  def init(config) do
    children = [
      {Registry, keys: :unique, name: config.registry, meta: [{@config_key, config}]},
      {DynamicSupervisor, strategy: :one_for_one, name: config.dynamic_supervisor}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp resolve_config(opts) do
    opts =
      Keyword.validate!(opts,
        name: __MODULE__,
        monotonic_now: fn -> System.monotonic_time(:millisecond) end,
        utc_now: &DateTime.utc_now/0,
        checkpoint_interval_ms: 1000,
        storage: AlchemyCalendar.WorldClock.Storage,
        before_commit: fn -> :ok end,
        large_forward_utc_seconds:
          Application.get_env(:alchemy_calendar, :large_forward_utc_seconds, 86_400)
      )

    name = Keyword.fetch!(opts, :name)

    validate!(opts, :name, &is_atom/1, "an atom")
    validate!(opts, :monotonic_now, &is_function(&1, 0), "a zero-arity function")
    validate!(opts, :utc_now, &is_function(&1, 0), "a zero-arity function")
    validate!(opts, :checkpoint_interval_ms, &interval?/1, "a positive integer or :infinity")
    validate!(opts, :storage, &is_atom/1, "a module")
    validate!(opts, :before_commit, &is_function(&1, 0), "a zero-arity function")
    validate!(opts, :large_forward_utc_seconds, &positive_integer?/1, "a positive integer")

    opts
    |> Map.new()
    |> Map.merge(%{registry: registry(name), dynamic_supervisor: dynamic_supervisor(name)})
  end

  defp validate!(opts, key, valid?, expected) do
    value = Keyword.fetch!(opts, key)

    unless valid?.(value) do
      raise ArgumentError, "#{inspect(key)} must be #{expected}, got: #{inspect(value)}"
    end
  end

  defp interval?(:infinity), do: true
  defp interval?(value), do: positive_integer?(value)

  defp positive_integer?(value), do: is_integer(value) and value > 0
end
