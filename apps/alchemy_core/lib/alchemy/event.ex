defmodule Alchemy.Event do
  @moduledoc """
  An in-memory event envelope shared by producers and handlers.

  `new/1` accepts caller attributes and assigns the event ID and timestamp.
  Route workers assign `seq` when they handle the event. `validate/1` checks
  an existing envelope without changing it.
  """

  defmodule ValidationError do
    @moduledoc "An invalid event envelope field."
    defexception [:field, :reason]

    @type t :: %__MODULE__{field: atom(), reason: term()}

    @impl true
    def message(%__MODULE__{field: field, reason: reason}) do
      "invalid event field #{inspect(field)}: #{inspect(reason)}"
    end
  end

  @fields [
    :id,
    :type,
    :schema_version,
    :source,
    :target,
    :topic,
    :correlation_id,
    :causation_id,
    :seq,
    :timestamp,
    :payload
  ]

  @bus_fields [:id, :seq, :timestamp]

  @type t :: %__MODULE__{
          id: binary() | nil,
          type: atom() | nil,
          schema_version: integer() | nil,
          source: term(),
          target: term(),
          topic: atom() | nil,
          correlation_id: binary() | nil,
          causation_id: binary() | nil,
          seq: pos_integer() | nil,
          timestamp: DateTime.t() | nil,
          payload: map()
        }

  defstruct (@fields -- [:payload]) ++ [payload: %{}]

  @doc "The envelope schema versions this process accepts."
  @spec supported_schema_versions() :: [pos_integer()]
  def supported_schema_versions, do: [1]

  @doc """
  Builds and validates an event from a map or keyword list.

  The bus assigns `id`, `seq`, and `timestamp`: `new/1` generates the ID and
  timestamp, and the route worker later stamps the sequence. A root event's
  `correlation_id` defaults to its own ID, even when explicitly set to `nil`;
  `causation_id` defaults to `nil`.

  Returns `{:ok, event}` or `{:error, %ValidationError{field: field, reason: reason}}`.
  """
  @spec new(map() | keyword()) :: {:ok, t()} | {:error, ValidationError.t()}
  def new(attrs) when is_list(attrs) do
    if Keyword.keyword?(attrs), do: new(Map.new(attrs)), else: error(:attrs, {:invalid, attrs})
  end

  def new(attrs) when is_map(attrs) do
    with :ok <- check_unknown_fields(attrs),
         :ok <- check_bus_fields(attrs) do
      id = Ecto.UUID.generate()

      event =
        attrs
        |> Map.put(:id, id)
        |> Map.put(:timestamp, DateTime.utc_now())
        |> Map.update(:correlation_id, id, &(&1 || id))
        |> Map.put_new(:causation_id, nil)
        |> Map.put_new(:payload, %{})
        |> then(&struct!(__MODULE__, &1))

      validate(event)
    end
  end

  def new(attrs), do: error(:attrs, {:invalid, attrs})

  @doc "Checks an existing envelope, including its bus-assigned values."
  @spec validate(t()) :: {:ok, t()} | {:error, ValidationError.t()}
  def validate(%__MODULE__{} = event) do
    with :ok <- required(event, :type),
         :ok <- check_type(event.type),
         :ok <- required(event, :schema_version),
         :ok <- check_schema_version(event.schema_version),
         :ok <- required(event, :source),
         :ok <- check_route(event),
         :ok <- check_payload(event.payload),
         :ok <- check_id(event.id),
         :ok <- check_optional_id(event.correlation_id, :correlation_id),
         :ok <- check_optional_id(event.causation_id, :causation_id),
         :ok <- check_seq(event.seq),
         :ok <- required(event, :timestamp),
         :ok <- check_timestamp(event.timestamp) do
      {:ok, event}
    end
  end

  defp check_unknown_fields(attrs) do
    case Enum.find(Map.keys(attrs), &(&1 not in @fields)) do
      nil -> :ok
      key -> error(:attrs, {:unknown_field, key})
    end
  end

  defp check_bus_fields(attrs) do
    case Enum.find(@bus_fields, &Map.has_key?(attrs, &1)) do
      nil -> :ok
      field -> error(field, {:bus_assigned, field})
    end
  end

  defp required(event, field) do
    if is_nil(Map.fetch!(event, field)), do: error(field, {:missing, field}), else: :ok
  end

  defp check_type(type) when is_atom(type) and type not in [nil, true, false], do: :ok
  defp check_type(type), do: error(:type, {:invalid, type})

  defp check_schema_version(version) do
    if is_integer(version) and version in supported_schema_versions() do
      :ok
    else
      error(:schema_version, {:unsupported, version})
    end
  end

  defp check_route(%{target: nil, topic: nil}),
    do: error(:target_or_topic, {:missing, :target_or_topic})

  defp check_route(%{target: target, topic: topic}) when not is_nil(target) and not is_nil(topic),
    do: error(:target_or_topic, {:conflict, [:target, :topic]})

  defp check_route(%{topic: topic}) when not is_nil(topic) and not is_atom(topic),
    do: error(:topic, {:invalid, topic})

  defp check_route(_event), do: :ok

  defp check_payload(payload) when is_map(payload), do: :ok
  defp check_payload(payload), do: error(:payload, {:invalid, payload})

  defp check_id(id) when is_binary(id) and byte_size(id) > 0, do: :ok
  defp check_id(id), do: error(:id, {:invalid, id})

  defp check_optional_id(nil, _field), do: :ok
  defp check_optional_id(id, _field) when is_binary(id) and byte_size(id) > 0, do: :ok
  defp check_optional_id(id, field), do: error(field, {:invalid, id})

  defp check_seq(nil), do: :ok
  defp check_seq(seq) when is_integer(seq) and seq > 0, do: :ok
  defp check_seq(seq), do: error(:seq, {:invalid, seq})

  defp check_timestamp(%DateTime{}), do: :ok
  defp check_timestamp(timestamp), do: error(:timestamp, {:invalid, timestamp})

  defp error(field, reason), do: {:error, %ValidationError{field: field, reason: reason}}
end
