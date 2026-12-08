defmodule AlchemyCharset.CoreRegressionTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])

  test "S10 split option and sibling bytes match a single write, then ACCEPTED does too" do
    split = open()
    control = open()
    bytes = <<255, 253, 0, 255, 250, 201, "a", 255, 255, "b", 255, 240>>

    for <<byte <- bytes>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, bytes)
    Wire.assert_recv(split, <<255, 251, 0>>)
    Wire.assert_recv(control, <<255, 251, 0>>)
    Wire.assert_silent(split)
    Wire.assert_silent(control)

    split_conn = TestPipeline.conn_pid(split)
    control_conn = TestPipeline.conn_pid(control)
    assert_receive {:session_frame, ^split_conn, {:sibling_sb, <<"a", 255, "b">>}}
    assert_receive {:session_frame, ^control_conn, {:sibling_sb, <<"a", 255, "b">>}}

    assert :ok = TestPipeline.send_bytes(split, Wire.do42())
    assert :ok = TestPipeline.send_bytes(control, Wire.do42())
    Wire.assert_recv(split, Wire.request())
    Wire.assert_recv(control, Wire.request())

    accepted = Wire.sb(<<2, "UTF-8">>)
    for <<byte <- accepted>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, accepted)

    assert_receive {:session_frame, ^split_conn, {:charset, %{status: :agreed, name: "UTF-8"}}}

    assert_receive {:session_frame, ^control_conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
  end

  test "S10 an escaped IAC IAC in a line becomes one byte" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:test_line, <<"x", 255, "y">>}}
  end

  test "S10 oversized subnegotiations truncate and a later line still arrives" do
    wire = open(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("B", 4_096),
               <<255, 240>>
             ])

    assert_receive {:session_frame, ^conn, {:sibling_sb, payload}}
    assert byte_size(payload) == 1_024
    assert payload == :binary.copy("B", 1_024)
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still here"}}

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    Wire.assert_silent(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 42>>,
               <<2>> <> :binary.copy("A", 4_095),
               <<255, 240>>
             ])

    refute_receive {:session_frame, ^conn, {:charset, _}}, 200
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:test_line, "still here"}}
  end

  test "S10 repeated positive verbs for an unowned option are refused" do
    wire = open()

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 99>>)
      Wire.assert_recv(wire, <<255, 252, 99>>)
    end

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 99>>)
      Wire.assert_recv(wire, <<255, 254, 99>>)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 99, 255, 252, 99>>)
    Wire.assert_silent(wire)
    refute_received {:alchemy_charset, _, _, _}
    refute_received {:alchemy_telnet, _, _, _}
  end

  defp open(overrides \\ []) do
    options = [
      handlers: [
        {@handler, notify: self()},
        {AlchemyTelnet.Handler, notify: self()},
        {AlchemyCore.TestProtocol.Line, notify: self()},
        {AlchemyCharset.TestSibling, notify: self()}
      ],
      session: {AlchemyCore.TestSession, notify: self()}
    ]

    wire = TestPipeline.open(:test_transport, Keyword.merge(options, overrides))
    Wire.drain_offer(wire)
  end
end
