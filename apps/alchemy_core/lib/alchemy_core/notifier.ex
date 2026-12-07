defmodule AlchemyCore.Notifier do
  @moduledoc """
  Durable Postgres notification queue and delivery supervisor.

  The root instance owns the local `SessionRoutes` registry. In v1 every
  outbound worker runs on that same node, because delivery resolves a local
  connection binding. Test instances share the root registry and do not start
  their own.
  """
  use Supervisor

  alias AlchemyCore.Notifier.{Listener, Metrics, Poller, SessionRoutes, Store, Worker}

  @defaults [
    poll_interval_ms: 1_000,
    lease_ms: 30_000,
    receiver_timeout_ms: 10_000,
    max_attempts: 3,
    retry_base_ms: 1_000,
    outbound_ttl_ms: 300_000,
    worker_count: 4
  ]

  def start_link(opts \\ []) do
    config = Keyword.merge(@defaults, opts)
    validate!(config)
    Supervisor.start_link(__MODULE__, config, name: Keyword.get(config, :name, __MODULE__))
  end

  def enqueue(attrs, opts \\ []),
    do: Store.enqueue(Keyword.get(opts, :repo, Alchemy.Repo), attrs, opts)

  def metrics(opts \\ []), do: Metrics.collect(Keyword.get(opts, :repo, Alchemy.Repo))

  def pause(server \\ __MODULE__) do
    Poller.pause(child(server, :poller))
    Listener.pause(child(server, :listener))
  end

  def resume(server \\ __MODULE__) do
    Poller.resume(child(server, :poller))
    Listener.resume(child(server, :listener))
  end

  def await_listening(server, timeout_ms),
    do: Listener.await(child(server, :listener), timeout_ms)

  def pause_listener(server), do: Listener.pause(child(server, :listener))
  def resume_listener(server), do: Listener.resume(child(server, :listener))

  def child(server, role) do
    [{_, pid, _, _}] =
      Enum.filter(Supervisor.which_children(server), fn {id, _, _, _} -> id == role end)

    pid
  end

  def child_name(instance, role) do
    key =
      case instance do
        {:via, Registry, {AlchemyCore.Registry, value}} -> value
        value -> value
      end

    {:via, Registry, {AlchemyCore.Registry, {key, role}}}
  end

  @impl true
  def init(config) do
    instance = Keyword.get(config, :name, __MODULE__)
    poller_name = child_name(instance, :poller)
    workers = for slot <- 1..config[:worker_count], do: child_name(instance, {:worker, slot})
    shared = Keyword.put(config, :poller, poller_name)

    children =
      if(instance == __MODULE__, do: [SessionRoutes], else: []) ++
        [
          Supervisor.child_spec(
            {Poller, Keyword.merge(shared, name: poller_name, workers: workers)},
            id: :poller
          ),
          Supervisor.child_spec(
            {Listener, Keyword.merge(shared, name: child_name(instance, :listener))},
            id: :listener
          )
        ] ++
        for {name, slot} <- Enum.with_index(workers, 1) do
          Supervisor.child_spec({Worker, Keyword.merge(shared, name: name)}, id: {:worker, slot})
        end

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp validate!(config) do
    for key <- [
          :poll_interval_ms,
          :lease_ms,
          :receiver_timeout_ms,
          :max_attempts,
          :retry_base_ms,
          :outbound_ttl_ms,
          :worker_count
        ] do
      unless is_integer(config[key]) and config[key] > 0,
        do: raise(ArgumentError, "#{key} must be a positive integer")
    end

    unless config[:receiver_timeout_ms] < config[:lease_ms],
      do: raise(ArgumentError, "receiver_timeout_ms must be less than lease_ms")
  end
end
