defmodule AlchemyMssp.RequiredVarsTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])
  @default Module.concat([AlchemyMssp, Status, Default])
  @start_time Module.concat([AlchemyMssp, StartTime])
  @started_at {AlchemyMssp, :started_at}

  test "S5 two connections read PLAYERS and UPTIME when each SB is sent" do
    agent = TestStatus.start(3, 1_700_000_000)
    opts = TestWire.opts(agent)

    first = TestWire.open([{@handler, opts}])
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(first, 3)
    :ok = TestStatus.put(agent, :players, 7)
    :ok = TestStatus.put(agent, :uptime, 1_700_000_100)
    assert :ok = TestPipeline.send_bytes(first, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(first, <<255, 240>>)
    assert_required(TestWire.parse(TestWire.sb_body(frame)), "7", "1700000100")

    :ok = TestStatus.put(agent, :players, 8)
    :ok = TestStatus.put(agent, :uptime, 1_700_000_200)
    second = TestWire.open([{@handler, opts}])
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(second, 3)
    assert :ok = TestPipeline.send_bytes(second, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(second, <<255, 240>>)
    assert_required(TestWire.parse(TestWire.sb_body(frame)), "8", "1700000200")
  end

  test "S5 a DONT DO cycle on one connection sends the new PLAYERS and UPTIME" do
    agent = TestStatus.start(5, 1_700_000_300)
    wire = TestWire.open([{@handler, TestWire.opts(agent)}])
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    current = TestWire.sb("5", "1700000300")
    assert {:ok, ^current} = TestWire.recv_exact(wire, byte_size(current))

    :ok = TestStatus.put(agent, :players, 6)
    :ok = TestStatus.put(agent, :uptime, 1_700_000_400)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 70>>)
    assert {:ok, <<255, 252, 70>>} = TestWire.recv_exact(wire, 3)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    refreshed = <<255, 251, 70>> <> TestWire.sb("6", "1700000400")
    assert {:ok, ^refreshed} = TestWire.recv_exact(wire, byte_size(refreshed))
  end

  test "S5 the default source counts connections and reads the recorded start time" do
    on_exit(fn -> :persistent_term.erase(@started_at) end)
    :persistent_term.erase(@started_at)

    players = apply(@default, :players, [[]])
    assert is_integer(players) and players >= 0

    vm_start = vm_start_second()
    assert apply(@default, :uptime, [[]]) == vm_start
    assert apply(@default, :uptime, [[]]) == vm_start
    assert vm_start <= System.os_time(:second)

    before = System.os_time(:second)
    assert :ignore = apply(@start_time, :start_link, [[]])
    after_start = System.os_time(:second)
    started_at = apply(@start_time, :started_at, [])
    assert apply(@default, :uptime, [[]]) == started_at
    assert is_integer(started_at)
    assert started_at >= before and started_at <= after_start
  end

  defp assert_required(parsed, players, uptime) do
    assert Enum.filter(parsed, fn {name, _} -> name in ["NAME", "PLAYERS", "UPTIME"] end) == [
             {"NAME", ["TestMUD"]},
             {"PLAYERS", [players]},
             {"UPTIME", [uptime]}
           ]
  end

  defp vm_start_second do
    :erlang.convert_time_unit(
      :erlang.system_info(:start_time) + :erlang.time_offset(),
      :native,
      :second
    )
  end
end
