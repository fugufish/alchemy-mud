defmodule AlchemyTelnet.BinaryOptionTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyTelnet, Handler])

  for {verb, reply, side} <- [{:do, 251, :local}, {:will, 253, :remote}] do
    test "S2 #{verb} 0 settles once with no duplicate reply" do
      wire =
        TestPipeline.open(:test_transport,
          handlers: [{@handler, notify: self()}],
          session: {AlchemyCore.TestSession, notify: self()}
        )

      conn = TestPipeline.conn_pid(wire)
      bytes = <<255, unquote(if(verb == :do, do: 253, else: 251)), 0>>
      assert :ok = TestPipeline.send_bytes(wire, bytes)
      assert {:ok, <<255, unquote(reply), 0>>} = TestPipeline.recv(wire)
      assert_receive {:alchemy_telnet, :negotiated, {unquote(verb), 0}, {:yes, :empty}}
      assert :ok = TestPipeline.send_bytes(wire, bytes)
      assert :ok = TestPipeline.send_bytes(wire, bytes)
      assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
      assert Connection.info(conn).options[0][unquote(side)] == :yes
    end
  end
end
