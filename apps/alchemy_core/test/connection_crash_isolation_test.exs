defmodule AlchemyCore.ConnectionCrashIsolationTest do
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S12 one decoder crash leaves listener, supervisor, and second connection alive" do
    log =
      capture_log(fn ->
        a = Pipeline.open(:tcp, session: {AlchemyCore.TestSession, notify: self()})
        conn_a = Pipeline.conn_pid(a)
        b = Pipeline.connect_to(a)
        conn_b = Pipeline.conn_pid(b)
        supervisor = Process.whereis(AlchemyCore.ConnectionSupervisor)
        listener = a.listener

        children_before =
          supervisor
          |> DynamicSupervisor.which_children()
          |> Enum.map(fn {_, pid, _, _} -> pid end)
          |> MapSet.new()

        assert MapSet.member?(children_before, conn_a)
        assert MapSet.member?(children_before, conn_b)
        ref = Process.monitor(conn_a)

        assert :ok = Pipeline.send_bytes(a, "crash!\r\n")
        assert_receive {:DOWN, ^ref, :process, ^conn_a, reason}, 1_000
        refute reason == :normal
        assert Process.whereis(AlchemyCore.ConnectionSupervisor) == supervisor
        assert Process.alive?(listener)
        assert Process.alive?(conn_b)
        assert :ok = Pipeline.send_bytes(b, "healthy\r\n")
        assert_receive {:session_frame, ^conn_b, {:test_line, "healthy"}}, 1_000

        children_after =
          supervisor
          |> DynamicSupervisor.which_children()
          |> Enum.map(fn {_, pid, _, _} -> pid end)
          |> MapSet.new()

        assert children_after == MapSet.delete(children_before, conn_a)

        Pipeline.close(b)
      end)

    assert log =~ "fixture decode crash"
  end
end
