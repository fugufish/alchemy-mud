defmodule AlchemyMssp.Handler do
  @moduledoc """
  Negotiates MSSP, Telnet option 70.

  `init/1` offers `WILL 70`. Core keeps the Q-method state and calls this
  handler only when that state changes. A `DO 70` that turns the option on
  gets one subnegotiation, built at that moment. This handler never emits
  `WONT`; core sends that itself when the client refuses.
  """

  @behaviour Alchemy.Protocol.Handler

  require Logger

  alias AlchemyMssp.Payload
  alias AlchemyMssp.Status.Default

  @option 70
  @app :alchemy_mssp
  @default_name "Alchemy"
  @reserved ["NAME", "PLAYERS", "UPTIME"]

  @impl true
  def options, do: [@option]

  @impl true
  def init(opts) do
    opts = if Keyword.keyword?(opts), do: opts, else: []
    {:ok, %{opts: opts, notify: opts[:notify]}, [{:will, @option}]}
  end

  @impl true
  def negotiate({_verb, @option} = event, state) do
    outs =
      case event do
        {:do, @option} ->
          [{:will, @option}, {:subnegotiation, @option, payload(state.opts)}]

        _ ->
          []
      end

    notify(state, event)
    {:ok, state, outs}
  end

  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass

  defp payload(opts) do
    variables = [
      {"NAME", server_name(opts)},
      {"PLAYERS", read_status(opts, :players)},
      {"UPTIME", read_status(opts, :uptime)}
      | configured_variables(opts)
    ]

    {body, dropped} = Payload.build(variables)
    Enum.each(dropped, &warn_dropped/1)
    body
  end

  defp server_name(opts) do
    case setting(opts, :name, @default_name) do
      name when is_binary(name) or is_integer(name) ->
        case Payload.build([{"NAME", name}]) do
          {_body, []} -> name
          {_body, _dropped} -> default_name()
        end

      _other ->
        default_name()
    end
  end

  defp default_name do
    Logger.warning("MSSP dropping configured NAME; using Alchemy")
    @default_name
  end

  defp configured_variables(opts) do
    case setting(opts, :variables, []) do
      variables when is_list(variables) ->
        variables
        |> collect_entries([])
        |> Enum.flat_map(&accept_variable/1)

      _other ->
        Logger.warning("MSSP dropping :variables because it is not a list")
        []
    end
  end

  # Enum and Payload.build/1 both raise on an improper list. Keep each head
  # and stop at the non-list tail.
  defp collect_entries([], acc), do: Enum.reverse(acc)

  defp collect_entries([entry | tail], acc) when is_list(tail) do
    collect_entries(tail, [entry | acc])
  end

  defp collect_entries([entry | _tail], acc) do
    Logger.warning("MSSP dropping the remainder of :variables because it is an improper list")
    Enum.reverse([entry | acc])
  end

  defp accept_variable({name, value}) do
    cond do
      name in @reserved ->
        Logger.warning("MSSP dropping reserved variable #{inspect(name)}")
        []

      improper_list?(value) ->
        Logger.warning("MSSP dropping variable #{inspect(name)}")
        []

      true ->
        [{name, value}]
    end
  end

  defp accept_variable(_other) do
    Logger.warning("MSSP dropping a variable that is not a {name, value} pair")
    []
  end

  defp improper_list?(list) when is_list(list), do: not proper_list?(list)
  defp improper_list?(_other), do: false

  defp proper_list?([]), do: true
  defp proper_list?([_head | tail]), do: proper_list?(tail)
  defp proper_list?(_other), do: false

  defp read_status(opts, field) do
    try do
      {module, arg} = setting(opts, :status, {Default, []})

      case call_status(module, field, arg) do
        value when is_integer(value) and value >= 0 ->
          value

        _other ->
          Logger.warning(
            "MSSP status #{inspect(field)} is not a non-negative integer; using the default source"
          )

          call_status(Default, field, [])
      end
    catch
      kind, reason ->
        Logger.warning(status_failure(field, kind, reason))
        call_status(Default, field, [])
    end
  end

  defp call_status(module, :players, arg), do: module.players(arg)
  defp call_status(module, :uptime, arg), do: module.uptime(arg)

  defp status_failure(field, kind, reason) do
    detail = if is_exception(reason), do: Exception.message(reason), else: inspect(reason)
    "MSSP status #{field} failed (#{kind}): #{detail}; using the default source"
  end

  defp warn_dropped(name) do
    Logger.warning("MSSP dropping variable #{inspect(name)}")
  end

  defp setting(opts, key, default) do
    case Keyword.fetch(opts, key) do
      {:ok, value} -> value
      :error -> Application.get_env(@app, key, default)
    end
  end

  defp notify(%{notify: pid}, event) when is_pid(pid) do
    send(pid, {:alchemy_mssp, :negotiated, event})
  end

  defp notify(_state, _event), do: :ok
end
