defmodule AlchemyOpenLegend.ContentAdapterTest do
  use ExUnit.Case, async: false

  @fx "AlchemyOpenLegend.ContentAdapterTest.Fx"
  @timeout 30_000

  test "translates neutral spell, item, and NPC capabilities into an intent resolve accepts without naming a module" do
    with_peer(fn peer, registration ->
      for kind <- [:spell, :item, :npc] do
        content = %{
          id: :"#{kind}_sample",
          kind: kind,
          content_version: 7,
          ruleset_id: :open_legend,
          ruleset_refs: %{attribute: :might},
          capabilities: [
            %{
              action: %{id: :cast, version: 1},
              effects: [%{id: :harm, version: 1}],
              tags: [kind, :arcane],
              target: %{kind: :entity, count: if(kind == :npc, do: 2, else: 1)}
            }
          ]
        }

        capability = hd(content.capabilities)
        refute inspect(content) =~ "AlchemyOpenLegend"

        assert {:ok, adapted, intent} =
                 call(peer, AlchemyOpenLegend.Content.Adapter, :adapt, [
                   content,
                   capability,
                   registration
                 ])

        assert adapted.id == content.id
        assert intent.action == capability.action
        assert intent.effects == capability.effects
        assert intent.tags == capability.tags
        assert intent.target == capability.target
        refute inspect({adapted, intent}) =~ "AlchemyOpenLegend"

        assert {:ok, %{outcome: :ok}} =
                 call(peer, AlchemyCore.Ruleset, :resolve, [
                   intent,
                   %{entities: %{}},
                   %{seed: 1, rolls: [4]}
                 ])
      end

      assert [%{id: :cast, version: 1}] =
               call(peer, AlchemyOpenLegend.Kinds, :action_kinds, [])

      assert [%{id: :harm, version: 1}] =
               call(peer, AlchemyOpenLegend.Kinds, :effect_kinds, [])
    end)
  end

  test "includes an optional actor in the intent" do
    with_peer(fn peer, registration ->
      content = sample_content()
      capability = hd(content.capabilities)

      for module <- [AlchemyOpenLegend.Content.Adapter, AlchemyOpenLegend.Content] do
        assert {:ok, ^content, intent} =
                 call(peer, module, :adapt, [content, capability, registration, [actor: :hero]])

        assert intent.actor == :hero
        assert intent.tags == capability.tags
      end
    end)
  end

  test "reports no active ruleset for a nil registration" do
    content = sample_content()

    for module <- [AlchemyOpenLegend.Content.Adapter, AlchemyOpenLegend.Content] do
      assert {:error, %AlchemyOpenLegend.Content.Error{} = error} =
               apply(module, :adapt, [content, hd(content.capabilities), nil])

      assert error.reason == :no_active_ruleset
      assert error.id == content.id
      assert Exception.message(error) =~ "no active ruleset"
    end
  end

  test "includes the rejected capability in an unknown capability error" do
    with_peer(fn peer, registration ->
      content = sample_content()
      rejected = %{action: %{id: :other, version: 1}}

      assert {:error, %AlchemyOpenLegend.Content.Error{} = error} =
               call(peer, AlchemyOpenLegend.Content.Adapter, :adapt, [
                 content,
                 rejected,
                 registration
               ])

      assert error.reason == :unknown_capability
      assert error.capability == rejected
    end)
  end

  defp sample_content do
    %{
      id: :sample_spell,
      kind: :spell,
      content_version: 7,
      ruleset_id: :open_legend,
      capabilities: [
        %{
          action: %{id: :cast, version: 1},
          effects: [%{id: :harm, version: 1}],
          tags: [:arcane],
          target: %{kind: :entity, count: 1}
        }
      ]
    }
  end

  defp call(peer, module, function, args), do: :peer.call(peer, module, function, args, @timeout)

  defp with_peer(callback) do
    core_ebin = Application.app_dir(:alchemy_core, "ebin") |> String.to_charlist()
    adapter_ebin = Application.app_dir(:alchemy_open_legend, "ebin") |> String.to_charlist()
    paths = Enum.uniq([core_ebin, adapter_ebin | :code.get_path()])
    {:ok, peer, _} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

    try do
      assert {:ok, _} = call(peer, Application, :ensure_all_started, [:elixir])
      assert :ok = call(peer, Application, :load, [:alchemy_core])

      env =
        [:alchemy_core, :alchemy_runtime, :logger, :ecto, :ecto_sql, :postgrex, :db_connection]
        |> Enum.map(&{&1, Application.get_all_env(&1)})

      assert :ok = call(peer, Application, :put_all_env, [env])
      assert :ok = call(peer, Logger, :configure, [[level: :error]])

      rules = Module.concat([@fx, "Rules"])
      manifest = Module.concat([@fx, "Manifest"])
      compile(peer, ruleset_source(rules))
      compile(peer, manifest_source(manifest, rules))
      app = :alchemy_adapter_fixture

      spec =
        {:application, app,
         [
           vsn: ~c"0.1.0",
           modules: [rules, manifest],
           applications: [:kernel, :stdlib],
           env: [plugin_manifest: manifest]
         ]}

      assert :ok = call(peer, :application, :load, [spec])
      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :plugins, [app]])
      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :ruleset, :open_legend])

      assert :ok =
               call(peer, Application, :put_env, [:alchemy_runtime, :game_features_enabled, true])

      assert {:ok, _} = call(peer, AlchemyCore.PluginLoader, :load, [[app]])
      assert {:ok, _} = call(peer, Application, :ensure_all_started, [:alchemy_core])
      assert {:ok, registration} = call(peer, AlchemyCore.PluginRegistry, :active, [:ruleset])
      callback.(peer, registration)
    after
      :peer.stop(peer)
    end
  end

  defp compile(peer, source), do: assert([_ | _] = call(peer, Code, :compile_string, [source]))

  defp ruleset_source(module) do
    """
    defmodule #{inspect(module)} do
      def id, do: :open_legend
      def version, do: 3
      def content_version, do: 7
      def creation_steps, do: []
      def validate_character(_), do: :ok
      def initial_components(_), do: {:ok, %{}}
      def derive(_), do: {:ok, %{}}
      def action_kinds, do: [%{id: :cast, version: 1}]
      def effect_kinds, do: [%{id: :harm, version: 1}]
      def resolve(_, _, _), do: {:ok, %{outcome: :ok, change_requests: [], events: []}}
    end
    """
  end

  defp manifest_source(manifest, rules) do
    """
    defmodule #{inspect(manifest)} do
      def manifest do
        version = Alchemy.Plugin.contract_version()
        struct!(Alchemy.Plugin.Manifest,
          id: :adapter_fixture, version: "1.0.0", requires: [],
          contract_version: version,
          registrations: [struct!(Alchemy.Plugin.Registration,
            type: :rulesets, key: :open_legend, owner: :adapter_fixture,
            module: #{inspect(rules)}, contract_version: version, metadata: %{})],
          children: [])
      end
    end
    """
  end
end
