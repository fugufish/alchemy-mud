defmodule AlchemyEor.CommandTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyEor, Handler])

  test "S5 IAC EOR disappears from lines without changing option state" do
    for chunks <- [
          [<<"left", 255, 239, "right\r\n">>],
          [<<"left", 255>>, <<239, "right\r\n">>]
        ] do
      wire =
        TestPipeline.open(:test_transport,
          handlers: [{@handler, notify: self()}],
          session: {AlchemyCore.TestSession, notify: self()}
        )

      conn = TestPipeline.conn_pid(wire)
      assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
      before_options = Connection.info(conn).options[25]
      for chunk <- chunks, do: assert(:ok = TestPipeline.send_bytes(wire, chunk))
      assert_receive {:session_frame, ^conn, {:line, "leftright"}}, 1_000
      refute_receive {:session_frame, ^conn, _}, 200
      assert Connection.info(conn).options[25] == before_options
      refute_received {:alchemy_eor, _, _, _}
    end
  end
end
