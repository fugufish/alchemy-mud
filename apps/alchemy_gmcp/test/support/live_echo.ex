defmodule AlchemyGmcp.LiveEcho do
  @moduledoc false
  @behaviour Alchemy.Session

  @gmcp Module.concat(["AlchemyGmcp"])

  @impl true
  def init(%{connection: conn}, _opts) do
    Process.register(conn, __MODULE__)
    {:ok, conn, []}
  end

  @impl true
  def handle_frame({:gmcp, %{message: "Core.Hello"}}, state) do
    {:ok, term} = apply(@gmcp, :outbound, ["Core.Ping"])
    {:ok, state, [{:text, "GMCP Core.Hello\n"}, term]}
  end

  def handle_frame(_frame, state), do: {:ok, state, []}
end
