defmodule AlchemyCore.Transport do
  @moduledoc """
  Transport boundary used by socket connections.

  Each accepted client supplies a `Handle` to `AlchemyCore.Connection.start/2`.
  The adapter delivers `{:alchemy_transport, ref, {:data, binary}}`,
  `{:alchemy_transport, ref, :sent}`,
  `{:alchemy_transport, ref, {:error, reason}}`, and
  `{:alchemy_transport, ref, :closed}` to that connection. Acknowledging a
  data chunk lets the adapter read the next one.
  """

  alias AlchemyCore.Transport.Handle

  @callback child_spec(keyword()) :: Supervisor.child_spec()
  @callback listener_port(pid()) :: {:ok, :inet.port_number()} | {:error, term()}
  @callback send(Handle.t(), iodata()) :: :ok
  @callback ack(Handle.t()) :: :ok
  @callback close(Handle.t()) :: :ok
end
