defmodule AlchemyMssp.MultiValueTest do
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

  test "S7 a list value is one MSSP_VAR followed by one MSSP_VAL per element" do
    Application.put_env(:alchemy_mssp, :variables, [
      {"AREAS", ["east", "west"]},
      {"CRAWL DELAY", 4}
    ])

    agent = TestStatus.start(3, 1_700_000_000)
    wire = TestWire.open([{@handler, [status: {TestStatus, agent}, name: "TestMUD"]}])
    assert {:ok, <<255, 251, 70>>} = TestWire.recv_exact(wire, 3)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 70>>)
    assert {:ok, frame} = TestWire.recv_until(wire, <<255, 240>>)
    body = TestWire.sb_body(frame)
    suffix = <<1, "AREAS", 2, "east", 2, "west", 1, "CRAWL DELAY", 2, "4">>

    assert body == TestWire.body("3", "1700000000") <> suffix
    assert binary_part(body, byte_size(body) - byte_size(suffix), byte_size(suffix)) == suffix
  end

  describe "payload" do
    test "S7 builds one VAR group and repeated VAL groups in list order" do
      assert {<<1, "AREAS", 2, "east", 2, "west">>, []} =
               apply(@payload, :build, [[{"AREAS", ["east", "west"]}]])
    end
  end

  defp restore_variables(nil), do: Application.delete_env(:alchemy_mssp, :variables)
  defp restore_variables(value), do: Application.put_env(:alchemy_mssp, :variables, value)
end
