defmodule AlchemyMtts.FlagDecodeTest do
  use ExUnit.Case, async: true
  @flags Module.concat([AlchemyMtts, Flags])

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
  @keys @table |> Enum.map(&elem(&1, 1)) |> Enum.sort()

  setup do
    AlchemyMtts.Wire.assert_loaded!(@flags)
    :ok
  end

  defp decode(n), do: apply(@flags, :decode, [n])
  defp parse(term), do: apply(@flags, :parse, [term])
  defp set_keys(flags), do: for({key, true} <- flags, do: key)

  test "S7 each table bit decodes to exactly its own flag" do
    for {bit, key} <- @table do
      flags = decode(bit)
      assert flags |> Map.keys() |> Enum.sort() == @keys
      assert set_keys(flags) == [key], "bit #{bit}"
    end
  end

  test "S7 zero, all bits, and out-of-table bits" do
    assert decode(0) == Map.new(@keys, &{&1, false})
    assert decode(4095) == Map.new(@keys, &{&1, true})
    assert decode(4097) == decode(1)

    for n <- [0, 4095, 4096, 4097] do
      assert map_size(decode(n)) == 12
    end
  end

  test "S7 parse keeps the raw bitvector" do
    assert parse("MTTS 4097") == {:ok, %{bitvector: 4097, flags: decode(1)}}
    assert parse("MTTS 13") == {:ok, %{bitvector: 13, flags: decode(13)}}
  end

  test "S7 parse rejects malformed input without raising" do
    for bad <- ["MTTS", "MTTS ", "MTTS x1", "MTTS -1", "MTTS 1 ", "mtts 1", nil, <<255, 0>>] do
      assert parse(bad) == :error, "parse(#{inspect(bad)})"
    end
  end
end
