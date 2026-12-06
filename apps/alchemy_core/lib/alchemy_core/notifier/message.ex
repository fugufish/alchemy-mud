defmodule AlchemyCore.Notifier.Message do
  @moduledoc "Validation and serialization of durable notifier messages."

  @types %{command: "command", presentation: "presentation"}
  @decoded_types Map.new(@types, fn {atom, name} -> {name, atom} end)

  def new(attrs) when is_map(attrs) do
    with {:ok, direction} <- direction(Map.get(attrs, :direction)),
         {:ok, type} <- message_type(Map.get(attrs, :message_type)),
         :ok <- schema_version(Map.get(attrs, :schema_version)),
         {:ok, payload} <- payload(Map.get(attrs, :payload)),
         {:ok, route} <- route(direction, attrs) do
      {:ok,
       %{
         direction: direction,
         route_key: route,
         message_type: type,
         payload: payload,
         schema_version: 1,
         session_id: Map.get(attrs, :session_id),
         session_incarnation: Map.get(attrs, :session_incarnation)
       }}
    end
  end

  def new(_), do: {:error, {:invalid, :attrs}}

  def decode_type(name), do: Map.fetch(@decoded_types, name)

  defp direction(value) when value in [:inbound, :outbound], do: {:ok, Atom.to_string(value)}
  defp direction(_), do: {:error, {:invalid, :direction}}

  defp message_type(value) when is_atom(value) do
    case Map.fetch(@types, value) do
      {:ok, name} -> {:ok, name}
      :error -> {:error, {:invalid, :message_type}}
    end
  end

  defp message_type(_), do: {:error, {:invalid, :message_type}}

  defp schema_version(1), do: :ok
  defp schema_version(_), do: {:error, {:invalid, :schema_version}}

  defp payload(value) when is_map(value) do
    if json_value?(value) do
      {:ok, JSON.encode!(value)}
    else
      {:error, {:invalid, :payload}}
    end
  rescue
    _ -> {:error, {:invalid, :payload}}
  end

  defp payload(_), do: {:error, {:invalid, :payload}}

  defp json_value?(nil), do: true
  defp json_value?(value) when is_boolean(value) or is_number(value), do: true
  defp json_value?(value) when is_binary(value), do: valid_text?(value)
  defp json_value?(value) when is_list(value), do: Enum.all?(value, &json_value?/1)

  defp json_value?(value) when is_map(value) and not is_struct(value) do
    keys = Enum.map(Map.keys(value), &json_key/1)

    Enum.all?(keys, &is_binary/1) and MapSet.size(MapSet.new(keys)) == map_size(value) and
      Enum.all?(Map.values(value), &json_value?/1)
  end

  defp json_value?(_), do: false

  defp json_key(key) when is_atom(key), do: json_key(Atom.to_string(key))
  defp json_key(key) when is_binary(key), do: if(valid_text?(key), do: key, else: nil)
  defp json_key(_), do: nil

  defp valid_text?(value), do: String.valid?(value) and not String.contains?(value, <<0>>)

  defp route("inbound", %{route_key: key} = attrs) when is_binary(key) and byte_size(key) > 0 do
    if String.starts_with?(key, "session:") or Map.has_key?(attrs, :session_id) or
         Map.has_key?(attrs, :session_incarnation) or not valid_text?(key) do
      {:error, {:invalid, :route_key}}
    else
      {:ok, key}
    end
  end

  defp route("inbound", _), do: {:error, {:invalid, :route_key}}

  defp route("outbound", attrs) do
    session_id = Map.get(attrs, :session_id)
    incarnation = Map.get(attrs, :session_incarnation)

    cond do
      Map.has_key?(attrs, :route_key) ->
        {:error, {:invalid, :route_key}}

      not (is_binary(session_id) and byte_size(session_id) > 0 and valid_text?(session_id)) ->
        {:error, {:invalid, :session_id}}

      not (is_binary(incarnation) and byte_size(incarnation) > 0 and valid_text?(incarnation)) ->
        {:error, {:invalid, :session_incarnation}}

      true ->
        {:ok,
         "session:#{byte_size(session_id)}:#{session_id}:#{byte_size(incarnation)}:#{incarnation}"}
    end
  end
end
