defmodule AlchemyCore.Telnet.Encoder do
  @moduledoc """
  Pure base Telnet (NVT) encoder. Bare carriage returns are sent as `CR NUL`.
  """

  @iac 255
  @sb 250
  @se 240

  @doc """
  NVT-encodes text: every `0xFF` byte is doubled to `IAC IAC`, a bare `CR` is
  sent as `CR NUL`, and a bare `LF` is sent as `CR LF`. An existing `CR LF`
  is kept as one `CR LF`.
  """
  @spec escape(iodata) :: binary
  def escape(iodata) do
    iodata
    |> IO.iodata_to_binary()
    |> escape_bytes(escape_pattern(), [])
  end

  defp escape_bytes(bin, pattern, acc) do
    case :binary.match(bin, pattern) do
      :nomatch when acc == [] ->
        bin

      :nomatch ->
        [bin | acc] |> Enum.reverse() |> IO.iodata_to_binary()

      {index, 1} ->
        <<run::binary-size(^index), byte, rest::binary>> = bin

        case {byte, rest} do
          {?\r, <<?\n, tail::binary>>} -> escape_bytes(tail, pattern, ["\r\n", run | acc])
          {?\r, _} -> escape_bytes(rest, pattern, ["\r\0", run | acc])
          {?\n, _} -> escape_bytes(rest, pattern, ["\r\n", run | acc])
          {@iac, _} -> escape_bytes(rest, pattern, [<<@iac, @iac>>, run | acc])
        end
    end
  end

  defp escape_pattern do
    key = {__MODULE__, :escape_pattern}

    case :persistent_term.get(key, nil) do
      nil ->
        pattern = :binary.compile_pattern(["\r", "\n", <<@iac>>])
        :persistent_term.put(key, pattern)
        pattern

      pattern ->
        pattern
    end
  end

  @doc """
  Builds a Telnet command: `command(:will | :wont | :do | :dont, option)`, or
  `command(:subnegotiation, {option, payload})` with `0xFF` in the payload
  doubled.
  """
  @spec command(:will | :wont | :do | :dont, byte) :: binary
  @spec command(:subnegotiation, {byte, iodata}) :: iodata
  def command(:will, option), do: <<@iac, 251, option>>
  def command(:wont, option), do: <<@iac, 252, option>>
  def command(:do, option), do: <<@iac, 253, option>>
  def command(:dont, option), do: <<@iac, 254, option>>

  def command(:subnegotiation, {option, payload}),
    do: [<<@iac, @sb, option>>, escape_iac(payload), <<@iac, @se>>]

  defp escape_iac(iodata),
    do: iodata |> IO.iodata_to_binary() |> :binary.replace(<<@iac>>, <<@iac, @iac>>, [:global])
end
