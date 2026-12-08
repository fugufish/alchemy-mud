defmodule AlchemyMccp.TestSilence do
  @moduledoc false
  import ExUnit.Assertions

  def assert_no_output(wire, timeout_ms \\ 200) do
    Process.sleep(timeout_ms)
    state = :sys.get_state(wire.client)
    assert :queue.is_empty(state.output)
    assert state.recv == nil
  end
end
