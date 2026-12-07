defmodule AlchemyMssp.SiblingCoexistenceTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  test "S9 MSSP and telnet answer only their own options when telnet is first" do
    assert_split(fn opts ->
      [{AlchemyTelnet.Handler, notify: self()}, {@handler, opts}]
    end)
  end

  test "S9 MSSP and telnet answer only their own options when MSSP is first" do
    assert_split(fn opts ->
      [{@handler, opts}, {AlchemyTelnet.Handler, notify: self()}]
    end)
  end

  defp assert_split(handlers) do
    opts = TestWire.opts(TestStatus.start(3, 1_700_000_000))
    wire = TestWire.open(handlers.(opts))
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70, 255, 253, 3>>)
    expected = TestWire.sb("3", "1700000000") <> <<255, 251, 3>>
    assert {:ok, ^expected} = TestWire.recv_exact(wire, byte_size(expected))
    assert_receive {:alchemy_mssp, :negotiated, {:do, 70}}
    assert_receive {:alchemy_telnet, :negotiated, {:do, 3}, _}
    refute_received {:alchemy_mssp, :negotiated, {_, 3}}
    refute_received {:alchemy_telnet, :negotiated, {_, 70}, _}
  end
end
