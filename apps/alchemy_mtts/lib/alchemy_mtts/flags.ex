defmodule AlchemyMtts.Flags do
  @moduledoc """
  Decodes an MTTS capability bitvector into named flags.

  The bits are the fixed table from the
  [MTTS specification](https://tintin.mudhalla.net/protocols/mtts/):

  | Bit | Flag |
  |----:|:-----|
  | 1 | `:ansi` |
  | 2 | `:vt100` |
  | 4 | `:utf8` |
  | 8 | `:colors_256` |
  | 16 | `:mouse_tracking` |
  | 32 | `:osc_color_palette` |
  | 64 | `:screen_reader` |
  | 128 | `:proxy` |
  | 256 | `:truecolor` |
  | 512 | `:mnes` |
  | 1024 | `:mslp` |
  | 2048 | `:ssl` |

  `decode/1` always returns all twelve names. A set bit is `true` and an
  unset bit is `false`. Bits outside this table do not appear in the map.

  `parse/1` accepts only the bytes `"MTTS "` followed by one or more ASCII
  digits and nothing else. Any other term, including a non-binary, is
  `:error`. It does not raise.
  """

  @table [
    {1, :ansi},
    {2, :vt100},
    {4, :utf8},
    {8, :colors_256},
    {16, :mouse_tracking},
    {32, :osc_color_palette},
    {64, :screen_reader},
    {128, :proxy},
    {256, :truecolor},
    {512, :mnes},
    {1024, :mslp},
    {2048, :ssl}
  ]

  @spec decode(non_neg_integer()) :: %{atom() => boolean()}
  def decode(bitvector) when is_integer(bitvector) and bitvector >= 0 do
    Map.new(@table, fn {bit, name} -> {name, Bitwise.band(bitvector, bit) != 0} end)
  end

  @spec parse(term()) ::
          {:ok, %{bitvector: non_neg_integer(), flags: %{atom() => boolean()}}} | :error
  def parse(<<"MTTS ", digits::binary>>) do
    if digits?(digits) do
      bitvector = String.to_integer(digits)
      {:ok, %{bitvector: bitvector, flags: decode(bitvector)}}
    else
      :error
    end
  end

  def parse(_term), do: :error

  defp digits?(<<digit, rest::binary>>) when digit in ?0..?9, do: rest == "" or digits?(rest)
  defp digits?(_other), do: false
end
