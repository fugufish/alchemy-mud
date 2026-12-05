defmodule AlchemyCore.TransportAdapterSwapTest do
  use ExUnit.Case, async: false
  alias AlchemyCore.TestPipeline, as: Pipeline

  test "S13 S3 decode and encode through memory transport", do: Pipeline.s3(:test_transport)
  test "S13 S4 IAC fragmentation through memory transport", do: Pipeline.s4(:test_transport)
  test "S13 S5 CRLF fragmentation through memory transport", do: Pipeline.s5(:test_transport)
  test "S13 S6 escaped IAC through memory transport", do: Pipeline.s6(:test_transport)
  test "S13 S7 truncate through memory transport", do: Pipeline.s7(:test_transport)
  test "S13 S8 disconnect through memory transport", do: Pipeline.s8(:test_transport)
  test "S13 S11 idle timeout through memory transport", do: Pipeline.s11(:test_transport)
end
