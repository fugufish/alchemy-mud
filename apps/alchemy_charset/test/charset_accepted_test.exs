defmodule AlchemyCharset.AcceptedTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])

  test "S4 exact ACCEPTED UTF-8 and US-ASCII each agree once" do
    assert_agreed(open(), "UTF-8")
    assert_agreed(open(), "US-ASCII")

    assert {:ok, state, _outs} = apply(@handler, :init, [[]])
    assert {:ok, state, _outs} = apply(@handler, :negotiate, [{:do, 42}, state])

    assert {:frames, [{:charset, %{status: :agreed, name: "UTF-8"}}], _state} =
             apply(@handler, :decode, [{:subnegotiation, 42, <<2, "UTF-8">>}, state])
  end

  defp assert_agreed(wire, name) do
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    Wire.assert_recv(wire, Wire.request())
    assert :ok = TestPipeline.send_bytes(wire, Wire.sb(<<2, name::binary>>))
    assert_receive {:session_frame, ^conn, {:charset, %{status: :agreed, name: ^name}}}
    refute_receive {:session_frame, ^conn, {:charset, _}}, 200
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
