defmodule AlchemyWeb.RouterRoutesTest do
  use ExUnit.Case, async: true

  test "the only public route remains GET /health" do
    assert Enum.map(AlchemyWeb.Router.__routes__(), &{&1.verb, &1.path}) ==
             [{:get, "/health"}]
  end
end
