defmodule AlchemyCore.PluginLoaderWebPluginTest do
  # S4: the real :alchemy_web application loads with no supervised children.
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

  test "loads alchemy_web and starts no plugin supervisor child" do
    assert {:ok, snapshot} = AlchemyCore.PluginLoader.load([:alchemy_web])
    assert snapshot.ids == [:alchemy_web]
    assert snapshot.registrations == []
    assert snapshot.children == [%{id: :alchemy_web, specs: []}]

    prove_supervisor_empty()
  end

  defp prove_supervisor_empty do
    paths = :code.get_path()
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

    try do
      :ok = :peer.call(peer, Application, :load, [:alchemy_core])

      env =
        [:alchemy_core, :alchemy_runtime, :logger, :ecto, :ecto_sql, :postgrex, :db_connection]
        |> Enum.map(fn app -> {app, Application.get_all_env(app)} end)

      :ok = :peer.call(peer, Application, :put_all_env, [env])

      :ok =
        :peer.call(peer, Application, :put_env, [
          :alchemy_runtime,
          :plugins,
          [:alchemy_web]
        ])

      :ok = :peer.call(peer, Logger, :configure, [[level: :warning]])

      result = :peer.call(peer, Application, :ensure_all_started, [:alchemy_core], 30_000)
      assert {:ok, _} = result

      children = :peer.call(peer, Supervisor, :which_children, [AlchemyCore.PluginSupervisor])
      assert children == []
    after
      :peer.stop(peer)
    end
  end
end
