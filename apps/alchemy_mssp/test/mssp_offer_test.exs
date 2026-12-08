defmodule AlchemyMssp.OfferTest do
  use ExUnit.Case, async: true

  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  test "S2 init offers WILL 70 before the peer sends anything" do
    opts = TestWire.opts(TestStatus.start(3, 1_700_000_000))
    assert {:ok, _, [{:will, 70}]} = apply(@handler, :init, [[]])
    assert {:ok, _, [{:will, 70}]} = apply(@handler, :init, [opts])

    wire = TestWire.open([{@handler, opts}])
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)
  end
end
