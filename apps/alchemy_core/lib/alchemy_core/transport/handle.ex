defmodule AlchemyCore.Transport.Handle do
  @moduledoc "A connection's transport endpoint."

  @type t :: %__MODULE__{adapter: module(), ref: reference(), pid: pid(), peer: term()}
  @enforce_keys [:adapter, :ref, :pid, :peer]
  defstruct [:adapter, :ref, :pid, :peer]
end
