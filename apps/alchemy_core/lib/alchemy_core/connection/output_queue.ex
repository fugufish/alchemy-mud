defmodule AlchemyCore.Connection.OutputQueue do
  @moduledoc """
  Bounded outbound byte queue for one connection.

  At most one write is in flight on the transport; bytes pushed meanwhile are
  queued and written together once the adapter reports `:sent`. In-flight bytes
  count towards `queued_bytes` until that report arrives.

  When a push takes `queued_bytes` past `limit`, the queue emits
  `[:alchemy, :connection, :slow_client_disconnect]` once and reports
  `:overflow`; the caller is expected to close the transport and stop.

  The active output transform, if any, is applied to every pushed chunk.
  """

  alias AlchemyCore.Transport.Handle

  @event [:alchemy, :connection, :slow_client_disconnect]

  @enforce_keys [:handle, :limit]
  defstruct [
    :handle,
    :limit,
    :transform,
    pending: [],
    queued_bytes: 0,
    in_flight: 0,
    overflowed: false
  ]

  @type t :: %__MODULE__{
          handle: Handle.t(),
          limit: pos_integer(),
          transform: nil | {module(), term()},
          pending: iodata(),
          queued_bytes: non_neg_integer(),
          in_flight: non_neg_integer(),
          overflowed: boolean()
        }

  @spec new(Handle.t(), pos_integer()) :: t()
  def new(%Handle{} = handle, limit), do: %__MODULE__{handle: handle, limit: limit}

  @doc """
  Sets the transform applied to bytes pushed from now on.

  An installed transform that exports `finish/1` is finished first, and its
  trailer is pushed untransformed. On `:overflow` the transform stays cleared.
  """
  @spec set_transform(t(), nil | {module(), term()}) :: {:ok, t()} | {:overflow, t()}
  def set_transform(queue, transform) do
    {trailer, queue} = finish_transform(queue)

    case push(queue, trailer) do
      {:ok, queue} -> {:ok, %{queue | transform: transform}}
      {:overflow, queue} -> {:overflow, queue}
    end
  end

  @doc "Finishes an installed transform and drops its trailer, without writing."
  @spec release_transform(t()) :: t()
  def release_transform(queue) do
    {_trailer, queue} = finish_transform(queue)
    queue
  end

  @spec push(t(), iodata()) :: {:ok, t()} | {:overflow, t()}
  def push(%__MODULE__{overflowed: true} = queue, _iodata), do: {:overflow, queue}

  def push(queue, iodata) do
    {bytes, queue} = apply_transform(queue, iodata)

    case IO.iodata_length(bytes) do
      0 ->
        {:ok, queue}

      size ->
        queue = %{queue | queued_bytes: queue.queued_bytes + size}

        if queue.queued_bytes > queue.limit do
          emit_slow_client(queue)
          {:overflow, %{queue | overflowed: true}}
        else
          {:ok, queue |> append(bytes) |> flush()}
        end
    end
  end

  @doc "Records completion of the in-flight write and starts the next one."
  @spec sent(t()) :: t()
  def sent(queue) do
    flush(%{queue | queued_bytes: queue.queued_bytes - queue.in_flight, in_flight: 0})
  end

  @doc "True when nothing is queued or in flight."
  @spec idle?(t()) :: boolean()
  def idle?(queue), do: queue.queued_bytes == 0

  defp apply_transform(%{transform: nil} = queue, iodata), do: {iodata, queue}

  defp apply_transform(%{transform: {module, state}} = queue, iodata) do
    {bytes, state} = module.transform(iodata, state)
    {bytes, %{queue | transform: {module, state}}}
  end

  defp finish_transform(%{transform: nil} = queue), do: {[], queue}

  defp finish_transform(%{transform: {module, state}} = queue) do
    queue = %{queue | transform: nil}

    if Code.ensure_loaded?(module) and function_exported?(module, :finish, 1) do
      {trailer, _state} = module.finish(state)
      {trailer, queue}
    else
      {[], queue}
    end
  end

  defp append(queue, bytes), do: %{queue | pending: [queue.pending | bytes]}

  defp flush(%{in_flight: 0, queued_bytes: queued} = queue) when queued > 0 do
    %Handle{adapter: adapter} = handle = queue.handle
    :ok = adapter.send(handle, queue.pending)
    %{queue | pending: [], in_flight: queued}
  end

  defp flush(queue), do: queue

  defp emit_slow_client(queue) do
    %Handle{adapter: adapter, ref: ref, peer: peer} = queue.handle

    :telemetry.execute(
      @event,
      %{queued_bytes: queue.queued_bytes, limit_bytes: queue.limit},
      %{connection: self(), connection_id: ref, peer: peer, transport: adapter}
    )
  end
end
