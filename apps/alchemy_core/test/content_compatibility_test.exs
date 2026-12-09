defmodule AlchemyCore.ContentCompatibilityTest do
  use ExUnit.Case, async: false

  defmodule PureRules do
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

  @fx "AlchemyCore.ContentCompatibilityTest.Fx"
  @timeout 30_000
  @content_tag :__content__

  test "accepts open_legend-declared content when open_legend is the active ruleset" do
    with_peer([content: [record(:spell)]], fn peer, result ->
      assert {:ok, _} = result

      assert {:ok, %{key: :open_legend}} =
               call(peer, AlchemyCore.PluginRegistry, :active, [:ruleset])

      assert {:ok, %{id: :spell}} = call(peer, AlchemyCore.ContentRegistry, :fetch, [:spell])
      assert call(peer, AlchemyCore.PluginRegistry, :all, [@content_tag]) == []
      assert call(peer, AlchemyCore.PluginRegistry, :fetch, [@content_tag, :spell]) == :error
    end)
  end

  test "rejects open_legend-declared content under a different active ruleset and names the content id and active key" do
    with_peer([key: :other_rules, content: [record(:ol_spell)]], fn peer, result ->
      assert_error(peer, result, :ruleset_mismatch, :ol_spell,
        configured_key: :other_rules,
        declared: :open_legend
      )
    end)
  end

  test "rejects content citing ruleset-specific ids with no compatibility declaration" do
    bad = record(:unbound_spell) |> Map.delete(:ruleset_id)

    with_peer([content: [bad]], fn peer, result ->
      assert_error(peer, result, :missing_compatibility, :unbound_spell)
    end)
  end

  test "rejects unknown action or effect ids and content version mismatches without marking content active" do
    for {bad, reason} <- [
          {record(:bad_action, action: :absent), :unknown_action},
          {record(:bad_effect, effect: :absent), :unknown_effect},
          {record(:old_spell, content_version: 8), :content_version_mismatch}
        ] do
      with_peer([content: [record(:valid_first), bad]], fn peer, result ->
        assert_error(peer, result, reason, bad.id, absent_id: :valid_first)
      end)
    end
  end

  test "pure validation distinguishes unknown identifiers from content version mismatches" do
    cases = [
      {record(:bad_action, action: :absent), :unknown_action},
      {record(:bad_effect, effect: :absent), :unknown_effect},
      {record(:old_spell, content_version: 8), :content_version_mismatch}
    ]

    registration = %{registration(:open_legend) | module: PureRules}

    for {bad, reason} <- cases do
      assert {:error, error} =
               apply(AlchemyCore.ContentCompatibility, :validate, [
                 [record(:valid_first), bad],
                 registration,
                 :open_legend
               ])

      assert error.reason == reason
    end
  end

  test "rejects content whose ruleset_id names no loaded ruleset" do
    with_peer([content: [record(:orphan, ruleset_id: :never_loaded)]], fn peer, result ->
      assert_error(peer, result, :ruleset_mismatch, :orphan, declared: :never_loaded)
    end)
  end

  test "rejects supplied content when game features are disabled but preserves empty disabled boot" do
    with_peer([enabled: false, content: []], fn peer, result ->
      assert {:ok, _} = result
      assert call(peer, AlchemyCore.PluginRegistry, :active, [:ruleset]) == :error
    end)

    with_peer([enabled: false, content: [record(:disabled_spell)]], fn peer, result ->
      assert_error(peer, result, :no_active_ruleset, :disabled_spell)
    end)
  end

  test "rejects a malformed record with its id and configured key" do
    bad = record(:bad_shape) |> Map.put(:capabilities, :not_a_list)
    registration = %{registration(:open_legend) | module: PureRules}

    assert {:error, error} =
             apply(AlchemyCore.ContentCompatibility, :validate, [
               [bad],
               registration,
               :open_legend
             ])

    assert error.reason == :invalid_record
    assert Exception.message(error) =~ "bad_shape"
    assert Exception.message(error) =~ "open_legend"
  end

  test "reports no active ruleset for a nonempty pure-validation batch" do
    assert {:error, error} =
             apply(AlchemyCore.ContentCompatibility, :validate, [
               [record(:unselected)],
               nil,
               :open_legend
             ])

    assert error.reason == :no_active_ruleset
    assert Exception.message(error) =~ "unselected"
    assert Exception.message(error) =~ "open_legend"
  end

  test "pure validation rejects duplicate content ids" do
    registration = %{registration(:open_legend) | module: PureRules}

    assert {:error, %{reason: :invalid_record, id: :same, detail: {:duplicate_id, :same}}} =
             AlchemyCore.ContentCompatibility.validate(
               [record(:same), record(:same)],
               registration,
               :open_legend
             )
  end

  test "pure validation rejects non-list and improper-list batches" do
    registration = %{registration(:open_legend) | module: PureRules}

    for value <- [%{}, [record(:first) | :tail]] do
      assert {:error,
              %{
                reason: :invalid_record,
                id: nil,
                key: :open_legend,
                detail: {:not_a_list, ^value}
              }} =
               AlchemyCore.ContentCompatibility.validate(value, registration, :open_legend)
    end
  end

  test "pure validation reports advertised versions for known ids" do
    registration = %{registration(:open_legend) | module: PureRules}

    for {bad, reason} <- [
          {record(:action_version) |> put_in([:capabilities, Access.at(0), :action, :version], 2),
           :unknown_action},
          {record(:effect_version)
           |> put_in([:capabilities, Access.at(0), :effects, Access.at(0), :version], 2),
           :unknown_effect}
        ] do
      assert {:error, error} =
               AlchemyCore.ContentCompatibility.validate([bad], registration, :open_legend)

      assert error.reason == reason
      assert error.expected == [1]
      assert Exception.message(error) =~ "advertised versions: [1]"
    end
  end

  test "nil ruleset id is an absent declaration" do
    registration = %{registration(:open_legend) | module: PureRules}
    bad = record(:no_declaration) |> Map.put(:ruleset_id, nil)

    assert {:error, %{reason: :missing_compatibility, id: :no_declaration}} =
             AlchemyCore.ContentCompatibility.validate([bad], registration, :open_legend)
  end

  test "shape errors identify the bad field or capability index" do
    registration = %{registration(:open_legend) | module: PureRules}

    for {bad, id, detail} <- [
          {:not_a_record, nil, :shape},
          {record(:missing_kind) |> Map.delete(:kind), :missing_kind, :shape},
          {record(:bad_refs) |> Map.put(:ruleset_refs, :invalid), :bad_refs, :ruleset_refs},
          {record(:bad_list) |> Map.put(:capabilities, :invalid), :bad_list, :capabilities},
          {record(:bad_capability)
           |> Map.update!(:capabilities, &(&1 ++ [%{action: :invalid}])), :bad_capability,
           {:capability, 1}}
        ] do
      assert {:error, %{reason: :invalid_record, id: ^id, detail: ^detail}} =
               AlchemyCore.ContentCompatibility.validate([bad], registration, :open_legend)
    end
  end

  test "content registry lists published records and tolerates an absent table" do
    table = :ets.new(:content_registry_all_test, [:set, :public])

    try do
      record = record(:listed)
      assert :ok = AlchemyCore.ContentRegistry.publish(table, [record])
      assert AlchemyCore.ContentRegistry.all(table) == [record]
    after
      :ets.delete(table)
    end

    assert AlchemyCore.ContentRegistry.all(table) == []
  end

  test "validates a whole batch before publishing and hides internal content rows from plugin lookup" do
    table =
      :ets.new(:"content_publish_#{System.unique_integer([:positive])}", [
        :named_table,
        :set,
        :public
      ])

    try do
      registration = %{registration(:open_legend) | module: PureRules}
      valid = record(:valid_first)
      bad = record(:invalid_second, effect: :absent)

      assert {:error, %{reason: :unknown_effect}} =
               apply(AlchemyCore.ContentCompatibility, :validate, [
                 [valid, bad],
                 registration,
                 :open_legend
               ])

      assert :ets.tab2list(table) == []
      assert apply(AlchemyCore.ContentRegistry, :fetch, [valid.id, table]) == :error

      assert {:ok, [^valid]} =
               apply(AlchemyCore.ContentCompatibility, :validate, [
                 [valid],
                 registration,
                 :open_legend
               ])

      assert :ok = apply(AlchemyCore.ContentRegistry, :publish, [table, [valid]])
      assert {:ok, ^valid} = apply(AlchemyCore.ContentRegistry, :fetch, [valid.id, table])
      assert AlchemyCore.PluginRegistry.all(@content_tag, table) == []
      assert AlchemyCore.PluginRegistry.fetch(@content_tag, valid.id, table) == :error
    after
      :ets.delete(table)
    end

    assert apply(AlchemyCore.ContentRegistry, :fetch, [:valid_first, table]) == :error
  end

  defp record(id, opts \\ []) do
    %{
      id: id,
      kind: :spell,
      content_version: Keyword.get(opts, :content_version, 7),
      ruleset_id: Keyword.get(opts, :ruleset_id, :open_legend),
      ruleset_refs: %{attribute: :might, boon: :focus, bane: :slow, feat: :adept},
      capabilities: [
        %{
          action: %{id: Keyword.get(opts, :action, :cast), version: 1},
          effects: [%{id: Keyword.get(opts, :effect, :harm), version: 1}],
          tags: [:arcane],
          target: %{kind: :entity, count: 1}
        }
      ]
    }
  end

  defp assert_error(peer, result, reason, id, opts \\ []) do
    assert {:error,
            {:alchemy_core,
             {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, cause}}, _}}} =
             result

    error =
      case cause do
        {:shutdown, exception} -> exception
        exception -> exception
      end

    assert error.__struct__ == AlchemyCore.ContentCompatibility.Error
    assert error.reason == reason
    configured_key = Keyword.get(opts, :configured_key, :open_legend)
    assert error.id == id
    assert error.key == configured_key
    message = Exception.message(error)
    assert message =~ inspect(id)
    assert message =~ "configured ruleset key #{inspect(configured_key)}"

    if declared = Keyword.get(opts, :declared) do
      assert message =~ "ruleset_id #{inspect(declared)}"
    end

    assert call(peer, Process, :whereis, [AlchemyCore.TcpListener]) == nil
    absent_id = Keyword.get(opts, :absent_id, id)
    assert call(peer, AlchemyCore.ContentRegistry, :fetch, [absent_id]) == :error
  end

  defp registration(key) do
    struct!(Alchemy.Plugin.Registration,
      type: :rulesets,
      key: key,
      owner: :content_test,
      module: Module.concat([@fx, if(key == :open_legend, do: "OpenRules", else: "OtherRules")]),
      contract_version: Alchemy.Plugin.contract_version(),
      metadata: %{}
    )
  end

  defp call(peer, module, function, args), do: :peer.call(peer, module, function, args, @timeout)

  defp with_peer(opts, callback) do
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

      key = Keyword.get(opts, :key, :open_legend)
      module = registration(key).module
      compile(peer, ruleset_source(module, key))
      manifest = Module.concat([@fx, "Manifest"])
      compile(peer, manifest_source(manifest, module, key))
      app = :alchemy_content_compatibility_fx

      spec =
        {:application, app,
         [
           vsn: ~c"0.1.0",
           modules: [manifest, module],
           applications: [:kernel, :stdlib],
           env: [plugin_manifest: manifest]
         ]}

      assert :ok = call(peer, :application, :load, [spec])
      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :plugins, [app]])
      assert :ok = call(peer, Application, :put_env, [:alchemy_runtime, :ruleset, key])

      assert :ok =
               call(peer, Application, :put_env, [
                 :alchemy_runtime,
                 :game_features_enabled,
                 Keyword.get(opts, :enabled, true)
               ])

      assert :ok =
               call(peer, Application, :put_env, [
                 :alchemy_runtime,
                 :content,
                 Keyword.get(opts, :content, [])
               ])

      assert {:ok, _} = call(peer, AlchemyCore.PluginLoader, :load, [[app]])
      callback.(peer, call(peer, Application, :ensure_all_started, [:alchemy_core]))
    after
      :peer.stop(peer)
    end
  end

  defp compile(peer, source) do
    assert [_ | _] = call(peer, Code, :compile_string, [source])
  end

  defp ruleset_source(module, key) do
    """
    defmodule #{inspect(module)} do
      def id, do: #{inspect(key)}
      def version, do: 3
      def content_version, do: 7
      def creation_steps, do: []
      def validate_character(_), do: :ok
      def initial_components(_), do: {:ok, %{}}
      def derive(_), do: {:ok, %{}}
      def action_kinds, do: [%{id: :cast, version: 1}]
      def effect_kinds, do: [%{id: :harm, version: 1}]
      def resolve(_intent, _snapshot, _roll_context),
        do: {:ok, %{outcome: :ok, change_requests: [], events: []}}
    end
    """
  end

  defp manifest_source(manifest, module, key) do
    """
    defmodule #{inspect(manifest)} do
      def manifest do
        version = Alchemy.Plugin.contract_version()
        struct!(Alchemy.Plugin.Manifest,
          id: :content_test,
          version: "1.0.0",
          requires: [],
          contract_version: version,
          registrations: [struct!(Alchemy.Plugin.Registration,
            type: :rulesets, key: #{inspect(key)}, owner: :content_test,
            module: #{inspect(module)}, contract_version: version, metadata: %{})],
          children: []
        )
      end
    end
    """
  end
end
