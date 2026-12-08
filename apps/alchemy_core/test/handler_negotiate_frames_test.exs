defmodule AlchemyCore.HookTest.Close211 do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: [211]
  @impl true
  def init(opts), do: {:ok, opts, []}
  @impl true
  def negotiate({:do, 211}, s), do: {:ok, s, [{:wont, 211}], [{:tag, :verb_close}]}
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode({:echo, {:tag, t}}, s), do: {:ok, "<#{t}>", s}
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HookTest.Offer211 do
  @behaviour Alchemy.Protocol.Handler
  @impl true
  def options, do: [211]
  @impl true
  def init(opts), do: {:ok, opts, [{:will, 211}]}
  @impl true
  def negotiate({:timeout, 211}, s), do: {:ok, s, [], [{:tag, :timer_close}]}
  def negotiate(_event, s), do: {:ok, s, []}
  @impl true
  def decode(_event, s), do: {:pass, s}
  @impl true
  def encode(_, _), do: :pass
end

defmodule AlchemyCore.HandlerNegotiateFramesTest do
  use ExUnit.Case, async: true
  alias AlchemyCore.HookTest.{Close211, Offer211}
  alias AlchemyCore.TestPipeline

  defp recv_all(wire, size, acc \\ <<>>) do
    if byte_size(acc) >= size do
      acc
    else
      assert {:ok, bytes} = TestPipeline.recv(wire)
      recv_all(wire, size, acc <> bytes)
    end
  end

  test "S18a frames from an inbound verb follow that call's outs in the same turn" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{Close211, []}],
        session: AlchemyCore.TestEchoSession
      )

    expected = <<255, 252, 211>> <> "<verb_close>"
    assert :ok = TestPipeline.send_bytes(wire, <<255, 253, 211>>)
    assert recv_all(wire, byte_size(expected)) == expected
    assert {:timeout, _} = catch_exit(TestPipeline.recv(wire, 200))
  end

  test "S18b frames from a negotiation timeout reach the session with no input" do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{Offer211, []}],
        session: {AlchemyCore.TestSession, notify: self()},
        negotiation_timeout_ms: 100
      )

    conn = TestPipeline.conn_pid(wire)
    assert {:ok, <<255, 251, 211>>} = TestPipeline.recv(wire)
    assert_receive {:session_frame, ^conn, {:tag, :timer_close}}, 500
  end
end
