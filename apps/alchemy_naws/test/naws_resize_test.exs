defmodule AlchemyNaws.ResizeTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  alias AlchemyNaws.TestWire

  test "S6 each resize emits the latest dimensions with zero as unknown" do
    wire = TestWire.open()
    conn = TestPipeline.conn_pid(wire)
    TestWire.enable(wire)

    for {body, dimensions} <- [
          {<<0, 80, 0, 24>>, %{width: 80, height: 24}},
          {<<0, 100, 0, 40>>, %{width: 100, height: 40}},
          {<<0, 0, 0, 24>>, %{width: :unknown, height: 24}},
          {<<0, 80, 0, 0>>, %{width: 80, height: :unknown}},
          {<<0, 0, 0, 0>>, %{width: :unknown, height: :unknown}}
        ] do
      assert :ok = TestWire.send_sb(wire, body)
      assert_receive {:session_frame, ^conn, {:naws, ^dimensions}}

      for dimension <- Map.values(dimensions) do
        assert dimension == :unknown or (is_integer(dimension) and dimension in 1..65_535)
      end
    end

    refute_receive {:session_frame, ^conn, {:naws, _}}, 100
  end
end
