defmodule AlchemyEcho.LiveBootTest do
  use ExUnit.Case, async: false

  @manifest Module.concat([AlchemyEcho, Manifest])
  @echo Module.concat([AlchemyEcho])

  test "S11 live boot answers unsolicited DO 1 with WONT and suppress with WILL" do
    assert %{id: :echo} = apply(@manifest, :manifest, [])
    mud_port = Application.fetch_env!(:alchemy_core, :mud_port)
    assert mud_port == String.to_integer(System.fetch_env!("MUD_PORT"))
    assert {:ok, precheck} = :gen_tcp.listen(mud_port, [:binary, active: false, reuseaddr: true])
    :ok = :gen_tcp.close(precheck)

    AlchemyEcho.TestPeer.with_live_peer(
      [
        {:alchemy_core, AlchemyCore.TcpListener,
         [port: mud_port, connection: [protocol_handlers: [:telnet_baseline, :echo]]]}
      ],
      fn peer, result, listener ->
        assert {:ok, _} = result
        assert is_pid(listener)
        {:ok, socket} = :gen_tcp.connect(~c"127.0.0.1", mud_port, [:binary, active: false], 2_000)

        try do
          assert :ok = :gen_tcp.send(socket, <<255, 253, 1>>)
          assert {:ok, <<255, 252, 1>>} = :gen_tcp.recv(socket, 3, 2_000)
          pid = live_connection!(peer)
          assert :ok = :peer.call(peer, @echo, :suppress, [pid])
          assert {:ok, <<255, 251, 1>>} = :gen_tcp.recv(socket, 3, 2_000)
        after
          :gen_tcp.close(socket)
        end
      end
    )
  end

  defp live_connection!(peer) do
    Enum.reduce_while(1..25, nil, fn _, _ ->
      children =
        :peer.call(peer, DynamicSupervisor, :which_children, [AlchemyCore.ConnectionSupervisor])

      case Enum.find(children, fn {_id, pid, _type, _mods} -> is_pid(pid) end) do
        {_id, pid, _type, _mods} ->
          {:halt, pid}

        nil ->
          Process.sleep(20)
          {:cont, nil}
      end
    end) || flunk("live connection did not start")
  end
end
