defmodule AlchemyCharset.RequestTest do
  use ExUnit.Case, async: true

  alias AlchemyCharset.Wire
  alias AlchemyCore.TestPipeline

  @handler Module.concat([AlchemyCharset, Handler])

  test "S3 REQUEST lists UTF-8 then US-ASCII once our side is yes" do
    wire = open()
    assert :ok = TestPipeline.send_bytes(wire, Wire.do42())
    assert {:ok, bytes} = TestPipeline.recv(wire)
    assert bytes == Wire.request()

    assert <<255, 250, 42, command, sep, rest::binary>> = bytes
    assert command == 1
    assert sep == 32
    se_at = byte_size(rest) - 2
    assert binary_part(rest, se_at, 2) == <<255, 240>>
    assert String.split(binary_part(rest, 0, se_at), <<sep>>, trim: true) == ["UTF-8", "US-ASCII"]

    assert :ok = TestPipeline.send_bytes(wire, Wire.will42())
    Wire.assert_silent(wire)
  end

  defp open do
    wire =
      TestPipeline.open(:test_transport,
        handlers: [{@handler, notify: self()}],
        session: {AlchemyCore.TestSession, notify: self()}
      )

    Wire.drain_offer(wire)
  end
end
