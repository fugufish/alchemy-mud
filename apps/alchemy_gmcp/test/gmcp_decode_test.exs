defmodule AlchemyGmcp.DecodeTest do
  use ExUnit.Case, async: true
  import AlchemyGmcp.Wire

  defp frame(message, data, core) do
    %{message: message, data: data, supports: %{}, supported: false, core: core}
  end

  test "S3 name and JSON split at the first space, no-JSON stays representable" do
    wire = open_enabled()

    send_bytes(wire, sb(~s(Core.Hello {"client":"Mudlet"})))
    assert gmcp_frame(wire) == frame("Core.Hello", {:json, %{"client" => "Mudlet"}}, :hello)

    send_bytes(wire, sb("Core.Ping"))
    assert gmcp_frame(wire) == frame("Core.Ping", :absent, nil)

    send_bytes(wire, sb("Core.Ping null"))
    assert gmcp_frame(wire) == frame("Core.Ping", {:json, nil}, nil)

    send_bytes(wire, sb(~s(Core.Ping  {"a":1})))
    assert gmcp_frame(wire) == frame("Core.Ping", {:json, %{"a" => 1}}, nil)
  end

  test "S3 SB 201 before DO 201 yields no frame; after DO 201 it does" do
    wire = open()
    assert recv_exact(wire, will201()) == will201()
    hello = sb(~s(Core.Hello {"client":"Mudlet"}))

    send_bytes(wire, hello)
    no_gmcp_frame(wire)
    assert Process.alive?(conn(wire))

    send_bytes(wire, do201())
    assert local(wire, 201) == :yes
    send_bytes(wire, hello)
    assert gmcp_frame(wire) == frame("Core.Hello", {:json, %{"client" => "Mudlet"}}, :hello)
  end

  test "S5 literal 0xFF in the name survives an IAC IAC split across writes" do
    body = <<"Core.He", 255, "llo">>
    bytes = sb(body)
    assert bytes == <<255, 250, 201, "Core.He", 255, 255, "llo", 255, 240>>
    {first, second} = :erlang.split_binary(bytes, 11)
    assert :binary.last(first) == 255 and :binary.first(second) == 255
    expected = frame(body, :absent, nil)

    split = open_enabled()
    send_bytes(split, first)
    send_bytes(split, second)
    assert gmcp_frame(split) == expected

    control = open_enabled()
    send_bytes(control, bytes)
    assert gmcp_frame(control) == expected

    split_conn = conn(split)
    send_bytes(split, "ok\r\n")
    assert_receive {:session_frame, ^split_conn, {:line, "ok"}}, 1_000
    assert Process.alive?(split_conn)
  end
end
