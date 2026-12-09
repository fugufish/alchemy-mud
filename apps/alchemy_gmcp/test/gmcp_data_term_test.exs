defmodule AlchemyGmcp.DataTermTest do
  use ExUnit.Case, async: false

  import AlchemyGmcp.Wire
  import ExUnit.CaptureLog

  alias AlchemyCore.Connection
  alias AlchemyGmcp.Handler

  @drop_warning "dropping output no protocol handler encodes"

  test "S1 a supported Room.Info data term is written as SB 201" do
    wire = open_enabled()
    send_bytes(wire, sb(~s(Core.Supports.Set ["Room 1"])))

    assert :ok = Connection.push(conn(wire), data_term())
    assert recv_exact(wire, room_info_sb()) == room_info_sb()
  end

  test "S2 a package absent from Core.Supports is unclaimed and silent" do
    {state, frame} = enabled_state(~s(Core.Supports.Set ["Char 1"]))
    assert frame.supports == %{"char" => 1}
    assert :pass = Handler.encode(data_term(), state)

    wire = open_enabled()
    send_bytes(wire, sb(~s(Core.Supports.Set ["Char 1"])))

    log =
      capture_log(fn ->
        assert :ok = Connection.push(conn(wire), data_term())
      end)

    no_bytes(wire)
    refute log =~ @drop_warning
  end

  test "S8 option 201 off leaves the data term unclaimed and silent" do
    assert :pass = Handler.encode(data_term(), disabled_state())

    wire = open()
    assert recv_exact(wire, will201()) == will201()

    log =
      capture_log(fn ->
        assert :ok = Connection.push(conn(wire), data_term())
      end)

    no_bytes(wire)
    refute log =~ @drop_warning
  end

  test "S9 supports are read again after Core.Supports.Remove" do
    wire = open_enabled()
    send_bytes(wire, sb(~s(Core.Supports.Set ["Room 1"])))
    assert :ok = Connection.push(conn(wire), data_term())
    first = read_available(wire, byte_size(room_info_sb()))

    send_bytes(wire, sb(~s(Core.Supports.Remove ["Room"])))

    log =
      capture_log(fn ->
        assert :ok = Connection.push(conn(wire), data_term())
      end)

    second = recv(wire, 200)

    assert {first, second, log =~ @drop_warning} == {room_info_sb(), :timeout, false}
  end

  describe "regressions" do
    test "encode/2 passes a payload whose JSON encoder raises" do
      assert :pass =
               Handler.encode({:data, "Room.Info", %AlchemyGmcp.RaisingPayload{}}, room_state())
    end

    test "a raising JSON encoder writes nothing and leaves the connection alive" do
      wire = open_enabled()
      send_bytes(wire, sb(~s(Core.Supports.Set ["Room 1"])))

      assert :ok =
               Connection.push(conn(wire), {:data, "Room.Info", %AlchemyGmcp.RaisingPayload{}})

      no_bytes(wire)
      assert Process.alive?(conn(wire))
      assert :ok = Connection.push(conn(wire), data_term())
      assert recv_exact(wire, room_info_sb()) == room_info_sb()
    end

    test "encode/2 passes an invalid one-segment name" do
      assert :pass = Handler.encode({:data, "Room", %{"name" => "Plaza"}}, room_state())
    end

    test "encode/2 passes a non-UTF-8 name without raising" do
      state = room_state()

      result =
        try do
          Handler.encode({:data, <<"Room.", 0xFF>>, %{}}, state)
        rescue
          exception -> {:raised, Exception.message(exception)}
        end

      assert result == :pass
    end

    test "encode/2 passes an unencodable payload" do
      assert :pass = Handler.encode({:data, "Room.Info", self()}, room_state())
    end

    test "encode/2 passes when option 201 is off even if supports lists the package" do
      assert :pass =
               Handler.encode(data_term(), %{disabled_state() | supports: %{"room" => 1}})
    end
  end

  defp data_term, do: {:data, "Room.Info", %{"name" => "Plaza"}}

  defp room_info_sb, do: sb(~s(Room.Info {"name":"Plaza"}))

  defp room_state do
    {state, frame} = enabled_state(~s(Core.Supports.Set ["Room 1"]))
    assert frame.supports["room"] == 1
    state
  end

  defp enabled_state(body) do
    assert {:ok, state, _will} = Handler.init([])
    assert {:ok, state, _outs} = Handler.negotiate({:do, 201}, state)

    assert {:frames, [{:gmcp, frame}], state} =
             Handler.decode({:subnegotiation, 201, body}, state)

    {state, frame}
  end

  defp disabled_state do
    assert {:ok, state, _will} = Handler.init([])
    assert {:ok, state, _outs} = Handler.negotiate({:dont, 201}, state)

    assert {:frames, [], ^state} =
             Handler.decode({:subnegotiation, 201, ~s(Core.Supports.Set ["Room 1"])}, state)

    state
  end

  defp read_available(wire, count, acc \\ <<>>)

  defp read_available(_wire, count, acc) when byte_size(acc) >= count, do: acc

  defp read_available(wire, count, acc) do
    case recv(wire) do
      {:ok, chunk} -> read_available(wire, count, acc <> chunk)
      :timeout -> acc
      other -> flunk("socket read failed: #{inspect(other)}")
    end
  end
end
