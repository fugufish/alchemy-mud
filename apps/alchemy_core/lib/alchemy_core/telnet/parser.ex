defmodule AlchemyCore.Telnet.Parser do
  @moduledoc """
  Pure, incremental base Telnet parser.

  Feed it inbound chunks as they arrive; it reassembles sequences split at any
  byte and returns decoded events:

    * `{:line, binary}` - a line ended by `CR LF` or a bare `LF`
    * `{:will | :wont | :do | :dont, option}`
    * `{:subnegotiation, option, binary}`
    * `{:command, byte}` - any other `IAC <byte>` command

  `IAC IAC` decodes to the data byte 255 (also inside subnegotiation) and
  `CR NUL` decodes to `CR`.

  The line buffer and the subnegotiation buffer are each capped at
  `:max_frame_bytes`. With `oversize_policy: :truncate` the first
  `max_frame_bytes` bytes are kept, the rest is discarded up to the terminator,
  and the truncated frame is emitted only when its terminator arrives. With
  `oversize_policy: :disconnect`, `feed/2` returns
  `{:disconnect, events_so_far, parser}` as soon as a buffer would pass the cap.

  Retained partial data is copied, so the parser never keeps references to
  large inbound chunks.
  """

  @iac 255
  @will 251
  @wont 252
  @do_ 253
  @dont 254
  @sb 250
  @se 240

  @enforce_keys [:max_frame_bytes, :oversize_policy]
  defstruct [
    :max_frame_bytes,
    :oversize_policy,
    :sb_option,
    state: :data,
    buffer: <<>>,
    sb_buffer: <<>>
  ]

  @type policy :: :truncate | :disconnect
  @type event ::
          {:line, binary}
          | {:will | :wont | :do | :dont, byte}
          | {:subnegotiation, byte, binary}
          | {:command, byte}
  @type t :: %__MODULE__{
          max_frame_bytes: pos_integer,
          oversize_policy: policy,
          sb_option: byte | nil,
          state: atom | {:verb, atom},
          buffer: binary,
          sb_buffer: binary
        }

  @spec new(keyword) :: t
  def new(opts) do
    max = Keyword.fetch!(opts, :max_frame_bytes)
    policy = Keyword.fetch!(opts, :oversize_policy)

    unless is_integer(max) and max > 0, do: raise(ArgumentError, "invalid max_frame_bytes")

    unless policy in [:truncate, :disconnect],
      do: raise(ArgumentError, "invalid oversize_policy")

    %__MODULE__{max_frame_bytes: max, oversize_policy: policy}
  end

  @spec feed(t, binary) :: {:ok, [event], t} | {:disconnect, [event], t}
  def feed(%__MODULE__{} = parser, bin) when is_binary(bin) do
    {status, acc, parser} = run(bin, parser, [])
    {status, Enum.reverse(acc), compact(parser)}
  end

  defp run(<<>>, p, acc), do: {:ok, acc, p}

  defp run(bin, %{state: :data} = p, acc) do
    case :binary.match(bin, [<<?\r>>, <<?\n>>, <<@iac>>]) do
      :nomatch ->
        with_append(p, :buffer, bin, acc, fn p -> {:ok, acc, p} end)

      {pos, 1} ->
        <<chunk::binary-size(^pos), byte, rest::binary>> = bin

        with_append(p, :buffer, chunk, acc, fn p ->
          case byte do
            ?\n -> run(rest, %{p | buffer: <<>>}, [{:line, p.buffer} | acc])
            ?\r -> run(rest, %{p | state: :cr}, acc)
            @iac -> run(rest, %{p | state: :iac}, acc)
          end
        end)
    end
  end

  defp run(<<?\n, rest::binary>>, %{state: :cr} = p, acc),
    do: run(rest, %{p | state: :data, buffer: <<>>}, [{:line, p.buffer} | acc])

  defp run(<<0, rest::binary>>, %{state: :cr} = p, acc),
    do: with_append(%{p | state: :data}, :buffer, "\r", acc, &run(rest, &1, acc))

  defp run(bin, %{state: :cr} = p, acc),
    do: with_append(%{p | state: :data}, :buffer, "\r", acc, &run(bin, &1, acc))

  defp run(<<@iac, rest::binary>>, %{state: :iac} = p, acc),
    do: with_append(%{p | state: :data}, :buffer, <<@iac>>, acc, &run(rest, &1, acc))

  defp run(<<@sb, rest::binary>>, %{state: :iac} = p, acc),
    do: run(rest, %{p | state: :sb_option}, acc)

  defp run(<<verb, rest::binary>>, %{state: :iac} = p, acc) when verb in @will..@dont,
    do: run(rest, %{p | state: {:verb, verb_name(verb)}}, acc)

  defp run(<<byte, rest::binary>>, %{state: :iac} = p, acc),
    do: run(rest, %{p | state: :data}, [{:command, byte} | acc])

  defp run(<<option, rest::binary>>, %{state: {:verb, verb}} = p, acc),
    do: run(rest, %{p | state: :data}, [{verb, option} | acc])

  defp run(<<option, rest::binary>>, %{state: :sb_option} = p, acc),
    do: run(rest, %{p | state: :sb, sb_option: option, sb_buffer: <<>>}, acc)

  defp run(bin, %{state: :sb} = p, acc) do
    case :binary.match(bin, <<@iac>>) do
      :nomatch ->
        with_append(p, :sb_buffer, bin, acc, fn p -> {:ok, acc, p} end)

      {pos, 1} ->
        <<chunk::binary-size(^pos), @iac, rest::binary>> = bin
        with_append(p, :sb_buffer, chunk, acc, &run(rest, %{&1 | state: :sb_iac}, acc))
    end
  end

  defp run(<<@iac, rest::binary>>, %{state: :sb_iac} = p, acc),
    do: with_append(%{p | state: :sb}, :sb_buffer, <<@iac>>, acc, &run(rest, &1, acc))

  defp run(<<@se, rest::binary>>, %{state: :sb_iac} = p, acc) do
    event = {:subnegotiation, p.sb_option, p.sb_buffer}
    run(rest, end_sb(p), [event | acc])
  end

  # A stray IAC command inside SB aborts the subnegotiation; the command is
  # then decoded as if it had appeared outside SB.
  defp run(bin, %{state: :sb_iac} = p, acc),
    do: run(bin, %{end_sb(p) | state: :iac}, acc)

  defp end_sb(p), do: %{p | state: :data, sb_option: nil, sb_buffer: <<>>}

  defp with_append(p, _field, <<>>, _acc, next), do: next.(p)

  defp with_append(p, field, bin, acc, next) do
    current = Map.fetch!(p, field)
    room = p.max_frame_bytes - byte_size(current)

    cond do
      byte_size(bin) <= room ->
        next.(Map.put(p, field, current <> bin))

      p.oversize_policy == :truncate ->
        next.(Map.put(p, field, current <> binary_part(bin, 0, room)))

      true ->
        {:disconnect, acc, p}
    end
  end

  defp compact(p), do: %{p | buffer: own(p.buffer), sb_buffer: own(p.sb_buffer)}

  defp own(bin) do
    if :binary.referenced_byte_size(bin) > byte_size(bin), do: :binary.copy(bin), else: bin
  end

  defp verb_name(@will), do: :will
  defp verb_name(@wont), do: :wont
  defp verb_name(@do_), do: :do
  defp verb_name(@dont), do: :dont
end
