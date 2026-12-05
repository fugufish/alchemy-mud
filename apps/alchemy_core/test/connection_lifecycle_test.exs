defmodule AlchemyCore.ConnectionLifecycleTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S1 socket connection is supervised and exits normally on client close" do
    log =
      capture_log(fn ->
        wire = Pipeline.open(:tcp, session: {AlchemyCore.TestSession, notify: self()})
        conn = Pipeline.conn_pid(wire)

        assert Enum.any?(
                 DynamicSupervisor.which_children(AlchemyCore.ConnectionSupervisor),
                 fn {_, pid, _, _} -> pid == conn end
               )

        ref = Process.monitor(conn)
        Pipeline.close(wire)
        assert_receive {:DOWN, ^ref, :process, ^conn, :normal}, 1_000
      end)

    refute log =~ "[error]"
  end
end
