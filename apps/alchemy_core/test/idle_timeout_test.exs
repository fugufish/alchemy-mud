defmodule AlchemyCore.IdleTimeoutTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S11 idle connection closes on deadline", do: Pipeline.s11(:tcp)
end
