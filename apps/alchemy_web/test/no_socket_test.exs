defmodule AlchemyWeb.NoSocketTest do
  # S2: with alchemy_core already started, starting alchemy_web opens no listener.
  use ExUnit.Case, async: false

  setup do
    on_exit(fn -> Application.stop(:alchemy_web) end)
    :ok
  end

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
