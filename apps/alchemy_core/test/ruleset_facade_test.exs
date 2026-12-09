defmodule AlchemyCore.RulesetFacadeTest do
  @moduledoc """
  `AlchemyCore.Ruleset` facade over the boot-selected ruleset (S4, S5, S6, S7).

  Every case boots real `:alchemy_core` in an isolated `:peer` node with
  `:game_features_enabled` true and exactly one `:rulesets` registration
  (key `:open_legend`) whose module is a stub ruleset. Facade calls run in
  the peer. Nothing writes to any plugin ETS table from the test.

  ## Contract these tests pin down

  `Alchemy.Ruleset` behaviour callbacks (the stub below implements them by
  export):

    * `id() :: atom()`, `version() :: pos_integer()`,
      `content_version() :: pos_integer()`
    * `creation_steps() :: [map()]`
    * `validate_character(character :: map()) :: :ok | {:error, term()}`
    * `initial_components(character :: map()) :: {:ok, map()} | {:error, term()}`
    * `derive(snapshot :: map()) :: {:ok, map()} | {:error, term()}`
    * `action_kinds() :: [%{id: atom(), version: pos_integer()}]`
    * `effect_kinds() :: [%{id: atom(), version: pos_integer()}]`
    * `resolve(intent, snapshot, roll_context)` returning
      `{:ok, %{outcome: term(), change_requests: list(), events: list()}}`
      (a plain map or an `Alchemy.Ruleset.Resolution`) or `{:error, term()}`.

  Facade (`AlchemyCore.Ruleset`), reading the selected registration through
  `AlchemyCore.PluginRegistry.active(:ruleset)` and never through
  `PluginRegistry.all/1,2`:

    * `creation_steps() :: {:ok, [map()]} | {:error, Error.t()}`
    * `validate_character(character) :: :ok | {:error, Error.t()}`.
      A rules-owned character is a map carrying `:ruleset_id` and
      `:ruleset_version`. A missing one returns
      `%Alchemy.Ruleset.Error{reason: :missing_field, field: :ruleset_id}`
      (or `field: :ruleset_version`) without calling the ruleset.
    * `derive(snapshot) :: {:ok, map()} | {:error, Error.t()}`
    * `resolve(intent, snapshot, roll_context) ::
        {:ok, %Alchemy.Ruleset.Resolution{outcome, change_requests, events}}
        | {:error, Error.t()}`

  An intent is a map:

      %{
        action: %{id: atom(), version: pos_integer()},
        effects: [%{id: atom(), version: pos_integer()}],
        ruleset_id: atom(),
        ruleset_version: pos_integer(),
        content_version: pos_integer(),
        actor: term(),
        target: term()
      }

  Before calling the ruleset's `resolve/3`, the facade rejects:

    * an action `{id, version}` not in `action_kinds/0` -
      `reason: :unknown_action, id: id, version: version`
    * an effect `{id, version}` not in `effect_kinds/0` -
      `reason: :unknown_effect, id: id, version: version`
    * `ruleset_version != version()` -
      `reason: :ruleset_version_mismatch, expected: version(), actual: given`
    * `content_version != content_version()` -
      `reason: :content_version_mismatch, expected: ..., actual: given`

  `Alchemy.Ruleset.Error` is an exception with at least `:reason`, `:field`,
  `:id`, `:version`, `:expected`, `:actual`. Its message names the offending
  field, identifier, or versions. An error carries no change requests.

  The facade never applies change requests: no call reaches
  `Alchemy.Entity.Components`, `AlchemyCore.Entity.Store`, or
  `AlchemyCore.EventBus` while it runs.
  """
  use ExUnit.Case, async: false

  @fx "AlchemyCore.RulesetFacadeTest.Fx"
  @stub Module.concat([@fx, "Stub"])
  @probe Module.concat([@fx, "Probe"])
  @manifest Module.concat([@fx, "Manifest"])
  @timeout 30_000

  @stub_version 3
  @stub_content_version 7

  @snapshot %{
    entities: %{
      "actor-1" => %{stub_vigor: 10},
      "target-1" => %{stub_vigor: 8}
    }
  }

  @roll_context %{seed: 42, rolls: [4]}

  # ---------------------------------------------------------------------------
  # S4
  # ---------------------------------------------------------------------------

  test "S4 selects configured or default open_legend registration once and retains it for process life" do
    for ruleset <- [:open_legend, :unset] do
      with_facade_peer(ruleset, fn peer ->
        assert {:ok, active} = peer_call(peer, AlchemyCore.PluginRegistry, :active, [:ruleset])
        assert active.key == :open_legend
        assert active.module == @stub

        first = probe(peer, :creation_steps, [])
        assert {:ok, steps} = first.result
        assert steps == stub_creation_steps()
        assert {:ok, %{stub_derived: true}} = probe(peer, :derive, [@snapshot]).result

        # The facade reads the selected entry, not the plugin list.
        assert registry_list_calls(first.calls) == []

        :ok = peer_call(peer, Application, :put_env, [:alchemy_runtime, :ruleset, :other])

        :ok =
          peer_call(peer, Application, :put_env, [:alchemy_runtime, :game_features_enabled, false])

        again = probe(peer, :creation_steps, [])
        assert again.result == {:ok, steps}
        assert registry_list_calls(again.calls) == []
        assert {:ok, ^active} = peer_call(peer, AlchemyCore.PluginRegistry, :active, [:ruleset])
      end)
    end
  end

  # ---------------------------------------------------------------------------
  # S5
  # ---------------------------------------------------------------------------

  test "S5 requires ruleset id and version on rules-owned character records" do
    with_facade_peer(:open_legend, fn peer ->
      valid = %{ruleset_id: :open_legend, ruleset_version: @stub_version, name: "Ada"}
      valid_run = probe(peer, :validate_character, [valid])
      assert valid_run.result == :ok
      assert valid_run.stub_validate_calls == [valid]

      for field <- [:ruleset_id, :ruleset_version] do
        character = Map.delete(valid, field)
        run = probe(peer, :validate_character, [character])

        assert {:error, error} = run.result
        assert_ruleset_error(error)
        assert error.reason == :missing_field
        assert error.field == field
        assert Exception.message(error) =~ Atom.to_string(field)
      end

      mismatches = [
        {:ruleset_mismatch, :ruleset_id, %{valid | ruleset_id: :other_rules}, :open_legend,
         :other_rules},
        {:ruleset_version_mismatch, :ruleset_version,
         %{valid | ruleset_version: @stub_version - 1}, @stub_version, @stub_version - 1}
      ]

      for {reason, field, character, expected, actual} <- mismatches do
        run = probe(peer, :validate_character, [character])

        assert {:error, error} = run.result
        assert_ruleset_error(error)
        assert error.reason == reason
        assert error.field == field
        assert error.expected == expected
        assert error.actual == actual
        assert Exception.message(error) =~ Atom.to_string(field)
        assert Exception.message(error) =~ to_string(expected)
        assert Exception.message(error) =~ to_string(actual)
        assert run.stub_validate_calls == []
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # S6
  # ---------------------------------------------------------------------------

  test "S6 returns typed resolution without applying component change requests" do
    with_facade_peer(:open_legend, fn peer ->
      run = probe(peer, :resolve, [intent(), @snapshot, @roll_context])

      assert {:ok, resolution} = run.result
      assert resolution.__struct__ == Module.concat(["Alchemy", "Ruleset", "Resolution"])
      assert resolution.outcome == %{result: :stub_hit, roll: 4}

      assert resolution.change_requests == [
               %{entity: "target-1", component: :stub_vigor, op: :put, value: 5}
             ]

      assert resolution.events == [%{type: :stub_struck, target: "target-1"}]

      # The ruleset ran exactly once with the caller's inputs.
      assert [{intent_seen, snapshot_seen, roll_seen}] = run.stub_resolve_calls
      assert intent_seen == intent()
      assert snapshot_seen == @snapshot
      assert roll_seen == @roll_context

      # Nothing applied the requests or published the events: no call from the
      # facade reached the component API, the store, or the event bus.
      assert write_calls(run.calls) == []

      # A Resolution struct whose requests or events are not lists is rejected.
      bad_intent = Map.put(intent(), :stub_return, :malformed_struct)
      bad = probe(peer, :resolve, [bad_intent, @snapshot, @roll_context])

      assert {:error, error} = bad.result
      assert_ruleset_error(error)
      assert error.reason == :invalid_resolution
      assert Exception.message(error) =~ "malformed resolution"
      assert Map.get(error, :change_requests, []) == []
      assert [_] = bad.stub_resolve_calls
      assert write_calls(bad.calls) == []
    end)
  end

  # ---------------------------------------------------------------------------
  # S7
  # ---------------------------------------------------------------------------

  test "S7 rejects unknown action and ruleset or content version mismatches without changes" do
    cases = [
      {:unknown_action, %{intent() | action: %{id: :stub_unknown_act, version: 1}},
       fn e ->
         assert e.id == :stub_unknown_act
         assert e.version == 1
         assert Exception.message(e) =~ "stub_unknown_act"
       end},
      {:unknown_action, %{intent() | action: %{id: :stub_strike, version: 9}},
       fn e ->
         assert e.id == :stub_strike
         assert e.version == 9
         assert Exception.message(e) =~ "stub_strike"
       end},
      {:unknown_effect, %{intent() | effects: [%{id: :stub_unknown_effect, version: 1}]},
       fn e ->
         assert e.id == :stub_unknown_effect
         assert e.version == 1
         assert Exception.message(e) =~ "stub_unknown_effect"
       end},
      {:invalid_intent, Map.delete(intent(), :ruleset_id),
       fn e ->
         assert e.field == :ruleset_id
         assert Exception.message(e) =~ "ruleset_id"
       end},
      {:ruleset_mismatch, %{intent() | ruleset_id: :other_rules},
       fn e ->
         assert e.expected == :open_legend
         assert e.actual == :other_rules
         assert Exception.message(e) =~ "other_rules"
         assert Exception.message(e) =~ "open_legend"
       end},
      {:ruleset_version_mismatch, %{intent() | ruleset_version: @stub_version + 1},
       fn e ->
         assert e.expected == @stub_version
         assert e.actual == @stub_version + 1
         assert Exception.message(e) =~ Integer.to_string(@stub_version + 1)
       end},
      {:content_version_mismatch, %{intent() | content_version: @stub_content_version - 1},
       fn e ->
         assert e.expected == @stub_content_version
         assert e.actual == @stub_content_version - 1
         assert Exception.message(e) =~ Integer.to_string(@stub_content_version - 1)
       end}
    ]

    with_facade_peer(:open_legend, fn peer ->
      for {reason, bad_intent, check} <- cases do
        run = probe(peer, :resolve, [bad_intent, @snapshot, @roll_context])

        assert {:error, error} = run.result, "expected #{reason}, got #{inspect(run.result)}"
        assert_ruleset_error(error)
        assert error.reason == reason
        check.(error)

        # Zero change requests: the resolver never ran and nothing was written.
        assert Map.get(error, :change_requests, []) == []
        assert run.stub_resolve_calls == []
        assert write_calls(run.calls) == []
      end
    end)
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp intent do
    %{
      action: %{id: :stub_strike, version: 1},
      effects: [%{id: :stub_mark, version: 1}],
      ruleset_id: :open_legend,
      ruleset_version: @stub_version,
      content_version: @stub_content_version,
      actor: "actor-1",
      target: "target-1"
    }
  end

  defp stub_creation_steps do
    [%{id: :stub_concept, version: 1}, %{id: :stub_review, version: 1}]
  end

  defp assert_ruleset_error(error) do
    assert error.__struct__ == Module.concat(["Alchemy", "Ruleset", "Error"]),
           "expected an Alchemy.Ruleset.Error, got: #{inspect(error)}"

    assert is_exception(error)
  end

  @write_modules [Alchemy.Entity.Components, AlchemyCore.Entity.Store, AlchemyCore.EventBus]

  defp write_calls(calls), do: Enum.filter(calls, fn {m, _f, _a} -> m in @write_modules end)

  defp registry_list_calls(calls) do
    Enum.filter(calls, fn {m, f, _a} -> m == AlchemyCore.PluginRegistry and f == :all end)
  end

  defp probe(peer, function, args), do: peer_call(peer, @probe, :run, [function, args])

  defp peer_call(peer, module, function, args) do
    :peer.call(peer, module, function, args, @timeout)
  end

  # Boots :alchemy_core in a fresh peer with one key-matched stub ruleset and
  # game features enabled. `ruleset` is the configured key, or `:unset` to
  # exercise the default.
  defp with_facade_peer(ruleset, callback) do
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

      for source <- [stub_source(), manifest_source(), probe_source()] do
        [_ | _] = peer_call(peer, Code, :compile_string, [source])
      end

      app = :alchemy_ruleset_facade_fx

      spec =
        {:application, app,
         [
           description: ~c"Alchemy ruleset facade test fixture",
           vsn: ~c"0.1.0",
           modules: [@manifest],
           registered: [],
           applications: [:kernel, :stdlib],
           env: [plugin_manifest: @manifest]
         ]}

      :ok = peer_call(peer, :application, :load, [spec])
      :ok = peer_call(peer, Application, :put_env, [:alchemy_runtime, :plugins, [app]])

      :ok =
        peer_call(peer, Application, :put_env, [:alchemy_runtime, :game_features_enabled, true])

      if ruleset == :unset do
        :ok = peer_call(peer, Application, :delete_env, [:alchemy_runtime, :ruleset])
      else
        :ok = peer_call(peer, Application, :put_env, [:alchemy_runtime, :ruleset, ruleset])
      end

      # The fixture itself is valid for today's loader.
      assert {:ok, _} = peer_call(peer, AlchemyCore.PluginLoader, :load, [[app]])
      assert {:ok, _} = peer_call(peer, Application, :ensure_all_started, [:alchemy_core])

      callback.(peer)
    after
      :peer.stop(peer)
    end
  end

  defp manifest_source do
    """
    defmodule #{inspect(@manifest)} do
      def manifest do
        version = Alchemy.Plugin.contract_version()

        struct!(Alchemy.Plugin.Manifest,
          id: :rs_facade_stub,
          version: "1.0.0",
          requires: [],
          contract_version: version,
          registrations: [
            struct!(Alchemy.Plugin.Registration,
              type: :rulesets,
              key: :open_legend,
              owner: :rs_facade_stub,
              module: #{inspect(@stub)},
              contract_version: version,
              metadata: %{}
            )
          ],
          children: []
        )
      end
    end
    """
  end

  # Implements every Alchemy.Ruleset callback by export, without a
  # @behaviour attribute so it compiles before the behaviour exists.
  # validate_character/1 and resolve/3 report each call to the probe process;
  # an intent with `stub_return: :malformed_struct` gets a malformed Resolution.
  defp stub_source do
    """
    defmodule #{inspect(@stub)} do
      def id, do: :open_legend
      def version, do: #{@stub_version}
      def content_version, do: #{@stub_content_version}
      def creation_steps, do: #{inspect(stub_creation_steps())}
      def validate_character(character) do
        notify({:stub_validate_called, character})
        :ok
      end

      def initial_components(_character), do: {:ok, %{stub_vigor: 10}}
      def derive(_snapshot), do: {:ok, %{stub_derived: true}}
      def action_kinds, do: [%{id: :stub_strike, version: 1}]
      def effect_kinds, do: [%{id: :stub_mark, version: 1}]

      def resolve(intent, snapshot, roll_context) do
        notify({:stub_resolve_called, {intent, snapshot, roll_context}})

        [roll | _] = roll_context.rolls

        case Map.get(intent, :stub_return) do
          :malformed_struct ->
            {:ok,
             struct!(Alchemy.Ruleset.Resolution,
               outcome: :stub_hit,
               change_requests: nil,
               events: nil
             )}

          nil ->
            {:ok,
             %{
               outcome: %{result: :stub_hit, roll: roll},
               change_requests: [
                 %{entity: intent.target, component: :stub_vigor, op: :put, value: 5}
               ],
               events: [%{type: :stub_struck, target: intent.target}]
             }}
        end
      end

      defp notify(message) do
        case Process.whereis(:ruleset_facade_probe) do
          nil -> :ok
          pid -> send(pid, message)
        end
      end
    end
    """
  end

  # Runs one facade call in the peer while tracing calls to the component,
  # store, event bus, and registry modules from the calling process.
  defp probe_source do
    """
    defmodule #{inspect(@probe)} do
      @watched [
        Alchemy.Entity.Components,
        AlchemyCore.Entity.Store,
        AlchemyCore.EventBus,
        AlchemyCore.PluginRegistry
      ]

      def run(function, args) do
        facade = Module.concat(["AlchemyCore", "Ruleset"])
        Process.register(self(), :ruleset_facade_probe)
        collector = spawn(fn -> collect([]) end)

        Enum.each(@watched, fn module ->
          Code.ensure_loaded(module)
          :erlang.trace_pattern({module, :_, :_}, true, [:local])
        end)

        :erlang.trace(self(), true, [:call, {:tracer, collector}])

        result =
          try do
            apply(facade, function, args)
          after
            :erlang.trace(self(), false, [:call])
            Enum.each(@watched, &:erlang.trace_pattern({&1, :_, :_}, false, [:local]))
            Process.unregister(:ruleset_facade_probe)
          end

        ref = :erlang.trace_delivered(self())

        receive do
          {:trace_delivered, _, ^ref} -> :ok
        after
          5_000 -> raise "trace delivery timed out"
        end

        send(collector, {:done, self()})

        calls =
          receive do
            {:calls, ^collector, calls} -> calls
          after
            5_000 -> raise "probe collector timed out"
          end

        %{
          result: result,
          calls: calls,
          stub_resolve_calls: drain(:stub_resolve_called, []),
          stub_validate_calls: drain(:stub_validate_called, [])
        }
      end

      defp collect(acc) do
        receive do
          {:trace, _pid, :call, {m, f, a}} -> collect([{m, f, a} | acc])
          {:done, from} -> send(from, {:calls, self(), Enum.reverse(acc)})
        end
      end

      defp drain(tag, acc) do
        receive do
          {^tag, call} -> drain(tag, [call | acc])
        after
          0 -> Enum.reverse(acc)
        end
      end
    end
    """
  end
end
