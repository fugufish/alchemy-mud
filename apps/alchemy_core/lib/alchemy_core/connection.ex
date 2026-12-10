defmodule AlchemyCore.Connection do
  @moduledoc """
  One process per client socket.

  The connection serializes everything for its socket: the base Telnet parser,
  option negotiation, protocol handler decode and encode, session callbacks,
  the bounded output queue, and the idle and negotiation timers. It talks to
  the socket only through its `AlchemyCore.Transport.Handle` adapter, so the
  acceptor library can be swapped without touching this module.

  Connections run under `AlchemyCore.ConnectionSupervisor` as `:temporary`
  children. Client closes, transport loss and idle timeouts stop with
  `:normal`; slow clients, write errors and oversized frames stop with
  `{:shutdown, _}`, so none of them reach the crash log.
  """

  use GenServer, restart: :temporary

  @behaviour Alchemy.Outbound

  require Logger

  alias AlchemyCore.Connection.{Negotiation, OutputQueue}
  alias AlchemyCore.Telnet.{Encoder, Parser}
  alias AlchemyCore.Transport.Handle

  @required [
    :handlers,
    :session,
    :max_frame_bytes,
    :oversize_policy,
    :max_output_queue_bytes,
    :idle_timeout_ms,
    :negotiation_timeout_ms
  ]

  @doc """
  Starts a connection for `handle` under `opts[:supervisor]`, falling back to
  `AlchemyCore.ConnectionSupervisor`.
  """
  @spec start(Handle.t(), keyword()) :: DynamicSupervisor.on_start_child()
  def start(%Handle{} = handle, opts) do
    {supervisor, opts} = Keyword.pop(opts, :supervisor, AlchemyCore.ConnectionSupervisor)
    DynamicSupervisor.start_child(supervisor, {__MODULE__, {handle, opts}})
  end

  @doc false
  def start_link({handle, opts}), do: GenServer.start_link(__MODULE__, {handle, opts})

  @doc """
  Encodes `message` and queues it for the client.

  An unclaimed `{:text, iodata}` or `{:prompt, iodata}` is NVT-encoded. An
  unclaimed `{:data, _, _}` is dropped without a warning. Any other unclaimed
  message is dropped and logged at warning level.

  Returns `{:error, :slow_client}` when this push overflowed the output queue
  (the connection then stops), or `{:error, :closed}` when the connection is
  gone.
  """
  @impl Alchemy.Outbound
  @spec push(GenServer.server(), term()) :: :ok | {:error, :slow_client | :closed}
  def push(conn, message) do
    GenServer.call(conn, {:push, message})
  catch
    :exit, _ -> {:error, :closed}
  end

  @doc """
  Asks the first handler that owns `option` to negotiate `verb`.

  `verb` is `:will`, `:wont`, `:do`, or `:dont`. `option` is an integer from
  0 to 255. The handler receives `{:request, verb, option}` and its returned
  negotiation output is applied in order.

  `:ok` means that handler was called and its output applied. It does not
  mean the peer agreed. `{:error, :invalid_request}` is a bad verb or option,
  and no handler is called. `{:error, :unowned_option}` means no handler
  lists the option. `{:error, :slow_client}` means the output queue
  overflowed and the connection stops. `{:error, :closed}` means the
  connection is gone or already closing, or the handler's frames made the
  session stop it. `{:error, :in_connection}` means the caller is the
  connection process itself, such as a session callback; nothing is called.

  Session callbacks run inside the connection, so they negotiate by returning
  `{:request_option, verb, option}` in their messages list instead. Its
  negotiation bytes are queued in order with the surrounding messages, so
  `[{:request_option, :will, 1}, {:prompt, "Password: "}]` sends
  `IAC WILL ECHO` before the prompt. An unowned option is skipped, and an
  invalid verb or option raises `ArgumentError`.

  A handler with no `negotiate/2` clause for the request crashes only this
  connection.
  """
  @spec request_option(GenServer.server(), atom(), integer()) ::
          :ok
          | {:error, :invalid_request | :unowned_option | :slow_client | :closed | :in_connection}
  def request_option(conn, verb, option) do
    cond do
      not valid_request?(verb, option) -> {:error, :invalid_request}
      GenServer.whereis(conn) == self() -> {:error, :in_connection}
      true -> GenServer.call(conn, {:request_option, verb, option})
    end
  catch
    :exit, _ -> {:error, :closed}
  end

  @doc "Diagnostic snapshot of the connection."
  @spec info(GenServer.server()) :: %{
          queued_bytes: non_neg_integer(),
          options: map(),
          handlers: [module()]
        }
  def info(conn), do: GenServer.call(conn, :info)

  @doc """
  Validates connection options. All of these are required: `:handlers`
  (`[module | {module, opts}]`), `:session` (`module | {module, opts}`),
  `:max_frame_bytes`, `:oversize_policy` (`:truncate | :disconnect`),
  `:max_output_queue_bytes`, `:idle_timeout_ms` and `:negotiation_timeout_ms`
  (positive integers).
  """
  @spec validate_opts(keyword()) :: :ok | {:error, term()}
  def validate_opts(opts) do
    Enum.reduce_while(@required, :ok, fn key, :ok ->
      case Keyword.fetch(opts, key) do
        :error ->
          {:halt, {:error, {:missing_option, key}}}

        {:ok, value} ->
          if valid?(key, value),
            do: {:cont, :ok},
            else: {:halt, {:error, {:invalid_option, key, value}}}
      end
    end)
  end

  defp valid?(:handlers, handlers),
    do: is_list(handlers) and Enum.all?(handlers, &module_spec?/1)

  defp valid?(:session, session), do: module_spec?(session)
  defp valid?(:oversize_policy, policy), do: policy in [:truncate, :disconnect]
  defp valid?(_key, value), do: is_integer(value) and value > 0

  defp valid_request?(verb, option)
       when verb in [:will, :wont, :do, :dont] and is_integer(option),
       do: option in 0..255

  defp valid_request?(_verb, _option), do: false

  defp module_spec?({module, _opts}), do: is_atom(module) and not is_nil(module)
  defp module_spec?(module), do: is_atom(module) and not is_nil(module)

  # Server

  @impl true
  def init({%Handle{} = handle, opts}) do
    case validate_opts(opts) do
      :ok ->
        Process.monitor(handle.pid)
        {:ok, new_state(handle, opts), {:continue, :start}}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  defp new_state(handle, opts) do
    handlers = Enum.map(opts[:handlers], &split_spec/1)

    %{
      handle: handle,
      parser:
        Parser.new(
          max_frame_bytes: opts[:max_frame_bytes],
          oversize_policy: opts[:oversize_policy]
        ),
      handlers: handlers,
      negotiation: Negotiation.new(handlers, opts[:negotiation_timeout_ms]),
      session: split_spec(opts[:session]),
      session_started: false,
      queue: OutputQueue.new(handle, opts[:max_output_queue_bytes]),
      idle_timeout_ms: opts[:idle_timeout_ms],
      idle: nil,
      closing: nil
    }
  end

  defp split_spec({module, opts}), do: {module, opts}
  defp split_spec(module), do: {module, []}

  @impl true
  def handle_continue(:start, state) do
    result =
      case state |> reset_idle() |> init_handlers() do
        {:ok, state} -> init_session(state)
        other -> other
      end

    reply(result)
  end

  defp init_handlers(state) do
    state.handlers
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, state}, fn {{module, opts}, index}, {:ok, state} ->
      {:ok, handler_state, outs} = module.init(opts)
      handlers = List.replace_at(state.handlers, index, {module, handler_state})
      {negotiation, ops} = Negotiation.emit(state.negotiation, outs)

      %{state | handlers: handlers, negotiation: negotiation}
      |> apply_ops(ops)
      |> halt_unless_ok()
    end)
  end

  defp init_session(state) do
    {module, opts} = state.session

    context = %{
      connection: self(),
      peer: state.handle.peer,
      options: Negotiation.options(state.negotiation)
    }

    case module.init(context, opts) do
      {:ok, session_state, messages} ->
        %{state | session: {module, session_state}, session_started: true}
        |> enqueue_messages(messages)

      {:stop, reason, messages} ->
        case enqueue_messages(state, messages) do
          {:ok, state} -> begin_close(state, reason)
          other -> other
        end
    end
  end

  @impl true
  def handle_call({:push, _message}, _from, %{closing: reason} = state) when reason != nil,
    do: {:reply, {:error, :closed}, state}

  def handle_call({:push, message}, _from, state) do
    case enqueue_messages(state, [message]) do
      {:ok, state} -> {:reply, :ok, state}
      {:stop, reason, state} -> {:stop, reason, {:error, :slow_client}, state}
    end
  end

  def handle_call({:request_option, _verb, _option}, _from, %{closing: reason} = state)
      when reason != nil,
      do: {:reply, {:error, :closed}, state}

  def handle_call({:request_option, verb, option}, _from, state) do
    case request(state, verb, option) do
      {:error, :unowned_option} ->
        {:reply, {:error, :unowned_option}, state}

      {:ok, state} ->
        {:reply, :ok, state}

      {:stop, {:shutdown, :slow_client} = reason, state} ->
        {:stop, reason, {:error, :slow_client}, state}

      {:stop, reason, state} ->
        {:stop, reason, {:error, :closed}, state}
    end
  end

  def handle_call(:info, _from, state) do
    info = %{
      queued_bytes: state.queue.queued_bytes,
      options: Negotiation.options(state.negotiation),
      handlers: Enum.map(state.handlers, &elem(&1, 0))
    }

    {:reply, info, state}
  end

  @impl true
  def handle_info({:alchemy_transport, ref, event}, %{handle: %Handle{ref: ref}} = state),
    do: transport_event(event, state)

  def handle_info({:alchemy_negotiation_timeout, side, option, token}, state) do
    {negotiation, handlers, ops} =
      Negotiation.timeout(state.negotiation, state.handlers, side, option, token)

    %{state | negotiation: negotiation, handlers: handlers}
    |> apply_ops(ops)
    |> reply()
  end

  # Handlers that export `flush/1` report their last frames before the close,
  # unless the session has already asked to stop. The stop is `:normal`
  # whatever the session does with them.
  def handle_info({:alchemy_idle_timeout, token}, %{idle: {_timer, token}} = state) do
    state =
      case flush_handlers(state) do
        [] -> state
        frames -> frames |> handle_frames(state) |> result_state()
      end

    close_transport(state)
    {:stop, :normal, state}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, %{handle: %Handle{pid: pid}} = state),
    do: {:stop, :normal, state}

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  # A transform still installed here is finished without delivering its
  # trailer; a graceful close has already cleared it.
  def terminate(reason, %{session_started: true, session: {module, session_state}} = state) do
    try do
      if Code.ensure_loaded?(module) and function_exported?(module, :terminate, 2) do
        module.terminate(reason, session_state)
      end
    after
      _ = OutputQueue.release_transform(state.queue)
    end

    :ok
  end

  def terminate(_reason, state) do
    _ = OutputQueue.release_transform(state.queue)
    :ok
  end

  # Transport events

  # While final output drains, inbound chunks are acked and discarded: the
  # adapter may not process our pending write until its chunk is acked.
  defp transport_event({:data, _bin}, %{closing: reason} = state) when reason != nil do
    ack(state)
    {:noreply, state}
  end

  defp transport_event({:data, bin}, state) do
    state = reset_idle(state)
    {status, events, parser} = Parser.feed(state.parser, bin)

    case run_events(events, %{state | parser: parser}) do
      {:ok, %{closing: {:stop, _}} = state} ->
        ack(state)
        {:noreply, state}

      {:ok, state} when status == :disconnect ->
        close_transport(state)
        {:stop, {:shutdown, :frame_too_large}, state}

      {:ok, state} ->
        ack(state)
        {:noreply, state}

      other ->
        reply(other)
    end
  end

  defp transport_event(:sent, state) do
    state = %{state | queue: OutputQueue.sent(state.queue)}
    reply(maybe_finish_close(state))
  end

  defp transport_event({:error, reason}, state),
    do: {:stop, {:shutdown, {:transport_error, reason}}, state}

  defp transport_event(:closed, state), do: {:stop, :normal, state}

  # Inbound pipeline

  defp run_events(events, state) do
    Enum.reduce_while(events, {:ok, state}, fn event, {:ok, state} ->
      case run_event(event, state) do
        {:ok, %{closing: nil}} = ok -> {:cont, ok}
        other -> {:halt, other}
      end
    end)
  end

  defp run_event({verb, _option} = event, state) when verb in [:will, :wont, :do, :dont] do
    {negotiation, handlers, ops} = Negotiation.inbound(state.negotiation, state.handlers, event)
    apply_ops(%{state | negotiation: negotiation, handlers: handlers}, ops)
  end

  # A handler's decode outs are applied before any frame reaches the session,
  # and before the next parser event is processed.
  defp run_event(event, state) do
    {frames, outs, state} = decode(event, state)
    {negotiation, ops} = Negotiation.emit(state.negotiation, outs)

    case apply_ops(%{state | negotiation: negotiation}, ops) do
      {:ok, state} -> handle_frames(frames, state)
      other -> other
    end
  end

  # `{:pass, frames, outs, state}` never claims the event: its frames and outs
  # accumulate in handler order ahead of whatever the event finally yields.
  defp decode(event, state) do
    result =
      state.handlers
      |> Enum.with_index()
      |> Enum.reduce_while({:pass, state.handlers, [], []}, fn {{module, handler_state}, index},
                                                               {:pass, handlers, pre, outs} ->
        case module.decode(event, handler_state) do
          {:frames, frames, handler_state} ->
            handlers = List.replace_at(handlers, index, {module, handler_state})
            {:halt, {:frames, handlers, pre ++ frames, outs}}

          {:frames, frames, more_outs, handler_state} ->
            handlers = List.replace_at(handlers, index, {module, handler_state})
            {:halt, {:frames, handlers, pre ++ frames, outs ++ more_outs}}

          {:pass, handler_state} ->
            {:cont, {:pass, List.replace_at(handlers, index, {module, handler_state}), pre, outs}}

          {:pass, frames, more_outs, handler_state} ->
            handlers = List.replace_at(handlers, index, {module, handler_state})
            {:cont, {:pass, handlers, pre ++ frames, outs ++ more_outs}}
        end
      end)

    case {result, event} do
      {{:frames, handlers, frames, outs}, _} ->
        {frames, outs, %{state | handlers: handlers}}

      {{:pass, handlers, pre, outs}, {:line, line}} ->
        {pre ++ [{:line, line}], outs, %{state | handlers: handlers}}

      {{:pass, handlers, pre, outs}, _} ->
        {pre, outs, %{state | handlers: handlers}}
    end
  end

  defp handle_frames(frames, state) do
    Enum.reduce_while(frames, {:ok, state}, fn frame, {:ok, state} ->
      {module, session_state} = state.session

      case module.handle_frame(frame, session_state) do
        {:ok, session_state, messages} ->
          %{state | session: {module, session_state}}
          |> enqueue_messages(messages)
          |> halt_unless_ok()

        {:stop, reason, session_state, messages} ->
          %{state | session: {module, session_state}}
          |> enqueue_messages(messages)
          |> then(fn
            {:ok, state} -> begin_close(state, reason)
            other -> other
          end)
          |> then(&{:halt, &1})
      end
    end)
  end

  # Outbound pipeline

  # A session's `{:request_option, verb, option}` message negotiates in place,
  # so its bytes stay in order with the messages around it.
  defp enqueue_messages(state, messages) do
    Enum.reduce_while(messages, {:ok, state}, fn
      {:request_option, verb, option}, {:ok, state} ->
        unless valid_request?(verb, option) do
          raise ArgumentError,
                "invalid {:request_option, verb, option} message: " <>
                  inspect({:request_option, verb, option})
        end

        case request(state, verb, option) do
          {:error, :unowned_option} -> {:cont, {:ok, state}}
          other -> halt_unless_ok(other)
        end

      message, {:ok, state} ->
        case encode(message, state) do
          {nil, state} -> {:cont, {:ok, state}}
          {bytes, state} -> state |> enqueue(bytes) |> halt_unless_ok()
        end
    end)
  end

  defp request(state, verb, option) do
    case Negotiation.request(state.negotiation, state.handlers, verb, option) do
      {:ok, negotiation, handlers, ops} ->
        apply_ops(%{state | negotiation: negotiation, handlers: handlers}, ops)

      {:error, :unowned_option} = error ->
        error
    end
  end

  defp encode(message, state) do
    result =
      state.handlers
      |> Enum.with_index()
      |> Enum.find_value(fn {{module, handler_state}, index} ->
        case module.encode(message, handler_state) do
          {:ok, bytes, handler_state} -> {bytes, index, module, handler_state}
          :pass -> nil
        end
      end)

    case {result, message} do
      {{bytes, index, module, handler_state}, _} ->
        {bytes,
         %{state | handlers: List.replace_at(state.handlers, index, {module, handler_state})}}

      {nil, {:text, text}} ->
        {Encoder.escape(text), state}

      {nil, {:prompt, text}} ->
        {Encoder.escape(text), state}

      {nil, {:data, _, _}} ->
        Logger.debug("unclaimed data term dropped: #{inspect(message)}")
        {nil, state}

      {nil, _} ->
        Logger.warning("dropping output no protocol handler encodes: #{inspect(message)}")
        {nil, state}
    end
  end

  defp apply_ops(state, ops) do
    Enum.reduce_while(ops, {:ok, state}, fn
      {:send, bytes}, {:ok, state} ->
        state |> enqueue(bytes) |> halt_unless_ok()

      {:transform, transform}, {:ok, state} ->
        case OutputQueue.set_transform(state.queue, transform) do
          {:ok, queue} ->
            {:cont, {:ok, %{state | queue: queue}}}

          {:overflow, queue} ->
            state = %{state | queue: queue}
            close_transport(state)
            {:halt, {:stop, {:shutdown, :slow_client}, state}}
        end

      {:frames, frames}, {:ok, state} ->
        frames |> handle_frames(state) |> halt_unless_ok()
    end)
  end

  defp enqueue(state, bytes) do
    case OutputQueue.push(state.queue, bytes) do
      {:ok, queue} ->
        {:ok, %{state | queue: queue}}

      {:overflow, queue} ->
        state = %{state | queue: queue}
        close_transport(state)
        {:stop, {:shutdown, :slow_client}, state}
    end
  end

  # Closing

  defp begin_close(state, reason), do: maybe_finish_close(%{state | closing: {:stop, reason}})

  # Once output drains, an installed transform is finished and its trailer
  # written; the close waits for that write's `:sent`.
  defp maybe_finish_close(%{closing: {:stop, reason}} = state) do
    case finish_if_idle(state) do
      {:overflow, state} ->
        close_transport(state)
        {:stop, {:shutdown, :slow_client}, state}

      {:ok, state} ->
        if OutputQueue.idle?(state.queue) do
          close_transport(state)
          {:stop, stop_reason(reason), state}
        else
          {:ok, state}
        end
    end
  end

  defp maybe_finish_close(state), do: {:ok, state}

  defp finish_if_idle(%{queue: %{transform: nil}} = state), do: {:ok, state}

  defp finish_if_idle(%{queue: queue} = state) do
    if OutputQueue.idle?(queue) do
      case OutputQueue.set_transform(queue, nil) do
        {:ok, queue} -> {:ok, %{state | queue: queue}}
        {:overflow, queue} -> {:overflow, %{state | queue: queue}}
      end
    else
      {:ok, state}
    end
  end

  defp stop_reason(reason) when reason in [:normal, :shutdown], do: reason
  defp stop_reason({:shutdown, _} = reason), do: reason
  defp stop_reason(reason), do: {:shutdown, reason}

  defp flush_handlers(%{closing: closing}) when closing != nil, do: []

  defp flush_handlers(state) do
    Enum.flat_map(state.handlers, fn {module, handler_state} ->
      if Code.ensure_loaded?(module) and function_exported?(module, :flush, 1),
        do: module.flush(handler_state),
        else: []
    end)
  end

  defp result_state({:ok, state}), do: state
  defp result_state({:stop, _reason, state}), do: state

  defp ack(%{handle: %Handle{adapter: adapter} = handle}), do: :ok = adapter.ack(handle)

  defp close_transport(%{handle: %Handle{adapter: adapter} = handle}), do: adapter.close(handle)

  # Idle timer: only inbound chunks reset it.

  defp reset_idle(state) do
    case state.idle do
      {timer, _token} -> Process.cancel_timer(timer)
      nil -> :ok
    end

    token = make_ref()
    timer = Process.send_after(self(), {:alchemy_idle_timeout, token}, state.idle_timeout_ms)
    %{state | idle: {timer, token}}
  end

  # Helpers

  defp halt_unless_ok({:ok, _state} = ok), do: {:cont, ok}
  defp halt_unless_ok(other), do: {:halt, other}

  defp reply({:ok, state}), do: {:noreply, state}
  defp reply({:stop, reason, state}), do: {:stop, reason, state}
end
