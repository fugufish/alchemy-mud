defmodule AlchemyMssp.StartTime do
  @moduledoc """
  Records the server start time for MSSP `UPTIME`.

  Declared as a manifest child, so it runs on every core boot. It writes the
  time to `:persistent_term` and returns `:ignore`, leaving no process behind.
  """

  @key {AlchemyMssp, :started_at}

  def child_spec(_opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [[]]}}
  end

  @doc "Records the current time, in Unix seconds, and returns `:ignore`."
  def start_link(_opts) do
    :persistent_term.put(@key, System.os_time(:second))
    :ignore
  end

  @doc "Returns the recorded start time in Unix seconds, or `nil`."
  @spec started_at() :: integer() | nil
  def started_at, do: :persistent_term.get(@key, nil)
end
