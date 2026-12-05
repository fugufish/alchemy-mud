defmodule Alchemy.Session do
  @moduledoc "Contract for connection sessions."
  @callback init(%{connection: pid(), peer: term(), options: map()}, term()) ::
              {:ok, term(), [term()]} | {:stop, term(), [term()]}
  @callback handle_frame(term(), term()) ::
              {:ok, term(), [term()]} | {:stop, term(), term(), [term()]}
  @callback terminate(term(), term()) :: any()
  @optional_callbacks terminate: 2
end
