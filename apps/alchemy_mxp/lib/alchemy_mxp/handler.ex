defmodule AlchemyMxp.Handler do
  @moduledoc "MXP option 91 protocol handler."

  @behaviour Alchemy.Protocol.Handler

  @doc """
  Offers `WILL 91` again after a refusal or disable.

  Returns a three-tuple. A client `DO 91` on the same connection is handled
  by `negotiate/2`, which also emits the MXP-start subnegotiation.
  """
  @spec request_offer(map()) :: {:ok, map(), [Alchemy.Protocol.Handler.negotiation_out()]}
  def request_offer(_state), do: :not_implemented

  @impl true
  def options, do: []

  @impl true
  def init(_opts), do: {:ok, :not_implemented, []}

  @impl true
  def negotiate(_event, state), do: {:ok, state, []}

  @impl true
  def decode(_event, state), do: {:pass, state}

  @impl true
  def encode(_message, _state), do: :pass
end
