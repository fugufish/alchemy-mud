defmodule AlchemyCore.RulesetSelectionRequiresTest do
  use ExUnit.Case, async: false

  @fx "AlchemyCore.RulesetSelectionRequiresTest.Fx"
  @timeout 30_000

  test "does not select a requires-only installed plugin as the active ruleset" do
    for {a_key, b_key, expected} <- [
          {:open_legend, :other_rules, :duplicate_rulesets},
          {nil, nil, :missing_ruleset},
          {nil, :other_rules, :selected}
        ] do
      with_peer(a_key, b_key, fn peer, result ->
        case expected do
          :selected ->
            assert {:ok, _} = result
            assert {:ok, active} = call(peer, AlchemyCore.PluginRegistry, :active, [:ruleset])
            assert active.key == :other_rules
            assert active.owner == :requires_b

          reason ->
            assert {:error,
                    {:alchemy_core,
                     {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, cause}},
                      _}}} =
                     result

            error =
              case cause do
                {:shutdown, exception} -> exception
                exception -> exception
              end

            assert error.reason == reason
            assert call(peer, Process, :whereis, [AlchemyCore.TcpListener]) == nil

            if reason == :duplicate_rulesets do
              message = Exception.message(error)

              for name <- ["requires_a", "requires_b", "open_legend", "other_rules"] do
                assert message =~ name
              end
            else
              assert Exception.message(error) =~ "other_rules"
            end
        end
      end)
    end
  end

  defp call(peer, module, function, args), do: :peer.call(peer, module, function, args, @timeout)

  defp with_peer(a_key, b_key, callback) do
    {:ok, peer, _} =
      :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | :code.get_path()]})

    try do
      assert {:ok, _} = call(peer, Application, :ensure_all_started, [:elixir])
      assert :ok = call(peer, Application, :load, [:alchemy_core])

      env =
        [:alchemy_core, :alchemy_runtime, :logger, :ecto, :ecto_sql, :postgrex, :db_connection]
        |> Enum.map(&{&1, Application.get_all_env(&1)})

      assert :ok = call(peer, Application, :put_all_env, [env])
      assert :ok = call(peer, Logger, :configure, [[level: :error]])

      a_module = Module.concat([@fx, "ARules"])
      b_module = Module.concat([@fx, "BRules"])
      compile(peer, ruleset_source(a_module, :open_legend))
      compile(peer, ruleset_source(b_module, :other_rules))

      a_app = install(peer, :requires_a, a_key, a_module, [:requires_b])
      b_app = install(peer, :requires_b, b_key, b_module, [])
      apps = [a_app, b_app]

      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :plugins, apps])
      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :ruleset, :other_rules])

      assert :ok =
               call(peer, Application, :put_env, [:alchemy_runtime, :game_features_enabled, true])

      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :content, []])
      assert {:ok, _} = call(peer, AlchemyCore.PluginLoader, :load, [apps])
      callback.(peer, call(peer, Application, :ensure_all_started, [:alchemy_core]))
    after
      :peer.stop(peer)
    end
  end

  defp install(peer, id, key, ruleset_module, requires) do
    manifest = Module.concat([@fx, "Manifest", Macro.camelize(Atom.to_string(id))])

    source = """
    defmodule #{inspect(manifest)} do
      def manifest do
        version = Alchemy.Plugin.contract_version()
        registrations =
          if #{inspect(key)} == nil do
            []
          else
            [struct!(Alchemy.Plugin.Registration,
              type: :rulesets, key: #{inspect(key)}, owner: #{inspect(id)},
              module: #{inspect(ruleset_module)}, contract_version: version, metadata: %{})]
          end

        struct!(Alchemy.Plugin.Manifest,
          id: #{inspect(id)}, version: "1.0.0", requires: #{inspect(requires)},
          contract_version: version, registrations: registrations, children: [])
      end
    end
    """

    compile(peer, source)
    app = :"alchemy_#{id}_fx"

    spec =
      {:application, app,
       [
         vsn: ~c"0.1.0",
         modules: [manifest, ruleset_module],
         applications: [:kernel, :stdlib],
         env: [plugin_manifest: manifest]
       ]}

    assert :ok = call(peer, :application, :load, [spec])
    app
  end

  defp compile(peer, source), do: assert([_ | _] = call(peer, Code, :compile_string, [source]))

  defp ruleset_source(module, id) do
    """
    defmodule #{inspect(module)} do
      def id, do: #{inspect(id)}
      def version, do: 1
      def content_version, do: 1
      def creation_steps, do: []
      def validate_character(_), do: :ok
      def initial_components(_), do: {:ok, %{}}
      def derive(_), do: {:ok, %{}}
      def action_kinds, do: [%{id: :act, version: 1}]
      def effect_kinds, do: [%{id: :effect, version: 1}]
      def resolve(_, _, _), do: {:ok, %{outcome: :ok, change_requests: [], events: []}}
    end
    """
  end
end
