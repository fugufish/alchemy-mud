defmodule AlchemyCharset.NegotiationTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.{Connection, TestPipeline}

  @handler Module.concat([AlchemyCharset, Handler])

  test "S2 case A DO then WILL settles and repeated positives stay silent" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert_negotiated({:do, 42}, {:yes, :empty}, {:wantyes, :empty})
    assert Connection.info(conn).options[42].local == :yes

    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    assert_negotiated({:will, 42}, {:yes, :empty}, {:yes, :empty})
    assert Connection.info(conn).options[42].remote == :yes

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    refute_received {:alchemy_charset, :negotiated, _, _}
  end

  test "S2 case B refusal disables both sides and a later DO sends a new REQUEST" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.dont42())
    Wire.assert_silent(wire)
    assert_negotiated({:dont, 42}, {:no, :empty}, {:wantyes, :empty})
    assert Connection.info(conn).options[42].local == :no

    assert :ok = TestPipeline.send_bytes(wire, Wire.wont42())
    Wire.assert_silent(wire)
    assert_negotiated({:wont, 42}, {:no, :empty}, {:no, :empty})
    assert Connection.info(conn).options[42].remote == :no

    for _ <- 1..2 do
      assert :ok = TestPipeline.send_bytes(wire, Wire.dont42())
      assert :ok = TestPipeline.send_bytes(wire, Wire.wont42())
    end

    Wire.assert_silent(wire)
    refute_received {:alchemy_charset, :negotiated, _, _}

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    refute_received {:session_frame, ^conn, {:charset, _}}

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.will42())
    Wire.assert_recv(wire, Wire.request())

    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_recv(wire, Wire.do42())
    Wire.assert_silent(wire)
  end

  test "S2 case C WONT after REQUEST leaves that REQUEST open" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert Connection.info(conn).options[42].local == :yes
    assert_negotiated({:do, 42}, {:yes, :empty}, {:wantyes, :empty})

    assert :ok = TestPipeline.send_bytes(wire, Wire.wont42())
    Wire.assert_silent(wire)
    assert Connection.info(conn).options[42].remote == :no
    refute_received {:session_frame, ^conn, {:charset, _}}
    assert_negotiated({:wont, 42}, {:yes, :empty}, {:no, :empty})

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    Wire.assert_silent(wire)
  end

  test "S2 case C WONT before DO sends no REQUEST" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.wont42())
    Wire.assert_silent(wire)
    assert Connection.info(conn).options[42].remote == :no
    refute_received {:session_frame, ^conn, {:charset, _}}
  end

  test "S2 case D WONT after both sides are yes leaves the REQUEST open" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
    assert Connection.info(conn).options[42].remote == :yes

    assert :ok = TestPipeline.send_bytes(wire, Wire.wont42())
    Wire.assert_recv(wire, Wire.dont42())
    assert Connection.info(conn).options[42].remote == :no
    assert_negotiated({:wont, 42}, {:yes, :empty}, {:no, :empty})
    refute_received {:session_frame, ^conn, {:charset, _}}

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    Wire.assert_silent(wire)
  end

  test "S2 case E a him timeout leaves an accepted REQUEST open" do
    wire = open(negotiation_timeout_ms: 400)
    conn = TestPipeline.conn_pid(wire)

    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())

    assert_receive {:alchemy_charset, :negotiated, {:timeout, 42}, negotiated}, 1_000
    assert negotiated == %{us: {:yes, :empty}, him: {:no, :empty}}

    info = Connection.info(conn).options[42]
    assert info.local == :yes
    assert info.remote == :no

    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, "UTF-8">>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: "UTF-8"}}}
    Wire.assert_silent(wire)
  end

  defp assert_negotiated(event, us, him) do
    assert_receive {:alchemy_charset, :negotiated, ^event, negotiated}
    assert negotiated == %{us: us, him: him}
  end

  defp open(overrides \\ []) do
    {handlers, overrides} = Keyword.pop(overrides, :handlers, [{@handler, notify: self()}])

    wire =
      TestPipeline.open(
        :test_transport,
        Keyword.merge(
          [handlers: handlers, session: {AlchemyCore.TestSession, notify: self()}],
          overrides
        )
      )

    Wire.drain_offer(wire)
  end
end
