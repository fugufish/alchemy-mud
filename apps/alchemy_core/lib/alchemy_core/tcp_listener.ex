defmodule AlchemyCore.TcpListener do
  @moduledoc "Supervises the configured TCP transport after plugin registration."

  use Supervisor, restart: :permanent

  alias AlchemyCore.{Connection, PluginRegistry, PluginSupervisor}

  def start_link(opts) do
    config = Application.get_env(:alchemy_core, __MODULE__, [])

    opts =
      Keyword.merge(config, opts, fn
        :connection, base, override -> Keyword.merge(base, override)
        _key, _base, override -> override
      end)

    with :ok <- plugin_gate(),
         {:ok, connection} <- prepare_connection(Keyword.fetch!(opts, :connection)) do
      opts = Keyword.put(opts, :connection, connection)
      Supervisor.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
    end
  end

  def port(server \\ __MODULE__) do
    case Supervisor.which_children(server) do
      [{adapter, pid, _type, _modules}] when is_pid(pid) -> adapter.listener_port(pid)
      _ -> {:error, :listener_unavailable}
    end
  end

  @impl true
  def init(opts) do
    transport = Keyword.fetch!(opts, :transport)
    port = Keyword.fetch!(opts, :port)

    child =
      transport.child_spec(
        port: port,
        connection: Keyword.fetch!(opts, :connection),
        transport_options: Keyword.get(opts, :transport_options, [])
      )

    Supervisor.init([child], strategy: :one_for_one)
  end

  # No port may open unless plugin registration succeeded.
  defp plugin_gate do
    if Process.whereis(PluginSupervisor),
      do: :ok,
      else: {:error, :plugin_supervisor_not_running}
  end

  defp prepare_connection(connection) do
    with {:ok, registered} <- resolve_handlers(Keyword.get(connection, :protocol_handlers, [])),
         handlers = registered ++ Keyword.get(connection, :handlers, []),
         connection = Keyword.put(connection, :handlers, handlers),
         :ok <- Connection.validate_opts(connection),
         :ok <- validate_owners(handlers) do
      {:ok, connection}
    end
  end

  defp resolve_handlers(keys) do
    Enum.reduce_while(keys, {:ok, []}, fn key, {:ok, handlers} ->
      case PluginRegistry.fetch(:protocol_handlers, key) do
        {:ok, registration} ->
          {:cont, {:ok, [{registration.module, registration.metadata} | handlers]}}

        :error ->
          {:halt, {:error, {:missing_protocol_handler, key}}}
      end
    end)
    |> case do
      {:ok, handlers} -> {:ok, Enum.reverse(handlers)}
      error -> error
    end
  end

  defp validate_owners(handlers) do
    Enum.reduce_while(handlers, {:ok, %{}}, fn spec, {:ok, owners} ->
      module = if is_tuple(spec), do: elem(spec, 0), else: spec

      with {:ok, options} <- handler_options(module),
           {:ok, owners} <- claim_options(options, module, owners) do
        {:cont, {:ok, owners}}
      else
        error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, _owners} -> :ok
      error -> error
    end
  end

  defp handler_options(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :options, 0),
      do: {:ok, module.options()},
      else: {:error, {:invalid_protocol_handler, module}}
  end

  defp claim_options(options, module, owners) do
    Enum.reduce_while(options, {:ok, owners}, fn option, {:ok, owners} ->
      case Map.fetch(owners, option) do
        {:ok, first} -> {:halt, {:error, {:duplicate_option_owner, option, first, module}}}
        :error -> {:cont, {:ok, Map.put(owners, option, module)}}
      end
    end)
  end
end
