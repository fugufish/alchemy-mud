defmodule AlchemyCore.PluginLoaderWebPluginTest do
  # S9 (T54 contract): the real :alchemy_web application loads with exactly
  # one normalized child spec, for AlchemyWeb.Supervisor. Supersedes T52's
  # "starts no plugin child" contract; actual process boot is exercised by
  # AlchemyCore.TestPluginStartup.with_web_peer/2, not here.
  use ExUnit.Case, async: false

  @root Path.expand("../../..", __DIR__)
  @web Path.join(@root, "apps/alchemy_web")
  @ebin Path.join(@root, "_build/test/lib/alchemy_web/ebin")

  setup_all do
    {output, status} =
      System.cmd("mix", ["compile", "--no-deps-check"],
        cd: @web,
        env: [{"MIX_ENV", "test"}],
        stderr_to_stdout: true
      )

    assert status == 0, "mix compile of alchemy_web failed:\n#{output}"
    assert File.dir?(@ebin), "expected #{@ebin} to exist before adding it to the code path"

    ebin = String.to_charlist(@ebin)
    already_present? = ebin in :code.get_path()

    unless already_present? do
      Code.prepend_path(@ebin)
    end

    on_exit(fn ->
      unless already_present?, do: Code.delete_path(@ebin)
    end)

    :ok
  end

  setup do
    plugins = Application.get_env(:alchemy_runtime, :plugins)

    on_exit(fn ->
      assert Application.get_env(:alchemy_runtime, :plugins) == plugins
    end)

    :ok
  end

  test "loads alchemy_web with one normalized child spec for AlchemyWeb.Supervisor" do
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_web])
    assert snapshot.ids == [:alchemy_web]
    assert snapshot.registrations == []
    assert [%{id: :alchemy_web, specs: [spec]}] = snapshot.children

    web_supervisor = Module.concat(["AlchemyWeb", "Supervisor"])
    assert spec_module(spec) == web_supervisor
  end

  defp spec_module(%{start: {module, _fun, _args}}), do: module
  defp spec_module(%{id: id}), do: id
end
