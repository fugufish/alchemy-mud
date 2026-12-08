defmodule AlchemyWeb.SupervisorTest do
  # S9: AlchemyWeb.Supervisor.init/1 returns Phoenix.PubSub's child spec
  # before the Bandit-backed endpoint's, in that order, under :rest_for_one.
  use ExUnit.Case, async: true

  @supervisor Module.concat(["AlchemyWeb", "Supervisor"])
  @endpoint Module.concat(["AlchemyWeb", "Endpoint"])

  test "init/1 orders Phoenix.PubSub before the endpoint under :rest_for_one" do
    assert Code.ensure_loaded?(@supervisor), "expected #{inspect(@supervisor)} to be loaded"
    assert function_exported?(@supervisor, :init, 1)

    assert {:ok, {flags, [pubsub_spec, endpoint_spec]}} = apply(@supervisor, :init, [[]])

    assert flags.strategy == :rest_for_one

    assert pubsub_spec.id == Phoenix.PubSub
    assert spec_module(pubsub_spec) == Phoenix.PubSub.Supervisor

    assert spec_module(endpoint_spec) == @endpoint
  end

  defp spec_module(%{start: {module, _fun, _args}}), do: module
  defp spec_module(%{id: id}), do: id
end
