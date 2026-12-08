defmodule AlchemyNaws.SubnegotiationTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.TestPipeline
  alias AlchemyNaws.TestWire
  @handler Module.concat([AlchemyNaws, Handler])

  test "S3 ordinary network-order dimensions" do
    for {body, dimensions} <- [
          {<<0, 80, 0, 24>>, %{width: 80, height: 24}},
          {<<1, 44, 0, 200>>, %{width: 300, height: 200}}
        ] do
      wire = TestWire.open()
      conn = TestPipeline.conn_pid(wire)
      TestWire.enable(wire)
      assert :ok = TestWire.send_sb(wire, body)
      assert_receive {:session_frame, ^conn, {:naws, ^dimensions}}
    end
  end

  test "S4 escaped IAC in every byte position and combined" do
    for {body, dimensions} <- [
          {<<255, 0, 0, 1>>, %{width: 65_280, height: 1}},
          {<<0, 255, 0, 1>>, %{width: 255, height: 1}},
          {<<0, 1, 255, 0>>, %{width: 1, height: 65_280}},
          {<<0, 1, 0, 255>>, %{width: 1, height: 255}},
          {<<255, 255, 0, 255>>, %{width: 65_535, height: 255}}
        ] do
      wire = TestWire.open()
      conn = TestPipeline.conn_pid(wire)
      TestWire.enable(wire)
      escaped = :binary.replace(body, <<255>>, <<255, 255>>, [:global])
      assert :ok = TestWire.send_sb(wire, escaped)
      assert_receive {:session_frame, ^conn, {:naws, ^dimensions}}
    end
  end

  test "S4 handler decodes an already unescaped payload" do
    assert {:ok, state, [{:do, 31}]} = apply(@handler, :init, [[]])
    assert {:ok, enabled, []} = apply(@handler, :negotiate, [{:will, 31}, state])

    assert {:frames, [{:naws, %{width: 65_280, height: 255}}], _} =
             apply(@handler, :decode, [{:subnegotiation, 31, <<255, 0, 0, 255>>}, enabled])
  end
end
