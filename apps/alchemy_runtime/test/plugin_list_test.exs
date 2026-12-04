defmodule AlchemyRuntime.PluginListTest do
  # S3: with no game or protocol plugins configured, runtime starts
  # infrastructure only and creates no implicit plugin workers.
  use ExUnit.Case, async: true

  # Resolved at runtime so a missing function is an assertion failure rather
  # than a compile warning.
  defp runtime, do: Module.concat(["AlchemyRuntime"])

  test "empty plugin list starts infrastructure only" do
    assert Application.fetch_env(:alchemy_runtime, :plugins) == {:ok, []},
           "expected config :alchemy_runtime, :plugins, [] to be committed"

    runtime = runtime()
    assert Code.ensure_loaded?(runtime)
    assert function_exported?(runtime, :plugins, 0)
    assert runtime.plugins() == []

    assert is_pid(Process.whereis(AlchemyRuntime.Supervisor))
    assert Supervisor.which_children(AlchemyRuntime.Supervisor) == []

    assert is_pid(Process.whereis(AlchemyCore.PluginSupervisor)),
           "expected AlchemyCore.PluginSupervisor to be running"

    assert Supervisor.which_children(AlchemyCore.PluginSupervisor) == []
  end
end
