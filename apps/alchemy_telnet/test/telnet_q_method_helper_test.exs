defmodule AlchemyTelnet.QMethodHelperTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  @q Module.concat([AlchemyTelnet, QMethod])

  defp new, do: apply(@q, :new, [])
  defp state(q, side), do: apply(@q, :state, [q, side, 202])
  defp request(q, side, action), do: apply(@q, :request, [q, side, 202, action])
  defp inbound(q, event, accept), do: apply(@q, :inbound, [q, event, accept])

  for {side, positive, negative, outbound_positive, outbound_negative} <- [
        {:us, :do, :dont, :will, :wont},
        {:him, :will, :wont, :do, :dont}
      ] do
    test "S7 #{side} clean enable, refusal and duplicate confirmations" do
      q = new()
      assert state(q, unquote(side)) == {:no, :empty}
      {q, outs} = request(q, unquote(side), :enable)
      assert outs == [{unquote(outbound_positive), 202}]
      assert state(q, unquote(side)) == {:wantyes, :empty}
      {yes, []} = inbound(q, {unquote(positive), 202}, true)
      assert state(yes, unquote(side)) == {:yes, :empty}
      {yes, []} = inbound(yes, {unquote(positive), 202}, true)
      assert state(yes, unquote(side)) == {:yes, :empty}
      {no, []} = inbound(q, {unquote(negative), 202}, true)
      assert state(no, unquote(side)) == {:no, :empty}
      {no, []} = inbound(no, {unquote(negative), 202}, true)
      assert state(no, unquote(side)) == {:no, :empty}
    end

    test "S7 #{side} peer enable, disable and local disable" do
      {yes, outs} = inbound(new(), {unquote(positive), 202}, true)
      assert outs == [{unquote(outbound_positive), 202}]
      assert state(yes, unquote(side)) == {:yes, :empty}
      {no, outs} = inbound(new(), {unquote(positive), 202}, false)
      assert outs == [{unquote(outbound_negative), 202}]
      assert state(no, unquote(side)) == {:no, :empty}
      {no, outs} = inbound(yes, {unquote(negative), 202}, true)
      assert outs == [{unquote(outbound_negative), 202}]
      assert state(no, unquote(side)) == {:no, :empty}
      {wantno, outs} = request(yes, unquote(side), :disable)
      assert outs == [{unquote(outbound_negative), 202}]
      assert state(wantno, unquote(side)) == {:wantno, :empty}
      {no, []} = inbound(wantno, {unquote(negative), 202}, true)
      assert state(no, unquote(side)) == {:no, :empty}
    end

    test "S7 #{side} queued opposite requests and timeout" do
      {wantyes, _} = request(new(), unquote(side), :enable)
      {queued, []} = request(wantyes, unquote(side), :disable)
      assert state(queued, unquote(side)) == {:wantyes, :opposite}
      {wantno, outs} = inbound(queued, {unquote(positive), 202}, true)
      assert outs == [{unquote(outbound_negative), 202}]
      assert state(wantno, unquote(side)) == {:wantno, :empty}
      {yes, _} = inbound(new(), {unquote(positive), 202}, true)
      {wantno, _} = request(yes, unquote(side), :disable)
      {queued, []} = request(wantno, unquote(side), :enable)
      assert state(queued, unquote(side)) == {:wantno, :opposite}
      {wantyes, outs} = inbound(queued, {unquote(negative), 202}, true)
      assert outs == [{unquote(outbound_positive), 202}]
      assert state(wantyes, unquote(side)) == {:wantyes, :empty}
      {no, []} = apply(@q, :timeout, [wantyes, unquote(side), 202])
      assert state(no, unquote(side)) == {:no, :empty}
    end
  end

  test "S7 fixture handler calls the exported helper for option 202" do
    assert state(new(), :us) == {:no, :empty}

    wire =
      TestPipeline.open(:test_transport,
        handlers: [AlchemyTelnet.TestQMethodOption],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 202>>)
    assert {:ok, <<255, 251, 202>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 202>>)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 202>>)
    assert {:ok, <<255, 252, 202>>} = TestPipeline.recv(wire)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
  end
end
