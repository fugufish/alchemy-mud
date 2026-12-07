defmodule AlchemyEor.CoreRegressionTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline}
  @handler Module.concat([AlchemyEor, Handler])

  defp open(overrides \\ []) do
    options = [
      handlers: [{@handler, notify: self()}, {AlchemyEor.TestSibling201, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    ]

    wire = TestPipeline.open(:test_transport, Keyword.merge(options, overrides))
    assert {:ok, <<255, 251, 25>>} = TestPipeline.recv(wire)
    wire
  end

  test "S8 split negotiation and sibling SB match the unsplit control" do
    split = open()
    control = open()
    bytes = <<255, 253, 25, 255, 250, 201, "a", 255, 255, "b", 255, 240>>
    for <<byte <- bytes>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, bytes)
    silent(split)
    silent(control)

    for wire <- [split, control] do
      conn = TestPipeline.conn_pid(wire)
      assert Connection.info(conn).options[25].local == :yes

      assert_receive {:session_frame, ^conn, {:eor_sibling_sb, 201, <<"a", 255, "b">>}},
                     1_000
    end

    for _ <- 1..2 do
      assert_receive {:alchemy_eor, :negotiated, {:do, 25}, {:yes, :empty}}, 1_000
    end

    refute_received {:alchemy_eor, _, _, _}
  end

  test "S8 escaped IAC in line data survives" do
    wire = open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<"x", 255, 255, "y\r\n">>)
    assert_receive {:session_frame, ^conn, {:line, <<"x", 255, "y">>}}, 1_000
  end

  test "S8 oversized SB truncates and a following line survives" do
    wire = open(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    assert_receive {:session_frame, ^conn, {:eor_sibling_sb, 201, payload}}, 1_000
    assert payload == :binary.copy("A", 1_024)
    refute_receive {:session_frame, ^conn, {:eor_sibling_sb, 201, _}}, 200
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:line, "still here"}}, 1_000
  end

  test "S8 oversized unterminated SB disconnects without sibling frame" do
    wire = open(max_frame_bytes: 1_024, oversize_policy: :disconnect)
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, [<<255, 250, 201>>, :binary.copy("A", 4_096)])
    assert :ok = TestPipeline.await_closed(wire)
    refute_receive {:session_frame, ^conn, {:eor_sibling_sb, 201, _}}, 200
  end

  test "S8 every unowned positive verb is refused statelessly" do
    wire = open()

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 99>>)
      assert {:ok, <<255, 252, 99>>} = TestPipeline.recv(wire)
    end

    for _ <- 1..3 do
      assert :ok = TestPipeline.send_bytes(wire, <<255, 251, 99>>)
      assert {:ok, <<255, 254, 99>>} = TestPipeline.recv(wire)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 254, 99, 255, 252, 99>>)
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
    refute_received {:alchemy_eor, _, _, _}
  end

  defp silent(wire), do: assert({:timeout, _} = catch_exit(TestPipeline.recv(wire, 200)))
end
