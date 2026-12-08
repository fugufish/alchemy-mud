defmodule AlchemyMlsp.LiveSession do
  @moduledoc false
  @behaviour Alchemy.Session
  @mlsp Module.concat(["AlchemyMlsp"])

  @impl true
  def init(%{connection: conn}, _opts) do
    Process.register(conn, __MODULE__)
    {:ok, conn, []}
  end

  @impl true
  def handle_frame({:mtts, result}, state) do
    {:ok, link_term} = apply(@mlsp, :outbound, [{:send, "(click me)", "say Hello World!"}])
    supported = apply(@mlsp, :supported?, [{:mtts, result}])
    {:ok, state, [{:text, "MSLP #{supported}\n"}, link_term]}
  end

  def handle_frame(_frame, state), do: {:ok, state, []}
end
