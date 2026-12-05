defmodule AlchemyCore.FrameSizeLimitTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S7 truncate bounds memory and keeps connection open", do: Pipeline.s7(:tcp)
  test "S8 disconnect bounds memory and closes before terminator", do: Pipeline.s8(:tcp)
end
