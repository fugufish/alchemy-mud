defmodule AlchemyRuntime.RulesetStartupTest do
  @moduledoc """
  Startup selection of the single active ruleset (S1, S2, S3, S4).

  Each case boots the real `:alchemy_core` application in an isolated `:peer`
  node with its own fixture plugin manifests and explicit
  `:alchemy_runtime` environment. The parent VM's application environment
  and the parent's plugin ETS table are never touched.

  ## Contract these tests pin down

    * `config :alchemy_runtime, :game_features_enabled` - boolean. When
      `true`, boot requires exactly one `:rulesets` registration whose key
      equals the configured key.
    * `config :alchemy_runtime, :ruleset` - registration key of the ruleset to
      select. Defaults to `:open_legend` when unset.
    * More than one `:rulesets` registration fails boot regardless of
      `:game_features_enabled`, naming every owner and key.
    * A selection failure aborts `AlchemyCore.PluginSupervisor` init with
      `{:shutdown, exception}`. The exception's `Exception.message/1` names the
      offending keys (and owners for duplicates). The listener never starts.
    * The selected registration is stored in the existing plugin ETS table
      under `{:__active__, :ruleset}` and read with
      `AlchemyCore.PluginRegistry.active(:ruleset)`, which returns
      `{:ok, %Alchemy.Plugin.Registration{}}` or `:error`.
      `PluginRegistry.all(:rulesets)` still lists only manifest registrations.
    * With game features disabled nothing is selected, and
      `AlchemyCore.Ruleset.creation_steps/0` returns
      `{:error, %Alchemy.Ruleset.Error{reason: :unavailable}}`.
    * Selection happens once at plugin-supervisor init. Later changes to
      `:alchemy_runtime` env do not reselect.

  Fixture modules are compiled inside the peer from source strings, because
  modules defined in a test file exist only in the parent VM's memory.
  """
  use ExUnit.Case, async: false

  @fx "AlchemyRuntime.RulesetStartupTest.Fx"
  @boot_timeout 30_000

  # ---------------------------------------------------------------------------
  # S1
  # ---------------------------------------------------------------------------

  describe "S1" do
    test "fails boot with actionable missing ruleset error when game features are enabled" do
      with_ruleset_peer([], [game_features_enabled: true, ruleset: :open_legend], fn ctx ->
        message = boot_error_message!(ctx.result)
        assert message =~ "open_legend", "error must name the configured key: #{message}"
        assert ctx.listener == nil
      end)

      # A default key must not turn a missing registration into a boot success.
      with_ruleset_peer([], [game_features_enabled: true, ruleset: :unset], fn ctx ->
        message = boot_error_message!(ctx.result)
        assert message =~ "open_legend", "error must name the default key: #{message}"
        assert ctx.listener == nil
      end)
    end

    test "fails boot naming both keys when the sole ruleset registration has a different key" do
      plugins = [{:rs_other, [{:other_rules, stub(:OtherRules)}]}]

      with_ruleset_peer(plugins, [game_features_enabled: true, ruleset: :open_legend], fn ctx ->
        assert {:ok, _snapshot} = ctx.loader_result
        message = boot_error_message!(ctx.result)
        assert message =~ "open_legend", "error must name the configured key: #{message}"
        assert message =~ "other_rules", "error must name the registered key: #{message}"
        assert ctx.listener == nil
      end)
    end
  end

  # ---------------------------------------------------------------------------
  # S2
  # ---------------------------------------------------------------------------

  describe "S2" do
    test "boots without a ruleset when game features are disabled" do
      with_ruleset_peer([], [game_features_enabled: false, ruleset: :open_legend], fn ctx ->
        assert {:ok, _apps} = ctx.result
        assert is_pid(ctx.listener)
        assert peer_call(ctx.peer, AlchemyCore.PluginRegistry, :active, [:ruleset]) == :error
        assert_unavailable(ctx.peer)
      end)
    end

    test "boots with one ruleset registration but selects nothing when game features are disabled" do
      # Mirrors the AllTypes fixture: a :rulesets entry whose module does not
      # implement the ruleset behaviour must stay loadable while disabled.
      plugins = [{:rs_inert, [{:ruleset, inert(:Inert)}]}]

      with_ruleset_peer(plugins, [game_features_enabled: false, ruleset: :open_legend], fn ctx ->
        assert {:ok, _snapshot} = ctx.loader_result
        assert {:ok, _apps} = ctx.result
        assert is_pid(ctx.listener)

        assert [%{key: :ruleset, owner: :rs_inert}] =
                 peer_call(ctx.peer, AlchemyCore.PluginRegistry, :all, [:rulesets])

        assert peer_call(ctx.peer, AlchemyCore.PluginRegistry, :active, [:ruleset]) == :error
        assert_unavailable(ctx.peer)
      end)
    end
  end

  # ---------------------------------------------------------------------------
  # S3
  # ---------------------------------------------------------------------------

  describe "S3" do
    test "fails boot naming both duplicate ruleset registrations" do
      plugins = [
        {:rs_alpha, [{:open_legend, stub(:Alpha)}]},
        {:rs_beta, [{:beta_rules, stub(:Beta)}]}
      ]

      for enabled <- [true, false] do
        with_ruleset_peer(
          plugins,
          [game_features_enabled: enabled, ruleset: :open_legend],
          fn ctx ->
            # Two different keys are legal to the generic loader today.
            assert {:ok, snapshot} = ctx.loader_result
            assert length(Enum.filter(snapshot.registrations, &(&1.type == :rulesets))) == 2

            message = boot_error_message!(ctx.result)

            for identity <- ["rs_alpha", "open_legend", "rs_beta", "beta_rules"] do
              assert message =~ identity,
                     "enabled=#{enabled}: error must name #{identity}: #{message}"
            end

            assert ctx.listener == nil
          end
        )
      end
    end
  end

  # ---------------------------------------------------------------------------
  # S4
  # ---------------------------------------------------------------------------

  describe "S4" do
    test "selects configured or default open_legend registration once and retains it for process life" do
      module = stub(:Selected)
      plugins = [{:rs_selected, [{:open_legend, module}]}]

      for ruleset <- [:open_legend, :unset] do
        with_ruleset_peer(plugins, [game_features_enabled: true, ruleset: ruleset], fn ctx ->
          assert {:ok, _snapshot} = ctx.loader_result
          assert {:ok, _apps} = ctx.result, "ruleset=#{inspect(ruleset)}"
          assert is_pid(ctx.listener)

          assert {:ok, active} =
                   peer_call(ctx.peer, AlchemyCore.PluginRegistry, :active, [:ruleset])

          assert active.type == :rulesets
          assert active.key == :open_legend
          assert active.owner == :rs_selected
          assert active.module == module

          # The internal active entry is not listed as a manifest registration.
          assert [%{key: :open_legend}] =
                   peer_call(ctx.peer, AlchemyCore.PluginRegistry, :all, [:rulesets])

          assert {:ok, steps} = peer_call(ctx.peer, AlchemyCore.Ruleset, :creation_steps, [])
          assert steps == stub_creation_steps()

          # Runtime config changes after boot never reselect.
          :ok = peer_call(ctx.peer, Application, :put_env, [:alchemy_runtime, :ruleset, :beta])

          :ok =
            peer_call(ctx.peer, Application, :put_env, [
              :alchemy_runtime,
              :game_features_enabled,
              false
            ])

          assert {:ok, ^active} =
                   peer_call(ctx.peer, AlchemyCore.PluginRegistry, :active, [:ruleset])

          assert {:ok, ^steps} = peer_call(ctx.peer, AlchemyCore.Ruleset, :creation_steps, [])
        end)
      end
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp stub(name), do: Module.concat([@fx, name])
  defp inert(name), do: Module.concat([@fx, name])

  defp stub_creation_steps do
    [%{id: :stub_concept, version: 1}, %{id: :stub_review, version: 1}]
  end

  defp assert_unavailable(peer) do
    assert {:error, error} = peer_call(peer, AlchemyCore.Ruleset, :creation_steps, [])
    assert error.__struct__ == Module.concat(["Alchemy", "Ruleset", "Error"])
    assert error.reason == :unavailable
  end

  defp boot_error_message!(result) do
    assert {:error,
            {:alchemy_core,
             {{:shutdown, {:failed_to_start_child, AlchemyCore.PluginSupervisor, reason}}, _}}} =
             result,
           "expected boot to fail in AlchemyCore.PluginSupervisor, got: #{inspect(result)}"

    error =
      case reason do
        {:shutdown, error} -> error
        error -> error
      end

    assert is_exception(error),
           "expected an actionable exception from ruleset selection, got: #{inspect(error)}"

    Exception.message(error)
  end

  defp peer_call(peer, module, function, args) do
    :peer.call(peer, module, function, args, @boot_timeout)
  end

  # `plugins` is a list of `{plugin_id, [{ruleset_key, module}]}`. Each
  # module named there is compiled in the peer: stub(...) modules implement
  # the ruleset callbacks, inert(...) modules are empty.
  # `runtime_env` sets `:game_features_enabled` and `:ruleset`; `:unset`
  # deletes the key so the default applies.
  defp with_ruleset_peer(plugins, runtime_env, callback) do
    paths = :code.get_path()
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, args: [~c"-pa" | paths]})

    try do
      {:ok, _} = peer_call(peer, Application, :ensure_all_started, [:elixir])
      :ok = peer_call(peer, Application, :load, [:alchemy_core])

      env =
        [:alchemy_core, :alchemy_runtime, :logger, :ecto, :ecto_sql, :postgrex, :db_connection]
        |> Enum.map(fn app -> {app, Application.get_all_env(app)} end)

      :ok = peer_call(peer, Application, :put_all_env, [env])
      :ok = peer_call(peer, Logger, :configure, [[level: :error]])

      apps = Enum.map(plugins, &install_plugin(peer, &1))

      :ok = peer_call(peer, Application, :put_env, [:alchemy_runtime, :plugins, apps])

      Enum.each(runtime_env, fn
        {key, :unset} ->
          :ok = peer_call(peer, Application, :delete_env, [:alchemy_runtime, key])

        {key, value} ->
          :ok = peer_call(peer, Application, :put_env, [:alchemy_runtime, key, value])
      end)

      loader_result = peer_call(peer, AlchemyCore.PluginLoader, :load, [apps])
      result = peer_call(peer, Application, :ensure_all_started, [:alchemy_core])
      listener = peer_call(peer, Process, :whereis, [AlchemyCore.TcpListener])

      callback.(%{peer: peer, result: result, listener: listener, loader_result: loader_result})
    after
      :peer.stop(peer)
    end
  end

  defp install_plugin(peer, {plugin_id, rulesets}) do
    manifest = Module.concat([@fx, "Manifest", Macro.camelize(Atom.to_string(plugin_id))])

    Enum.each(rulesets, fn {_key, module} -> compile(peer, module_source(module)) end)
    compile(peer, manifest_source(manifest, plugin_id, rulesets))

    app = :"alchemy_ruleset_fx_#{plugin_id}"

    spec =
      {:application, app,
       [
         description: ~c"Alchemy ruleset startup test fixture",
         vsn: ~c"0.1.0",
         modules: [manifest],
         registered: [],
         applications: [:kernel, :stdlib],
         env: [plugin_manifest: manifest]
       ]}

    :ok = peer_call(peer, :application, :load, [spec])
    app
  end

  defp compile(peer, source) do
    [_ | _] = peer_call(peer, Code, :compile_string, [source])
    :ok
  end

  defp module_source(module) do
    if String.starts_with?(Atom.to_string(module), "Elixir.#{@fx}.Inert") do
      "defmodule #{inspect(module)} do\nend\n"
    else
      stub_ruleset_source(module)
    end
  end

  defp manifest_source(module, plugin_id, rulesets) do
    """
    defmodule #{inspect(module)} do
      def manifest do
        version = Alchemy.Plugin.contract_version()

        registrations =
          for {key, impl} <- #{inspect(rulesets)} do
            struct!(Alchemy.Plugin.Registration,
              type: :rulesets,
              key: key,
              owner: #{inspect(plugin_id)},
              module: impl,
              contract_version: version,
              metadata: %{}
            )
          end

        struct!(Alchemy.Plugin.Manifest,
          id: #{inspect(plugin_id)},
          version: "1.0.0",
          requires: [],
          contract_version: version,
          registrations: registrations,
          children: []
        )
      end
    end
    """
  end

  # Implements every Alchemy.Ruleset callback by export. It deliberately has
  # no @behaviour attribute, so it compiles before the behaviour exists.
  defp stub_ruleset_source(module) do
    """
    defmodule #{inspect(module)} do
      def id, do: :stub_rules
      def version, do: 1
      def content_version, do: 1
      def creation_steps, do: #{inspect(stub_creation_steps())}
      def validate_character(_character), do: :ok
      def initial_components(_character), do: {:ok, %{}}
      def derive(_snapshot), do: {:ok, %{}}
      def action_kinds, do: [%{id: :stub_act, version: 1}]
      def effect_kinds, do: [%{id: :stub_effect, version: 1}]

      def resolve(_intent, _snapshot, _roll_context),
        do: {:ok, %{outcome: :stub, change_requests: [], events: []}}
    end
    """
  end
end
