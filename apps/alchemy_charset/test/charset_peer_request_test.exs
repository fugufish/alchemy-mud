defmodule AlchemyCharset.PeerRequestTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.{Connection, TestPipeline}

  @handler Module.concat([AlchemyCharset, Handler])

  test "peer subnegotiation replies are returned as decode outputs" do
    assert {:ok, state, _offer} = apply(@handler, :init, [[]])
    assert {:ok, state, []} = apply(@handler, :negotiate, [{:will, 42}, state])

    assert {:frames, [{:charset, %{status: :agreed, name: "UTF-8"}}],
            [{:subnegotiation, 42, <<2, "utf-8">>}], state} =
             apply(@handler, :decode, [{:subnegotiation, 42, <<1, 32, "utf-8">>}, state])

    assert {:frames, [{:charset, %{status: :rejected, name: nil}}],
            [{:subnegotiation, 42, <<3>>}], state} =
             apply(@handler, :decode, [{:subnegotiation, 42, <<1, 32, "KOI8-R">>}, state])

    assert {:frames, [], [{:subnegotiation, 42, <<5>>}], _state} =
             apply(@handler, :decode, [{:subnegotiation, 42, <<4, 1>>}, state])
  end

  test "S7 a peer REQUEST is accepted while only the peer side is yes" do
    wire = him_only()
    conn = TestPipeline.conn_pid(wire)
    assert_negotiated({:will, 42}, {:wantyes, :empty}, {:yes, :empty})

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<1, 32, "utf-8">>))
    Wire.assert_recv(wire, Wire.accepted("utf-8"))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    assert Connection.info(conn).options[42].local == :wantyes
  end

  test "S7 a settled server REQUEST accepts the peer's us-ascii spelling" do
    {wire, conn} = settled()
    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<1, 32, "KOI8-R", 32, "us-ascii">>))
    Wire.assert_recv(wire, Wire.accepted("us-ascii"))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "US-ASCII"}}}
  end

  test "S7 a peer list with no supported name is REJECTED" do
    {wire, conn} = settled()
    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<1, 32, "KOI8-R">>))
    Wire.assert_recv(wire, Wire.rejected())
    assert_receive {:session_frame, ^conn, {:charset, %{status: :rejected, name: nil}}}
    refute_receive {:session_frame, ^conn, {:charset, %{status: :agreed}}}, 200
  end

  test "S7 a simultaneous peer REQUEST is REJECTED and our REQUEST still agrees" do
    {wire, conn} = request_open()
    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<1, 32, "UTF-8">>))
    Wire.assert_recv(wire, Wire.rejected())
    refute_receive {:session_frame, ^conn, {:charset, _}}, 200

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
  end

  test "S7 two peer REQUESTs in one chunk reply in order" do
    wire = him_only()
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               Wire.sb(<<1, 32, "utf-8">>),
               Wire.sb(<<1, 32, "KOI8-R">>)
             ])

    assert_receive {:session_frame, ^conn, first}
    assert first == {:charset, %{status: :agreed, name: "UTF-8"}}
    assert_receive {:session_frame, ^conn, second}
    assert second == {:charset, %{status: :rejected, name: nil}}
    Wire.assert_recv(wire, Wire.accepted("utf-8"))
    Wire.assert_recv(wire, Wire.rejected())
  end

  test "S7 a same-chunk WONT still delivers the owed ACCEPTED" do
    wire = him_only()
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [Wire.sb(<<1, 32, "utf-8">>), Wire.wont42()])

    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    buffer = recv_until(wire, [Wire.dont42(), Wire.accepted("utf-8")], 2_000)
    assert buffer == Wire.accepted("utf-8") <> Wire.dont42()
  end

  test "a peer REQUEST reply precedes a later unowned option refusal in the same chunk" do
    wire = him_only()
    conn = TestPipeline.conn_pid(wire)
    wont99 = <<255, 252, 99>>

    assert :ok =
             TestPipeline.send_bytes(wire, [Wire.sb(<<1, 32, "utf-8">>), <<255, 253, 99>>])

    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}

    assert recv_until(wire, [Wire.accepted("utf-8"), wont99], 2_000) ==
             Wire.accepted("utf-8") <> wont99
  end

  defp him_only do
    wire = open()
    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    wire
  end

  defp request_open do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    {wire, conn}
  end

  defp settled do
    {wire, conn} = request_open()
    assert :ok = TestPipeline.send_bytes(wire, Wire.rejected())
    assert_receive {:session_frame, ^conn, {:charset, %{status: :rejected, name: nil}}}
    {wire, conn}
  end

  defp assert_negotiated(event, us, him) do
    assert_receive {:alchemy_charset, :negotiated, ^event, negotiated}
    assert negotiated == %{us: us, him: him}
  end

  defp recv_until(wire, needles, timeout) do
    recv_until(wire, <<>>, needles, System.monotonic_time(:millisecond) + timeout)
  end

  defp recv_until(wire, buffer, needles, deadline) do
    if Enum.all?(needles, &String.contains?(buffer, &1)) do
      buffer
    else
      remaining = deadline - System.monotonic_time(:millisecond)
      assert remaining > 0, "timed out waiting for #{inspect(needles)}, got #{inspect(buffer)}"
      assert {:ok, chunk} = TestPipeline.recv(wire, remaining)
      recv_until(wire, buffer <> chunk, needles, deadline)
    end
  end

  defp open do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    Wire.drain_offer(wire)
  end
end
