defmodule AlchemyCore.EntityIdTest do
  # S3: app-generated monotonic UUIDv7, resolved at runtime so a missing module fails an assertion.
  use ExUnit.Case, async: true

  @uuid_v7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  test "S3 back-to-back ids are ordered UUIDv7 values" do
    id = assert_loaded!(Module.concat(["AlchemyCore", "Entity", "Id"]))
    assert function_exported?(id, :generate, 0)

    id1 = id.generate()
    id2 = id.generate()

    assert id2 > id1
    assert_uuid_v7(id1)
    assert_uuid_v7(id2)

    burst = Enum.map(1..64, fn _ -> id.generate() end)

    Enum.reduce(tl(burst), hd(burst), fn next, previous ->
      assert next > previous
      next
    end)
  end

  defp assert_uuid_v7(value) do
    assert value =~ @uuid_v7
    assert <<_::48, 7::4, _::12, 2::2, _::62>> = Ecto.UUID.dump!(value)
  end

  defp assert_loaded!(module) do
    assert Code.ensure_loaded?(module),
           "expected #{inspect(module)} to be compiled and loadable"

    module
  end
end
