defmodule AlchemyMlsp.SupportTest do
  use ExUnit.Case, async: true
  @mlsp Module.concat(["AlchemyMlsp"])

  @flags_1037 %{
    ansi: true,
    vt100: false,
    utf8: true,
    colors_256: true,
    mouse_tracking: false,
    osc_color_palette: false,
    screen_reader: false,
    proxy: false,
    truecolor: false,
    mnes: false,
    mslp: true,
    ssl: false
  }
  @flags_13 %{@flags_1037 | mslp: false}
  @result %{
    client_name: "Mudlet",
    terminal_type: "xterm",
    bitvector: 1037,
    raw: ["Mudlet", "xterm", "MTTS 1037"],
    flags: @flags_1037
  }

  test "S5 only literal MTTS frames or results with boolean mslp true are supported" do
    assert apply(@mlsp, :supported?, [{:mtts, @result}]) == true
    assert apply(@mlsp, :supported?, [@result]) == true

    unsupported = [
      {:mtts, %{@result | bitvector: 13, flags: @flags_13, raw: ["Mudlet", "xterm", "MTTS 13"]}},
      {:mtts, %{@result | bitvector: nil, flags: %{}}},
      nil,
      {:gmcp, @result},
      {:mtts, @result, :extra},
      {:mtts, {:mtts, @result}},
      %{},
      %{mslp: true},
      %{flags: nil},
      %{flags: [mslp: true]},
      %{flags: %{mslp: 1}},
      "MTTS 1024"
    ]

    for term <- unsupported do
      assert apply(@mlsp, :supported?, [term]) == false, inspect(term)
    end
  end
end
