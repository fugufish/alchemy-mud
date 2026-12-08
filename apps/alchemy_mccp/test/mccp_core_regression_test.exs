defmodule AlchemyMccp.CoreRegressionTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.{Connection, TestPipeline, TestTransport}
  @handler Module.concat([AlchemyMccp, Handler])

  defp open(overrides \\ []) do
    options = [
      handlers: [{@handler, notify: self()}, {AlchemyMccp.TestSibling201, notify: self()}],
      session: {AlchemyCore.TestSession, notify: self()}
    ]

    wire = TestPipeline.open(:test_transport, Keyword.merge(options, overrides))
    assert {:ok, <<255, 251, 86>>} = TestPipeline.recv(wire)
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 86>>)
    assert {:ok, <<255, 250, 86, 255, 240>>} = TestPipeline.recv(wire)
    assert_receive {:alchemy_mccp, :negotiated, {:do, 86}, {:yes, :empty}}, 1_000
    {wire, inflate_open()}
  end

  test "S9 split negotiation and sibling SB match the unsplit control while compressing" do
    {split, split_inflater} = open()
    {control, control_inflater} = open()
    bytes = <<255, 253, 201, 255, 250, 201, "a", 255, 255, "b", 255, 240>>
    for <<byte <- bytes>>, do: assert(:ok = TestPipeline.send_bytes(split, <<byte>>))
    assert :ok = TestPipeline.send_bytes(control, bytes)

    for {wire, inflater} <- [{split, split_inflater}, {control, control_inflater}] do
      conn = TestPipeline.conn_pid(wire)
      assert {:ok, reply} = TestPipeline.recv(wire)
      assert inflate(inflater, reply) == <<255, 251, 201>>
      assert Connection.info(conn).options[201].local == :yes

      assert_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, <<"a", 255, "b">>}},
                     1_000
    end
  end

  test "S9 escaped IAC in line data survives while compressing" do
    {wire, _inflater} = open()
    conn = TestPipeline.conn_pid(wire)
    assert :ok = TestPipeline.send_bytes(wire, "x" <> <<255, 255>> <> "y\r\n")
    assert_receive {:session_frame, ^conn, {:line, <<"x", 255, "y">>}}, 1_000
  end

  test "S9 oversized SB truncates and a following line survives while compressing" do
    {wire, _inflater} = open(max_frame_bytes: 1_024, oversize_policy: :truncate)
    conn = TestPipeline.conn_pid(wire)

    assert :ok =
             TestPipeline.send_bytes(wire, [
               <<255, 250, 201>>,
               :binary.copy("A", 4_096),
               <<255, 240>>
             ])

    assert_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, payload}}, 1_000
    assert byte_size(payload) == 1_024
    refute_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, _}}, 200
    assert :ok = TestPipeline.send_bytes(wire, "still here\r\n")
    assert_receive {:session_frame, ^conn, {:line, "still here"}}, 1_000
  end

  test "S9 oversized unterminated SB disconnects without a sibling frame while compressing" do
    {wire, _inflater} = open(max_frame_bytes: 1_024, oversize_policy: :disconnect)
    conn = TestPipeline.conn_pid(wire)

    assert TestPipeline.send_bytes(wire, [<<255, 250, 201>>, :binary.copy("A", 4_096)]) in [
             :ok,
             {:error, :closed}
           ]

    assert :ok = TestPipeline.await_closed(wire)
    refute_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, _}}, 200
  end

  test "S9 options 85, 87 and 99 are refused statelessly inside the stream" do
    {wire, inflater} = open()
    conn = TestPipeline.conn_pid(wire)

    for option <- [85, 87, 99] do
      for _ <- 1..3 do
        assert :ok = TestPipeline.send_bytes(wire, <<255, 253, option>>)
        assert {:ok, reply} = TestPipeline.recv(wire)
        assert inflate(inflater, reply) == <<255, 252, option>>
      end

      for _ <- 1..3 do
        assert :ok = TestPipeline.send_bytes(wire, <<255, 251, option>>)
        assert {:ok, reply} = TestPipeline.recv(wire)
        assert inflate(inflater, reply) == <<255, 254, option>>
      end

      assert :ok = TestPipeline.send_bytes(wire, <<255, 254, option, 255, 252, option>>)
      AlchemyMccp.TestSilence.assert_no_output(wire)
    end

    assert :ok = TestPipeline.send_bytes(wire, <<255, 250, 201, "a", 255, 240>>)
    assert_receive {:session_frame, ^conn, {:mccp_sibling_sb, 201, "a"}}, 1_000

    options = Connection.info(conn).options
    refute Map.has_key?(options, 85)
    refute Map.has_key?(options, 87)
    refute_received {:alchemy_mccp, _, _, _}
  end

  test "S9 the output queue limit still applies while the transform is active" do
    {wire, _inflater} = open(max_output_queue_bytes: 32_768)
    conn = TestPipeline.conn_pid(wire)
    :ok = TestTransport.stall(wire.client)

    result =
      Enum.reduce_while(1..5_000, :ok, fn _, _ ->
        case Connection.push(conn, {:text, incompressible_chunk()}) do
          :ok -> {:cont, :ok}
          other -> {:halt, other}
        end
      end)

    assert result == {:error, :slow_client}
    assert :ok = TestPipeline.await_closed(wire)
  end

  defp incompressible_chunk do
    for <<byte <- :crypto.strong_rand_bytes(16_384)>>, into: <<>> do
      if byte == 255, do: <<0>>, else: <<byte>>
    end
  end

  defp inflate_open do
    z = :zlib.open()
    :ok = :zlib.inflateInit(z)
    z
  end

  defp inflate(z, bytes), do: IO.iodata_to_binary(:zlib.inflate(z, bytes))
end
