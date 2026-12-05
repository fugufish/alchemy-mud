defmodule AlchemyCore.EventBus.Subscription do
  @moduledoc """
  One event bus subscription and the shared handler invoker.

  A subscription comes from a runtime spec (`new/1`) or from a plugin
  `:event_handlers` registration (`from_registration/1`). Both use the same
  rules:

    * `filter` (required): `:all`, or a non-empty map with any of `:type`,
      `:topic` and `:target`. A present key matches by exact equality.
    * `mode` (required): `:sync` or `:async`.
    * `order`: integer, default `0`. Sync handlers run by `{order, id}`.
    * `exclusive`: any non-nil term naming a slot only one subscription may fill.
    * `queue_limit`: positive integer, default `1_000`. Async only.
    * `config`: passed as the second argument of `handle_event/2`.

  A runtime handler is a module implementing `Alchemy.EventHandler` or a
  1-arity function. A plugin handler must be a module. Plugin subscription ids
  are `{:plugin, owner, key}`, a shape runtime ids may not use.

  `ref` and `counter` belong to the current async worker incarnation and are
  replaced on every worker start. The struct never holds a pid.
  """

  alias Alchemy.Plugin.Registration
  alias AlchemyCore.EventBus.HandlerError

  @context_key :"$alchemy_event"
  @default_queue_limit 1_000
  @filter_keys [:type, :topic, :target]
  @spec_keys [:id, :filter, :mode, :order, :handler, :config, :queue_limit, :exclusive]

  defstruct [
    :id,
    :owner,
    :filter,
    :mode,
    :handler,
    :config,
    :exclusive,
    :ref,
    :counter,
    order: 0,
    queue_limit: @default_queue_limit,
    status: :active
  ]

  @type filter :: :all | %{optional(:type | :topic | :target) => term()}

  @type t :: %__MODULE__{
          id: term(),
          owner: atom() | nil,
          filter: filter(),
          mode: :sync | :async,
          order: integer(),
          handler: module() | (Alchemy.Event.t() -> term()),
          config: term(),
          queue_limit: pos_integer(),
          exclusive: term(),
          ref: reference() | nil,
          counter: :atomics.atomics_ref() | nil,
          status: :active | :failed
        }

  @doc "The process-dictionary key holding the event being handled."
  def context_key, do: @context_key

  @doc """
  Builds a runtime subscription from a map or keyword spec.

  Returns `{:error, reason}` for an unknown key, a missing or invalid field,
  or a reserved `{:plugin, _, _}` id.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, term()}
  def new(spec) when is_list(spec) do
    if Keyword.keyword?(spec), do: new(Map.new(spec)), else: {:error, {:invalid, :spec}}
  end

  def new(spec) when is_map(spec) do
    with :ok <- reject_unknown(spec),
         {:ok, id} <- fetch_id(spec),
         {:ok, handler} <- runtime_handler(spec),
         {:ok, fields} <- options(spec) do
      {:ok, struct!(__MODULE__, [id: id, owner: nil, handler: handler] ++ fields)}
    end
  end

  def new(_spec), do: {:error, {:invalid, :spec}}

  @doc """
  Validates an `:event_handlers` registration without building a subscription.
  """
  @spec validate_registration(Registration.t()) :: :ok | {:error, term()}
  def validate_registration(registration) do
    with {:ok, _subscription} <- from_registration(registration), do: :ok
  end

  @doc """
  Builds the plugin subscription `{:plugin, owner, key}` from a registration.
  Metadata keys this module does not read are ignored.
  """
  @spec from_registration(Registration.t()) :: {:ok, t()} | {:error, term()}
  def from_registration(%Registration{type: :event_handlers} = registration) do
    %Registration{owner: owner, key: key, module: module, metadata: metadata} = registration

    with :ok <- check_metadata(metadata),
         :ok <- check_module(module),
         {:ok, fields} <- options(metadata) do
      {:ok,
       struct!(__MODULE__, [id: {:plugin, owner, key}, owner: owner, handler: module] ++ fields)}
    end
  end

  def from_registration(%Registration{type: type}), do: {:error, {:invalid_type, type}}
  def from_registration(_other), do: {:error, {:invalid, :registration}}

  @doc "Whether the subscription's filter matches the event."
  @spec matches?(t(), Alchemy.Event.t()) :: boolean()
  def matches?(%__MODULE__{filter: :all}, _event), do: true

  def matches?(%__MODULE__{filter: filter}, event) when is_map(filter) do
    Enum.all?(filter, fn {key, value} -> Map.fetch!(event, key) == value end)
  end

  @doc "Sorts subscriptions by `{order, id}` in Erlang term order."
  @spec sort_sync([t()]) :: [t()]
  def sort_sync(subscriptions), do: Enum.sort_by(subscriptions, &{&1.order, &1.id})

  @doc """
  Calls the subscription's handler with `event` as the handler context.

  Returns `{:ok, value}` (`:ok` is recorded as the value `:ok`) or
  `{:error, %HandlerError{}}`. Raises, throws and exits are caught.
  """
  @spec invoke(t(), Alchemy.Event.t()) :: {:ok, term()} | {:error, HandlerError.t()}
  def invoke(%__MODULE__{} = subscription, event) do
    Process.put(@context_key, event)

    try do
      subscription |> call(event) |> normalize(subscription, event)
    catch
      :error, reason ->
        exception = Exception.normalize(:error, reason, __STACKTRACE__)
        {:error, handler_error(subscription, event, :raise, exception, __STACKTRACE__)}

      :throw, value ->
        {:error, handler_error(subscription, event, :throw, value, __STACKTRACE__)}

      :exit, reason ->
        {:error, handler_error(subscription, event, :exit, reason, __STACKTRACE__)}
    after
      Process.delete(@context_key)
    end
  end

  defp call(%__MODULE__{handler: handler}, event) when is_function(handler, 1),
    do: handler.(event)

  defp call(%__MODULE__{handler: module, config: config}, event),
    do: module.handle_event(event, config)

  defp normalize(:ok, _subscription, _event), do: {:ok, :ok}
  defp normalize({:ok, value}, _subscription, _event), do: {:ok, value}

  defp normalize({:error, reason}, subscription, event),
    do: {:error, handler_error(subscription, event, :error, reason, [])}

  defp normalize(other, subscription, event),
    do: {:error, handler_error(subscription, event, :error, {:bad_return, other}, [])}

  defp handler_error(subscription, event, kind, reason, stacktrace) do
    %HandlerError{
      subscription_id: subscription.id,
      owner: subscription.owner,
      event_id: event_id(event),
      kind: kind,
      reason: reason,
      stacktrace: stacktrace
    }
  end

  defp event_id(%{id: id}), do: id
  defp event_id(_event), do: nil

  defp reject_unknown(spec) do
    case Enum.find(Map.keys(spec), &(&1 not in @spec_keys)) do
      nil -> :ok
      key -> {:error, {:unknown_field, key}}
    end
  end

  defp fetch_id(spec) do
    case Map.fetch(spec, :id) do
      :error -> {:error, {:missing, :id}}
      {:ok, nil} -> {:error, {:missing, :id}}
      {:ok, {:plugin, _owner, _key} = id} -> {:error, {:reserved_id, id}}
      {:ok, id} -> {:ok, id}
    end
  end

  defp runtime_handler(spec) do
    case Map.fetch(spec, :handler) do
      :error -> {:error, {:missing, :handler}}
      {:ok, fun} when is_function(fun, 1) -> {:ok, fun}
      {:ok, module} when is_atom(module) and not is_nil(module) -> module_handler(module)
      {:ok, _other} -> {:error, {:invalid, :handler}}
    end
  end

  defp module_handler(module) do
    case check_module(module) do
      :ok -> {:ok, module}
      error -> error
    end
  end

  defp check_metadata(metadata) when is_map(metadata), do: :ok
  defp check_metadata(_metadata), do: {:error, {:invalid, :metadata}}

  defp check_module(module) when is_atom(module) and not is_nil(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :handle_event, 2),
      do: :ok,
      else: {:error, {:invalid, :handler}}
  end

  defp check_module(_module), do: {:error, {:invalid, :handler}}

  defp options(source) do
    with {:ok, filter} <- filter(source),
         {:ok, mode} <- mode(source),
         {:ok, order} <- optional(source, :order, 0, &is_integer/1),
         {:ok, queue_limit} <-
           optional(source, :queue_limit, @default_queue_limit, &(is_integer(&1) and &1 > 0)),
         {:ok, exclusive} <- optional(source, :exclusive, nil, &(not is_nil(&1))) do
      {:ok,
       [
         filter: filter,
         mode: mode,
         order: order,
         queue_limit: queue_limit,
         exclusive: exclusive,
         config: Map.get(source, :config)
       ]}
    end
  end

  defp filter(source) do
    case Map.fetch(source, :filter) do
      :error ->
        {:error, {:missing, :filter}}

      {:ok, :all} ->
        {:ok, :all}

      {:ok, filter} when is_map(filter) and map_size(filter) > 0 ->
        if Enum.all?(filter, fn {key, value} -> key in @filter_keys and not is_nil(value) end),
          do: {:ok, filter},
          else: {:error, {:invalid, :filter}}

      {:ok, _other} ->
        {:error, {:invalid, :filter}}
    end
  end

  defp mode(source) do
    case Map.fetch(source, :mode) do
      :error -> {:error, {:missing, :mode}}
      {:ok, mode} when mode in [:sync, :async] -> {:ok, mode}
      {:ok, _other} -> {:error, {:invalid, :mode}}
    end
  end

  # Only an omitted key takes the default; a present value, `nil` included,
  # must pass `valid?`.
  defp optional(source, key, default, valid?) do
    case Map.fetch(source, key) do
      :error -> {:ok, default}
      {:ok, value} -> if valid?.(value), do: {:ok, value}, else: {:error, {:invalid, key}}
    end
  end
end
