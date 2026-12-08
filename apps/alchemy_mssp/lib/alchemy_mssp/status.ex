defmodule AlchemyMssp.Status do
  @moduledoc """
  Source of the live MSSP `PLAYERS` and `UPTIME` values.

  The handler resolves a `{module, arg}` source from its `:status` opt, then
  `Application.get_env(:alchemy_mssp, :status)`, then
  `{AlchemyMssp.Status.Default, []}`, and calls it each time it builds an
  `SB`. The handler passes `arg` to each callback.
  """

  @doc "Returns the number of players to report as `PLAYERS`."
  @callback players(arg :: term()) :: non_neg_integer()

  @doc "Returns the server start time, in Unix seconds, to report as `UPTIME`."
  @callback uptime(arg :: term()) :: non_neg_integer()
end
