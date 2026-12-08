defmodule AlchemyWeb.NoSocketTest do
  # S11: with the committed `config :alchemy_runtime, :plugins, []` left
  # unmodified, the ordinary (non-peer) suite boot starts no plugin child,
  # no AlchemyWeb.Supervisor, and opens no listening socket for WEB_PORT.
  use ExUnit.Case, async: false

  setup do
    started_phoenix? = :phoenix in started_apps()
    started_bandit? = :bandit in started_apps()
    started_jason? = :jason in started_apps()

    on_exit(fn ->
      Application.stop(:alchemy_web)
      unless started_jason?, do: Application.stop(:jason)
      unless started_bandit?, do: Application.stop(:bandit)
      unless started_phoenix?, do: Application.stop(:phoenix)
    end)

    :ok
  end

  defp started_apps, do: Enum.map(Application.started_applications(), &elem(&1, 0))

  test "starting alchemy_web opens no listening socket" do
    assert {:ok, _} = Application.ensure_all_started(:alchemy_core)
    _ = Application.stop(:alchemy_web)

    before = listening_sockets()
    assert {:ok, _} = Application.ensure_all_started(:alchemy_web)
    after_set = listening_sockets()

    only_before = MapSet.difference(before, after_set)
    only_after = MapSet.difference(after_set, before)

    assert MapSet.equal?(before, after_set), """
    listening sockets changed
    before only: #{inspect(MapSet.to_list(only_before))}
    after only: #{inspect(MapSet.to_list(only_after))}
    """
  end

  test "S11: the suite's own plugin supervisor has no children and no named web supervisor" do
    assert {:ok, _} = Application.ensure_all_started(:alchemy_core)

    assert Supervisor.which_children(AlchemyCore.PluginSupervisor) == []
    assert Process.whereis(Module.concat(["AlchemyWeb", "Supervisor"])) == nil

    before = listening_sockets()
    assert {:ok, _} = Application.ensure_all_started(:alchemy_web)
    after_set = listening_sockets()

    assert MapSet.equal?(before, after_set),
           "expected no new listening socket from starting :alchemy_web under the suite's committed empty plugin list"
  end

  defp listening_sockets do
    inet = :erlang.ports() |> Enum.flat_map(&inet_listen_entry/1)
    sockets = :socket.which_sockets(:tcp) |> Enum.flat_map(&socket_listen_entry/1)
    MapSet.new(inet ++ sockets)
  end

  defp inet_listen_entry(port) do
    with {:name, ~c"tcp_inet"} <- :erlang.port_info(port, :name),
         {:ok, flags} <- listen_flags(port),
         true <- listening_flags?(flags) do
      [{:inet, port}]
    else
      _ -> []
    end
  end

  # A socket that closes during inspection is skipped.
  defp listen_flags(port) do
    :prim_inet.getstatus(port)
  rescue
    _ -> :error
  end

  defp listening_flags?(flags) when is_list(flags) do
    :listen in flags or :accepting in flags
  end

  defp listening_flags?(_flags), do: false

  defp socket_listen_entry(sock) do
    case socket_info(sock) do
      info when is_map(info) ->
        acceptors = Map.get(info, :num_acceptors, 0)

        cond do
          is_integer(acceptors) and acceptors > 0 -> [{:socket, sock}]
          accepting_socket?(sock) -> [{:socket, sock}]
          true -> []
        end

      _ ->
        []
    end
  end

  defp socket_info(sock) do
    :socket.info(sock)
  rescue
    _ -> :error
  end

  defp accepting_socket?(sock) do
    match?({:ok, true}, :socket.getopt(sock, {:socket, :acceptconn}))
  rescue
    _ -> false
  end
end
