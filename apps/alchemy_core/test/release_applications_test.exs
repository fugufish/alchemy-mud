defmodule AlchemyCore.ReleaseApplicationsTest do
  # S6: the alchemy release loads alchemy_web and keeps core and runtime permanent.
  # T57 S1: the alchemy release ships alchemy_telnet and enables it by default.
  use ExUnit.Case, async: false

  @moduletag timeout: 300_000

  # Must match version: in the umbrella root mix.exs.
  @root_version "0.1.0"

  @root Path.expand("../../..", __DIR__)

  @release_dir Path.join([@root, "_build/prod/rel/alchemy/releases", @root_version])

  setup_all do
    {output, status} =
      System.cmd("mix", ["release", "alchemy", "--overwrite"],
        cd: @root,
        env: [{"MIX_ENV", "prod"}],
        stderr_to_stdout: true
      )

    assert status == 0, "mix release failed:\n#{output}"

    rel = Path.join(@release_dir, "alchemy.rel")
    assert {:ok, [{:release, _name, _erts, apps}]} = :file.consult(String.to_charlist(rel))

    %{modes: Map.new(apps, &application_mode/1)}
  end

  test "alchemy release loads alchemy_web and keeps core and runtime permanent", %{modes: modes} do
    assert modes[:alchemy_web] == :load,
           "expected :alchemy_web to appear with :load, got #{inspect(modes[:alchemy_web])}"

    assert modes[:alchemy_core] == :permanent
    assert modes[:alchemy_runtime] == :permanent
  end

  test "alchemy release includes alchemy_telnet and keeps core/runtime permanent", %{
    modes: modes
  } do
    assert modes[:alchemy_telnet] == :load,
           "expected :alchemy_telnet to appear with :load, got #{inspect(modes[:alchemy_telnet])}"

    assert modes[:alchemy_core] == :permanent
    assert modes[:alchemy_runtime] == :permanent

    sys_config = Path.join(@release_dir, "sys.config")
    assert {:ok, [config]} = :file.consult(String.to_charlist(sys_config))

    runtime = Keyword.fetch!(config, :alchemy_runtime)
    assert Keyword.fetch!(runtime, :plugins) == [:alchemy_telnet]

    connection =
      config
      |> Keyword.fetch!(:alchemy_core)
      |> Keyword.fetch!(AlchemyCore.TcpListener)
      |> Keyword.fetch!(:connection)

    assert Keyword.fetch!(connection, :protocol_handlers) == [:telnet_baseline]

    offers =
      for spec <- Keyword.fetch!(connection, :handlers),
          {AlchemyTelnet.Handler, opts} <- [handler_opts(spec)],
          do: opts[:offer]

    assert offers == [[{:will, 3}, {:will, 0}]],
           "expected one AlchemyTelnet.Handler with the SGA/BINARY offer, got: " <>
             inspect(Keyword.fetch!(connection, :handlers))
  end

  defp handler_opts(%{module: module} = spec), do: {module, Map.delete(spec, :module)}
  defp handler_opts({module, opts}), do: {module, Map.new(opts)}
  defp handler_opts(module) when is_atom(module), do: {module, %{}}

  defp application_mode({app, _vsn, mode}), do: {app, mode}
  defp application_mode({app, _vsn, mode, _included}), do: {app, mode}
end
