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
         {:ok, handlers} <-
           assemble_handlers(registered, Keyword.get(connection, :handlers, [])),
         connection = Keyword.put(connection, :handlers, handlers),
         :ok <- Connection.validate_opts(connection),
         :ok <- validate_owners(handlers) do
      {:ok, connection}
    end
  end

  # A non-list stays unchanged so Connection.validate_opts/1 returns
  # {:invalid_option, :handlers, value} instead of enumerating it.
  defp assemble_handlers(_registered, handlers) when not is_list(handlers) do
    {:ok, handlers}
  end

  defp assemble_handlers(registered, handlers) do
    with {:ok, direct} <- normalize_handlers(handlers),
         {:ok, handlers} <- overlay_handlers(registered, direct) do
      {:ok, handlers}
    end
  end

  defp normalize_handlers(specs) do
    Enum.reduce_while(specs, {:ok, []}, fn spec, {:ok, acc} ->
      case normalize_handler(spec) do
        {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, handlers} -> {:ok, Enum.reverse(handlers)}
      error -> error
    end
  end

  defp normalize_handler(module) when is_atom(module), do: {:ok, module}

  defp normalize_handler({module, opts} = spec) when is_list(opts) do
    if Keyword.keyword?(opts) do
      {:ok, {module, opts}}
    else
      {:error, {:invalid_protocol_handler, spec}}
    end
  end

  defp normalize_handler(%{module: module} = spec) when not is_struct(spec) do
    opts = spec |> Map.delete(:module) |> Map.to_list()

    if Keyword.keyword?(opts) do
      {:ok, {module, opts}}
    else
      {:error, {:invalid_protocol_handler, spec}}
    end
  end

  defp normalize_handler(spec), do: {:error, {:invalid_protocol_handler, spec}}

  defp overlay_handlers(registered, direct) do
    Enum.reduce_while(direct, {:ok, registered, MapSet.new()}, fn spec,
                                                                  {:ok, handlers, overlaid} ->
      case apply_direct(spec, handlers, registered, overlaid) do
        {:ok, handlers, overlaid} -> {:cont, {:ok, handlers, overlaid}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, handlers, _overlaid} -> {:ok, handlers}
      error -> error
    end
  end

  # The first direct {module, opts} supplies offer: and notify: for a module
  # already resolved from protocol_handlers:. It replaces that entry in place.
  # A later direct entry for the same module is appended so ownership validation
  # still reports the duplicate.
  defp apply_direct({module, opts} = spec, handlers, registered, overlaid) do
    if registered_module?(registered, module) and not MapSet.member?(overlaid, module) do
      case overlay_registered(handlers, module, opts) do
        {:ok, handlers} -> {:ok, handlers, MapSet.put(overlaid, module)}
        {:error, _reason} = error -> error
      end
    else
      {:ok, handlers ++ [spec], overlaid}
    end
  end

  defp apply_direct(spec, handlers, _registered, overlaid) do
    {:ok, handlers ++ [spec], overlaid}
  end

  defp registered_module?(registered, module) do
    Enum.any?(registered, fn
      {^module, _metadata} -> true
      _other -> false
    end)
  end

  defp overlay_registered([{module, metadata} | rest], module, opts) do
    if Keyword.keyword?(metadata) do
      {:ok, [{module, Keyword.merge(metadata, opts)} | rest]}
    else
      {:error, {:invalid_protocol_handler, {module, metadata}}}
    end
  end

  defp overlay_registered([entry | rest], module, opts) do
    with {:ok, rest} <- overlay_registered(rest, module, opts) do
      {:ok, [entry | rest]}
    end
  end

  defp overlay_registered([], module, _opts) do
    {:error, {:invalid_protocol_handler, module}}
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
