defmodule AlchemyGmcp.Message do
  @moduledoc """
  Pure GMCP name, JSON, and `Core.Supports` rules.

  `split/1` divides an unescaped `SB 201` body on the first `0x20`. The
  name keeps its original bytes. No space is `data: :absent`. A space makes
  the remainder JSON, and `{:json, nil}` is JSON `null`, which is distinct
  from `:absent`. Invalid JSON or a name that fails the inbound rule is
  `:ignore`.

  An inbound name is non-empty, has at least one `.`, and has no empty
  segment. A segment may contain any byte except `.` and `0x20`, including
  `0xFF`. An outbound name is ASCII only:

      segment = [A-Za-z][A-Za-z0-9_]*
      message = segment ("." segment)+

  `apply_supports/3` takes the current map, a `core/1` kind, and the `data`
  from `split/1`. `:set`, `:add`, and `:remove` apply only to a JSON list of
  valid entries, all or nothing. A result with more than `max_supports/0`
  keys is refused. `:remove` is not refused for size. Any other kind leaves
  the map unchanged.

  `supported?/2` is true when any leading dot-prefix of the downcased
  message is a key. `Char.Skills.List` checks `"char"`, `"char.skills"`,
  and `"char.skills.list"`.
  """

  @typedoc "Package name to a version. `nil` means the client omitted one."
  @type supports :: %{optional(String.t()) => nil | non_neg_integer()}

  @typedoc "No JSON text, or one decoded JSON value."
  @type data :: :absent | {:json, term()}

  @typedoc "Case-insensitive Core message kind."
  @type core :: nil | :hello | :set | :add | :remove

  @max_supports 256

  @outbound_name ~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+\z/
  @package ~r/\A[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)*\z/
  @version ~r/\A[0-9]+\z/

  @doc """
  Splits a GMCP body into a message name and its payload.

  Returns `:ignore` when the body is not a binary, the name fails the
  inbound rule, or the text after the first space is not JSON.
  """
  @spec split(binary()) :: {:ok, binary(), data()} | :ignore
  def split(body) when is_binary(body) do
    case :binary.split(body, " ") do
      [message] ->
        accept(message, :absent)

      [message, json] ->
        accept(message, decode_json(json))
    end
  end

  def split(_body), do: :ignore

  @doc """
  Whether `send/3` may transmit this message name.

  Requires one or more dotted ASCII segments. `Core`, `Core.`, `.Hello`,
  a space, and any `0xFF` byte are rejected.
  """
  @spec valid_outbound_name?(term()) :: boolean()
  def valid_outbound_name?(message) when is_binary(message) do
    String.valid?(message) and Regex.match?(@outbound_name, message)
  end

  def valid_outbound_name?(_message), do: false

  @doc """
  Classifies a message name: `:hello`, `:set`, `:add`, `:remove`, or `nil`.

  Comparison is case-insensitive. A `0xFF` byte is left in place and does
  not match a Core name.
  """
  @spec core(binary()) :: core()
  def core(message) when is_binary(message) do
    case String.downcase(message) do
      "core.hello" -> :hello
      "core.supports.set" -> :set
      "core.supports.add" -> :add
      "core.supports.remove" -> :remove
      _other -> nil
    end
  end

  def core(_message), do: nil

  @doc "The most package keys a Supports map may hold."
  @spec max_supports() :: 256
  def max_supports, do: @max_supports

  @doc """
  Returns the supports map after one Core message.

  `kind` is the result of `core/1`. `data` is the result of `split/1`.
  The map is unchanged when `kind` is not `:set`, `:add`, or `:remove`,
  when `data` is not a JSON list of valid entries, or when Set or Add
  would store more than `max_supports/0` keys. Duplicate packages collapse
  before that count, and the later entry wins.
  """
  @spec apply_supports(supports(), core(), data()) :: supports()
  def apply_supports(supports, kind, {:json, entries})
      when is_map(supports) and kind in [:set, :add, :remove] and is_list(entries) do
    case parse_entries(entries) do
      {:ok, parsed} -> commit(supports, kind, parsed)
      :error -> supports
    end
  end

  def apply_supports(supports, _kind, _data) when is_map(supports), do: supports

  @doc """
  Whether `message` is covered by any package key in `supports`.

  The message is downcased. Each leading `package.sub` prefix is tested,
  including the full name.
  """
  @spec supported?(supports(), binary()) :: boolean()
  def supported?(supports, message) when is_map(supports) and is_binary(message) do
    message
    |> String.downcase()
    |> prefixes()
    |> Enum.any?(&Map.has_key?(supports, &1))
  end

  def supported?(_supports, _message), do: false

  defp accept(_message, :error), do: :ignore

  defp accept(message, data) do
    if valid_inbound_name?(message), do: {:ok, message, data}, else: :ignore
  end

  defp decode_json(json) do
    case JSON.decode(json) do
      {:ok, term} -> {:json, term}
      {:error, _reason} -> :error
    end
  end

  defp valid_inbound_name?(name) do
    case :binary.split(name, ".", [:global]) do
      parts when length(parts) >= 2 ->
        Enum.all?(parts, &inbound_segment?/1)

      _parts ->
        false
    end
  end

  defp inbound_segment?(<<>>), do: false
  defp inbound_segment?(segment), do: :binary.match(segment, <<0x20>>) == :nomatch

  defp parse_entries(entries) do
    Enum.reduce_while(entries, {:ok, []}, fn entry, {:ok, acc} ->
      case parse_entry(entry) do
        {:ok, key, version} -> {:cont, {:ok, [{key, version} | acc]}}
        :error -> {:halt, :error}
      end
    end)
    |> case do
      {:ok, parsed} -> {:ok, Enum.reverse(parsed)}
      :error -> :error
    end
  end

  defp parse_entry(entry) when is_binary(entry) do
    case :binary.split(entry, " ") do
      [package] ->
        if package?(package), do: {:ok, String.downcase(package), nil}, else: :error

      [package, version] ->
        if package?(package) and version?(version) do
          {:ok, String.downcase(package), String.to_integer(version)}
        else
          :error
        end
    end
  end

  defp parse_entry(_entry), do: :error

  defp package?(name), do: Regex.match?(@package, name)
  defp version?(text), do: Regex.match?(@version, text)

  defp commit(supports, :set, entries) do
    cap(supports, Map.new(entries))
  end

  defp commit(supports, :add, entries) do
    next =
      Enum.reduce(entries, supports, fn {key, version}, acc -> Map.put(acc, key, version) end)

    cap(supports, next)
  end

  defp commit(supports, :remove, entries) do
    Enum.reduce(entries, supports, fn {key, _version}, acc -> Map.delete(acc, key) end)
  end

  defp cap(current, next) do
    if map_size(next) > @max_supports, do: current, else: next
  end

  defp prefixes(downcased) do
    downcased
    |> :binary.split(".", [:global])
    |> Enum.scan(fn segment, prefix -> prefix <> "." <> segment end)
  end
end
