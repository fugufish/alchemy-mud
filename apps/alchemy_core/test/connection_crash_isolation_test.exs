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

        {:ok, peer_a} = :inet.sockname(a.client)
        {:ok, peer_b} = :inet.sockname(b.client)
        children_before = children(supervisor)

        assert MapSet.member?(children_before, conn_a)
        assert MapSet.member?(children_before, conn_b)
        assert peer_of(conn_a) == peer_a
        assert peer_of(conn_b) == peer_b

        # Other local processes may connect to the ephemeral port during the
        # test; such stray connections may come and go without failing it.
        peers_before = Map.new(children_before, &{&1, peer_of(&1)})
        ref = Process.monitor(conn_a)

        assert :ok = Pipeline.send_bytes(a, "crash!\r\n")
        assert_receive {:DOWN, ^ref, :process, ^conn_a, reason}, 1_000
        refute reason == :normal
        assert Process.whereis(AlchemyCore.ConnectionSupervisor) == supervisor
        assert Process.alive?(listener)
        assert Process.alive?(conn_b)
        assert :ok = Pipeline.send_bytes(b, "healthy\r\n")
        assert_receive {:session_frame, ^conn_b, {:test_line, "healthy"}}, 1_000

        children_after = children(supervisor)

        # A is gone and was not restarted under any pid.
        refute MapSet.member?(children_after, conn_a)

        for pid <- MapSet.difference(children_after, children_before) do
          refute peer_of(pid) == peer_a, "connection A was restarted as #{inspect(pid)}"
        end

        # Every other connection survived, except stray ones that left on
        # their own; the test's own connection B must be among the survivors.
        for pid <- MapSet.delete(children_before, conn_a),
            not MapSet.member?(children_after, pid) do
          refute peers_before[pid] in [peer_a, peer_b],
                 "test connection #{inspect(pid)} did not survive A's crash"
        end

        assert MapSet.member?(children_after, conn_b)

        Pipeline.close(b)
      end)

    assert log =~ "fixture decode crash"
  end

  defp children(supervisor) do
    supervisor
    |> DynamicSupervisor.which_children()
    |> Enum.map(fn {_, pid, _, _} -> pid end)
    |> MapSet.new()
  end

  # The connection's transport peer, or nil if it has already exited.
  defp peer_of(pid) do
    :sys.get_state(pid, 500).handle.peer
  catch
    :exit, _ -> nil
  end
end
