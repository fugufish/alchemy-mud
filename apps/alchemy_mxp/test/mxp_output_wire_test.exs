defmodule AlchemyMxp.OutputWireTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias AlchemyCore.{Connection, TestPipeline}
  alias AlchemyCore.Telnet.Encoder
  alias AlchemyMxp.{Handler, TestWire}

  test "S5 inactive encode claims plain text and an empty mode-only message" do
    state = disabled()

    assert {:ok, plain, ^state} =
             Handler.encode({:mxp, :open, [{:markup, "<B>a</B>"}, {:text, "<B>"}]}, state)

    assert IO.iodata_to_binary(plain) == "a<B>"

    assert {:ok, empty, ^state} = Handler.encode({:mxp, :reset, []}, state)
    assert IO.iodata_to_binary(empty) == <<>>

    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()

    log =
      capture_log(fn ->
        assert :ok = Connection.push(conn, {:mxp, :secure, [{:markup, "<B>Ada</B>"}]})
        assert :ok = Connection.push(conn, {:mxp, :reset, []})
      end)

    refute log =~ "dropping output"
    assert TestWire.take(wire) == "Ada"
  end

  test "S5 active encode NVT-escapes rendered bytes exactly once" do
    state = yes()
    message = {:mxp, :open, [{:text, "a\nb"}, {:markup, <<255>>}, {:text, <<255>>}]}

    assert {:ok, iodata, ^state} = Handler.encode(message, state)

    assert IO.iodata_to_binary(iodata) ==
             <<27, "[0za\r\nb", 255, 255, 255, 255>>

    assert IO.iodata_to_binary(iodata) ==
             Encoder.escape(<<27, "[0za\nb", 255, 255>>)
  end

  test "S5 active secure tags and locked relock survive one NVT escape" do
    state = yes()

    assert {:ok, secure, ^state} =
             Handler.encode(
               {:mxp, :secure, [{:markup, "<B>"}, {:text, "A&B"}, {:markup, "</B>"}]},
               state
             )

    assert IO.iodata_to_binary(secure) == <<27, "[1z<B>A&amp;B</B>">>

    assert {:ok, locked, ^state} =
             Handler.encode({:mxp, :locked, [{:text, "a\n<B>"}, {:markup, "<I>x</I>"}]}, state)

    assert IO.iodata_to_binary(locked) == <<27, "[2za\r\n", 27, "[2z<B>x">>
  end

  test "S6 wire output removes injected mode sequences and escapes attribute text" do
    state = yes()

    for seq <- ["\e[1z", "\e[3z", "\e[6z", "\e[7z"] do
      assert {:ok, iodata, ^state} =
               Handler.encode({:mxp, :locked, [{:text, "a\n" <> seq}]}, state)

      literal = String.replace(seq, <<27>>, "")
      assert IO.iodata_to_binary(iodata) == <<27, "[2za\r\n", 27, "[2z">> <> literal
    end

    assert {:ok, injected, ^state} =
             Handler.encode(
               {:mxp, :open,
                [{:markup, ~s(<SEND href=")}, {:text, ~s("><B>)}, {:markup, ~s(">)}]},
               state
             )

    assert IO.iodata_to_binary(injected) == <<27, ~s([0z<SEND href="&quot;&gt;&lt;B&gt;">)>>

    assert {:ok, single, ^state} =
             Handler.encode(
               {:mxp, :open, [{:markup, "<SEND href='"}, {:text, "' hint='x"}, {:markup, "'>"}]},
               state
             )

    assert IO.iodata_to_binary(single) == <<27, "[0z<SEND href='&apos; hint=&apos;x'>">>

    assert {:ok, markup_esc, ^state} =
             Handler.encode({:mxp, :secure, [{:markup, "<B>\e[6z</B>"}, {:text, "\e[7z"}]}, state)

    assert IO.iodata_to_binary(markup_esc) == <<27, "[1z<B>[6z</B>[7z">>
  end

  test "S6 invalid MXP messages pass and core drops them while text still flows" do
    state = yes()

    assert {:ok, _iodata, ^state} = Handler.encode({:mxp, :open, [{:text, "a"}]}, state)
    assert :pass = Handler.encode({:mxp, :bogus, []}, state)
    assert :pass = Handler.encode({:mxp, :open, "segments"}, state)
    assert :pass = Handler.encode({:mxp, :open, [{:text, "a"} | :x]}, state)
    assert :pass = Handler.encode({:mxp, :open, [{:nope, "x"}]}, state)
    assert :pass = Handler.encode({:mxp, :open, [{:text, :not_binary}]}, state)
    assert :pass = Handler.encode({:text, "a"}, state)
    assert :pass = Handler.encode({:prompt, "a"}, state)

    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    assert TestWire.take(wire) == TestWire.will()
    assert :ok = TestPipeline.send_bytes(wire, TestWire.do_bytes())
    assert TestWire.take(wire) == TestWire.start_bytes()

    log =
      capture_log(fn ->
        assert :ok = Connection.push(conn, {:mxp, :bogus, []})
        assert :ok = Connection.push(conn, {:mxp, :open, "segments"})
        assert :ok = Connection.push(conn, {:mxp, :open, [{:nope, "x"}]})
      end)

    assert log =~ "dropping output"
    assert TestWire.take(wire) == <<>>

    assert :ok = Connection.push(conn, {:text, "a\nb"})
    assert :ok = Connection.push(conn, {:prompt, "go"})
    assert TestWire.take(wire) == "a\r\nbgo"

    absent =
      TestPipeline.open(:test_transport,
        handlers: [],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    absent_conn = TestPipeline.conn_pid(absent)

    dropped =
      capture_log(fn ->
        assert :ok = Connection.push(absent_conn, {:mxp, :open, [{:text, "a"}]})
      end)

    assert dropped =~ "dropping output"
    assert TestWire.take(absent) == <<>>
  end

  defp yes, do: TestWire.negotiate_state({:do, 91}, TestWire.init_state())

  defp disabled, do: TestWire.negotiate_state({:dont, 91}, TestWire.init_state())
end
