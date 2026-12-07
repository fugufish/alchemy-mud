defmodule AlchemyCore.ReleaseApplicationsTest do
  # S6: the alchemy release loads alchemy_web and keeps core and runtime permanent.
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  # Must match version: in the umbrella root mix.exs.
  @root_version "0.1.0"

  @root Path.expand("../../..", __DIR__)

  test "alchemy release loads alchemy_web and keeps core and runtime permanent" do
    {output, status} =
      System.cmd("mix", ["release", "alchemy", "--overwrite"],
        cd: @root,
        env: [{"MIX_ENV", "prod"}],
        stderr_to_stdout: true
      )

    assert status == 0, "mix release failed:\n#{output}"

    rel =
      Path.join([
        @root,
        "_build/prod/rel/alchemy/releases",
        @root_version,
        "alchemy.rel"
      ])

    assert {:ok, [{:release, _name, _erts, apps}]} = :file.consult(String.to_charlist(rel))

    modes = Map.new(apps, &application_mode/1)

    assert modes[:alchemy_web] == :load,
           "expected :alchemy_web to appear with :load, got #{inspect(modes[:alchemy_web])}"

    assert modes[:alchemy_core] == :permanent
    assert modes[:alchemy_runtime] == :permanent
  end

  defp application_mode({app, _vsn, mode}), do: {app, mode}
  defp application_mode({app, _vsn, mode, _included}), do: {app, mode}
end
