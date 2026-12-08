defmodule AlchemyCharset.MalformedTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])

  test "S8 malformed CHARSET bodies produce no frame and later traffic still arrives" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [
          {@handler, notify: self()},
          {AlchemyCore.TestProtocol.Line, notify: self()}
        ],
        session: {AlchemyCore.TestSession, notify: self()}
      )
      |> Wire.drain_offer()

    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())

    malformed = [
      <<255, 250, 42, 255, 240>>,
      Wire.sb(<<2, "UT">>),
      Wire.sb(<<2, "utf-8">>),
      Wire.sb(<<1>>),
      <<255, 250, 42, 1, 255, 255, "UTF-8", 255, 240>>,
      Wire.sb(<<9>>),
      <<255, 250, 42, 2, 255, 255, "UTF-8", 255, 240>>
    ]

    for body <- malformed do
      assert :ok = TestPipeline.send_bytes(wire, body)
      refute_received {:session_frame, ^conn, {:charset, _}}
      assert Process.alive?(conn)
      Wire.assert_silent(wire)
    end

    assert {:ok, state, _outs} = apply(@handler, :init, [[]])
    assert {:ok, state, _outs} = apply(@handler, :negotiate, [{:do, 42}, state])

    assert {:frames, [], _state} =
             apply(@handler, :decode, [{:subnegotiation, 42, <<2, 255, "UTF-8">>}, state])

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    assert :ok = TestPipeline.send_bytes(wire, "ping\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "ping"}}
  end
end
