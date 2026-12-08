defmodule AlchemyGmcp.CoexistenceTest do
  use ExUnit.Case, async: true
  import AlchemyGmcp.Wire

  defp open_stack(overrides \\ []) do
    handlers = [
      {handler(), notify: self()},
      {AlchemyTelnet.Handler, notify: self()},
      {AlchemyGmcp.TestSibling, notify: self()},
      {AlchemyCore.TestProtocol.Line, notify: self()}
    ]

    wire = open(Keyword.merge([handlers: handlers], overrides))
    assert recv_exact(wire, will201()) == will201()
    wire
  end

  defp exact(wire, bytes), do: assert(recv_exact(wire, bytes) == bytes)

  test "S8 GMCP, Telnet baseline, and a sibling each own only their traffic" do
    wire = open_stack()
    conn = conn(wire)

    send_bytes(wire, sb("Core.Ping"))
    no_gmcp_frame(wire)
    refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}

    send_bytes(wire, do201())
    assert_receive {:alchemy_gmcp, :negotiated, {:do, 201}, {:yes, :empty}}, 1_000
    assert local(wire, 201) == :yes
    refute_received {:alchemy_telnet, :negotiated, {_, 201}, _}
    refute_received {:sibling, :negotiated, {_, 201}}

    send_bytes(wire, <<255, 253, 0>>)
    exact(wire, <<255, 251, 0>>)
    assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}, 1_000
    refute_received {:sibling, :negotiated, {_, 0}}

    send_bytes(wire, <<255, 253, 3>>)
    exact(wire, <<255, 251, 3>>)

    send_bytes(wire, <<255, 253, 6>>)
    exact(wire, <<255, 251, 6, 255, 252, 6>>)

    send_bytes(wire, <<255, 253, 202>>)
    exact(wire, <<255, 251, 202>>)
    assert_receive {:sibling, :negotiated, {:do, 202}}, 1_000

    send_bytes(wire, sb("Core.Ping"))
    assert gmcp_frame(wire).message == "Core.Ping"
    refute_received {:session_frame, ^conn, {:gmcp, _}}
    refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}

    send_bytes(wire, sb("Core.Hello {"))
    no_gmcp_frame(wire)
    refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}

    send_bytes(wire, <<255, 250, 202, "a", 255, 255, "b", 255, 240>>)
    assert_receive {:session_frame, ^conn, {:sibling_sb, <<"a", 255, "b">>}}, 1_000
    no_gmcp_frame(wire)

    send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:test_line, <<"x", 255, "y">>}}, 1_000

    for _ <- 1..3 do
      send_bytes(wire, <<255, 253, 99>>)
      exact(wire, <<255, 252, 99>>)
    end

    for _ <- 1..3 do
      send_bytes(wire, <<255, 251, 99>>)
      exact(wire, <<255, 254, 99>>)
    end

    send_bytes(wire, <<255, 254, 99, 255, 252, 99>>)
    no_bytes(wire)
    refute_receive {:alchemy_gmcp, :negotiated, _, _}, 200

    for opt <- [0, 3, 6, 99, 202] do
      refute_received {:alchemy_gmcp, :negotiated, {_, ^opt}, _}
    end

    send_bytes(wire, "still\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still"}}, 1_000
  end

  test "S8 byte-at-a-time input matches one chunk" do
    bytes = <<255, 253, 0, 255, 250, 202, "a", 255, 255, "b", 255, 240>>
    split = open_stack()
    control = open_stack()

    for <<byte <- bytes>>, do: send_bytes(split, <<byte>>)
    send_bytes(control, bytes)

    for wire <- [split, control] do
      conn = conn(wire)
      exact(wire, <<255, 251, 0>>)
      assert_receive {:session_frame, ^conn, {:sibling_sb, <<"a", 255, "b">>}}, 1_000
      assert_receive {:alchemy_telnet, :negotiated, {:do, 0}, {:yes, :empty}}, 1_000
    end
  end

  test "S8 oversized SB truncates for the sibling and yields no GMCP frame" do
    wire = open_stack(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = conn(wire)
    send_bytes(wire, do201())
    assert local(wire, 201) == :yes

    send_bytes(wire, [<<255, 250, 202>>, :binary.copy("A", 4_096), <<255, 240>>])
    assert_receive {:session_frame, ^conn, {:sibling_sb, payload}}, 1_000
    assert payload == :binary.copy("A", 1_024)

    send_bytes(wire, [<<255, 250, 201>>, :binary.copy("A", 4_096), <<255, 240>>])
    no_gmcp_frame(wire)
    refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}

    send_bytes(wire, "still\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still"}}, 1_000
  end
end
