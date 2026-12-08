defmodule AlchemyGmcp.MalformedTest do
  use ExUnit.Case, async: true
  import AlchemyGmcp.Wire

  test "S6 malformed GMCP is claimed without a frame and later traffic survives" do
    wire =
      open_enabled(
        handlers: [
          {handler(), notify: self()},
          {AlchemyGmcp.TestSibling, notify: self()}
        ]
      )

    conn = conn(wire)

    send_bytes(wire, sb(~s(Core.Supports.Set ["Char 1"])))
    assert gmcp_frame(wire).supports == %{"char" => 1}

    for body <- [
          "Core.Hello {",
          "Core",
          "",
          "Core.",
          ".Hello",
          "Core.Hello ",
          "Core.Supports.Set ["
        ] do
      send_bytes(wire, sb(body))
      no_gmcp_frame(wire)
      refute_received {:sibling, :decoded, {:subnegotiation, 201, _}}
      assert Process.alive?(conn), "connection died on #{inspect(body)}"
    end

    ping = gmcp_frame_after(wire, "Core.Ping")
    assert ping.message == "Core.Ping"
    assert ping.data == :absent
    assert ping.supports == %{"char" => 1}

    send_bytes(wire, "look\r\n")
    assert_receive {:session_frame, ^conn, {:line, "look"}}, 1_000
    assert Process.alive?(conn)
  end

  defp gmcp_frame_after(wire, body) do
    send_bytes(wire, sb(body))
    gmcp_frame(wire)
  end
end
