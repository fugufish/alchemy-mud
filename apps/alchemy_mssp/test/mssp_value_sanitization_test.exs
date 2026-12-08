defmodule AlchemyMssp.ValueSanitizationTest do
  use ExUnit.Case, async: false

  alias AlchemyCore.TestPipeline
  alias AlchemyMssp.TestStatus
  alias AlchemyMssp.TestWire

  @handler Module.concat([AlchemyMssp, Handler])
  @payload Module.concat([AlchemyMssp, Payload])

  setup do
    previous = Application.get_env(:alchemy_mssp, :variables)
    on_exit(fn -> restore_variables(previous) end)
    :ok
  end

  test "S8 byte 0 drops the whole variable from a value, a list element, and a name" do
    assert_dropped(0)
  end

  test "S8 byte 1 drops the whole variable from a value, a list element, and a name" do
    assert_dropped(1)
  end

  test "S8 byte 2 drops the whole variable from a value, a list element, and a name" do
    assert_dropped(2)
  end

  test "S8 byte 255 is doubled on the wire and restored in the value" do
    Application.put_env(:alchemy_mssp, :variables, [
      {"CODEBASE", "Alchemy"},
      {"BAD", <<"x", 255, "y">>}
    ])

    frame = request_sb()
    raw = TestWire.raw_sb_body(frame)
    assert paired_iac?(raw)

    assert TestWire.parse(TestWire.sb_body(frame)) == [
             {"NAME", ["TestMUD"]},
             {"PLAYERS", ["3"]},
             {"UPTIME", ["1700000000"]},
             {"CODEBASE", ["Alchemy"]},
             {"BAD", [<<"x", 255, "y">>]}
           ]
  end

  describe "payload" do
    test "S8 drops a variable whose value contains byte 0" do
      assert {<<1, "OK", 2, "v">>, ["BAD"]} =
               apply(@payload, :build, [[{"BAD", <<0>>}, {"OK", "v"}]])
    end
  end

  defp assert_dropped(byte) do
    assert_clean([{"CODEBASE", "Alchemy"}, {"BAD", <<"x", byte, "y">>}])
    assert_clean([{"CODEBASE", "Alchemy"}, {"BAD", ["ok", <<"a", byte>>]}])
    assert_clean([{"CODEBASE", "Alchemy"}, {<<"B", byte>>, "v"}])
  end

  defp assert_clean(variables) do
    Application.put_env(:alchemy_mssp, :variables, variables)
    frame = request_sb()
    raw = TestWire.raw_sb_body(frame)

    assert TestWire.parse(raw) == [
             {"NAME", ["TestMUD"]},
             {"PLAYERS", ["3"]},
             {"UPTIME", ["1700000000"]},
             {"CODEBASE", ["Alchemy"]}
           ]

    assert :binary.match(raw, <<0>>) == :nomatch
    assert count_byte(raw, 1) == 4
    assert count_byte(raw, 2) == 4
  end

  defp request_sb do
    agent = TestStatus.start(3, 1_700_000_000)
    wire = TestWire.open([{@handler, [status: {TestStatus, agent}, name: "TestMUD"]}])
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(wire, <<255, 240>>)
    frame
  end

  defp count_byte(bin, byte) do
    bin |> :binary.matches(<<byte>>) |> length()
  end

  defp paired_iac?(<<255, 255, rest::binary>>), do: paired_iac?(rest)
  defp paired_iac?(<<255, _rest::binary>>), do: false
  defp paired_iac?(<<_byte, rest::binary>>), do: paired_iac?(rest)
  defp paired_iac?(<<>>), do: true

  defp restore_variables(nil), do: Application.delete_env(:alchemy_mssp, :variables)
  defp restore_variables(value), do: Application.put_env(:alchemy_mssp, :variables, value)
end
