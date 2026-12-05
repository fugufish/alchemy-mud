defmodule AlchemyCore.TelnetFragmentationTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S4 split IAC DO is reassembled", do: Pipeline.s4(:tcp)
  test "S5 split CRLF emits exactly one line", do: Pipeline.s5(:tcp)
  test "S6 escaped IAC is literal data", do: Pipeline.s6(:tcp)
end
