defmodule AlchemyMssp.OptionalVarsTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])

  setup do
    previous = Application.get_env(:alchemy_mssp, :variables)
    on_exit(fn -> restore_variables(previous) end)
    :ok
  end

  test "S6 a configured variable is sent and an unconfigured one is absent" do
    Application.put_env(:alchemy_mssp, :variables, [{"CODEBASE", "Alchemy"}])
    agent = TestStatus.start(3, 1_700_000_000)

    wire =
      TestWire.open([
        {@handler, [status: {TestStatus, agent}, name: "TestMUD"]}
      ])

    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(wire, <<255, 240>>)
    body = TestWire.sb_body(frame)

    assert TestWire.parse(body) == [
             {"NAME", ["TestMUD"]},
             {"PLAYERS", ["3"]},
             {"UPTIME", ["1700000000"]},
             {"CODEBASE", ["Alchemy"]}
           ]

    assert :binary.match(body, "PORT") == :nomatch
  end

  test "S6 a reserved PLAYERS entry is dropped and PORT is encoded last" do
    Application.put_env(:alchemy_mssp, :variables, [
      {"CODEBASE", "Alchemy"},
      {"PORT", 4000},
      {"PLAYERS", "99"}
    ])

    agent = TestStatus.start(3, 1_700_000_000)

    wire =
      TestWire.open([
        {@handler, [status: {TestStatus, agent}, name: "TestMUD"]}
      ])

    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(wire, <<255, 240>>)
    parsed = TestWire.parse(TestWire.sb_body(frame))

    assert List.last(parsed) == {"PORT", ["4000"]}
    assert Enum.filter(parsed, fn {name, _} -> name == "PLAYERS" end) == [{"PLAYERS", ["3"]}]
  end

  defp restore_variables(nil), do: Application.delete_env(:alchemy_mssp, :variables)
  defp restore_variables(value), do: Application.put_env(:alchemy_mssp, :variables, value)
end
