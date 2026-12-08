defmodule AlchemyEcho.FragmentationTest do
  use ExUnit.Case, async: true

  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyEcho, Handler])

  test "S10 a byte-at-a-time DO 1 is answered once, after the third byte" do
    wire = open()

    assert :ok = TestPipeline.send_bytes(wire, <<255>>)
    assert queued(wire) == []
    assert :ok = TestPipeline.send_bytes(wire, <<253>>)
    assert queued(wire) == []
    assert :ok = TestPipeline.send_bytes(wire, <<1>>)
    assert {:ok, <<255, 252, 1>>} = TestPipeline.recv(wire)
    assert queued(wire) == []
  end

  defp open do
    TestPipeline.open(:test_transport,
      handlers: [{@handler, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    )
  end

  defp queued(wire) do
    wire.client |> :sys.get_state() |> Map.fetch!(:output) |> :queue.to_list()
  end
end
