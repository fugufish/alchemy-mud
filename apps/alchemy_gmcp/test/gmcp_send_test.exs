defmodule AlchemyGmcp.SendTest do
  use ExUnit.Case, async: true
  import AlchemyGmcp.Wire
  alias AlchemyCore.Connection

  @gmcp Module.concat(["AlchemyGmcp"])

  defmodule GoSession do
    @moduledoc false
    @behaviour Alchemy.Session
    @gmcp Module.concat(["AlchemyGmcp"])

    @impl true
    def init(_context, _opts), do: {:ok, nil, []}

    @impl true
    def handle_frame({:line, "go"}, state) do
      {:ok, term} = apply(@gmcp, :outbound, ["Core.Ping"])
      {:ok, state, [term]}
    end

    def handle_frame(_frame, state), do: {:ok, state, []}
  end

  defp gmcp_send(args), do: apply(@gmcp, :send, args)

  test "S7 send/2 and send/3 queue exact SB 201 bytes" do
    wire = open_enabled()
    conn = conn(wire)

    assert :ok = gmcp_send([conn, "Core.Ping"])
    expected = sb("Core.Ping")
    assert recv_exact(wire, expected) == expected

    assert :ok = gmcp_send([conn, "Char.Vitals", %{"hp" => 1}])
    expected = sb(~s(Char.Vitals {"hp":1}))
    assert recv_exact(wire, expected) == expected

    assert :ok = gmcp_send([conn, "Core.Ping", nil])
    expected = sb("Core.Ping null")
    assert recv_exact(wire, expected) == expected
  end

  test "S7 invalid names and unencodable data return {:error, :invalid} and queue nothing" do
    wire = open_enabled()
    conn = conn(wire)

    for args <- [
          [conn, "Core", %{}],
          [conn, "Core.Hello extra"],
          [conn, "Core.Hello", self()],
          [conn, "Char.Note", <<255>>],
          [conn, "Char.Note", %{"t" => <<255>>}]
        ] do
      assert gmcp_send(args) == {:error, :invalid}, "expected invalid for #{inspect(args)}"
      no_bytes(wire)
    end
  end

  test "S7 send before DO 201 returns :ok and writes nothing" do
    wire = open()
    assert recv_exact(wire, will201()) == will201()
    assert :ok = gmcp_send([conn(wire), "Core.Ping"])
    no_bytes(wire)
  end

  test "S7 encode/2 doubles 0xFF in an already-built SB body" do
    wire = open_enabled()

    assert :ok =
             Connection.push(conn(wire), {:alchemy_gmcp, :send, <<"Char.Note ", 255, "x">>})

    expected = <<255, 250, 201, "Char.Note ", 255, 255, "x", 255, 240>>
    assert recv_exact(wire, expected) == expected
  end

  test "S7 a session returns the outbound term from handle_frame/2" do
    wire = open_enabled(session: GoSession)
    send_bytes(wire, "go\r\n")
    expected = sb("Core.Ping")
    assert recv_exact(wire, expected) == expected
  end
end
