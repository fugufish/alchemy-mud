defmodule AlchemyEor.PromptTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyEor, Handler])

  @tag :core_prompt
  test "S4 unclaimed prompt uses ordinary NVT encoding" do
    wire = TestPipeline.open(:test_transport, session: {AlchemyCore.TestSession, notify: self()})
    assert :ok = Connection.push(TestPipeline.conn_pid(wire), {:prompt, "a\nb"})
    assert {:ok, "a\r\nb"} = TestPipeline.recv(wire)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
  end

  test "S4 EOR marks only accepted prompts and escapes text once" do
    wire = TestPipeline.open(:test_transport, handlers: [{@handler, notify: self()}])
    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)

    for message <- [{:text, "a\nb"}, {:prompt, "a\nb"}] do
      assert :ok = Connection.push(conn, message)
      assert {:ok, "a\r\nb"} = TestPipeline.recv(wire)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 25>>)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    assert :ok = Connection.push(conn, {:text, "a\nb"})
    assert {:ok, "a\r\nb"} = TestPipeline.recv(wire)
    assert :ok = Connection.push(conn, {:prompt, "a\nb"})
    assert {:ok, <<"a\r\nb", 255, 239>>} = TestPipeline.recv(wire)
    assert :ok = Connection.push(conn, {:prompt, <<255, "a">>})
    assert {:ok, <<255, 255, "a", 255, 239>>} = TestPipeline.recv(wire)

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 25>>)
    assert {:ok, <<255, 252, 25>>} = TestPipeline.recv(wire)
    assert :ok = Connection.push(conn, {:prompt, "a\nb"})
    assert {:ok, "a\r\nb"} = TestPipeline.recv(wire)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
  end
end
