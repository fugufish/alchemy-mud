defmodule AlchemyCore.TestFixtures do
  @moduledoc false

  @modules %{
    cmd_a: AlchemyCore.TestFixtures.CommandA,
    cmd_b: AlchemyCore.TestFixtures.CommandB,
    cmd_duplicate: AlchemyCore.TestFixtures.CommandDuplicate,
    variant_a: AlchemyCore.TestFixtures.VariantA,
    variant_b: AlchemyCore.TestFixtures.VariantB,
    a: AlchemyCore.TestFixtures.A,
    b: AlchemyCore.TestFixtures.B,
    missing: AlchemyCore.TestFixtures.Missing,
    cycle_a: AlchemyCore.TestFixtures.CycleA,
    cycle_b: AlchemyCore.TestFixtures.CycleB,
    duplicate_a: AlchemyCore.TestFixtures.DuplicateA,
    duplicate_b: AlchemyCore.TestFixtures.DuplicateB,
    bad_version: AlchemyCore.TestFixtures.BadVersion,
    all_types: AlchemyCore.TestFixtures.AllTypes,
    unlisted: AlchemyCore.TestFixtures.Unlisted,
    crash: AlchemyCore.TestFixtures.Crash,
    crash_first: AlchemyCore.TestFixtures.CrashFirst,
    duplicate_id: AlchemyCore.TestFixtures.DuplicateId,
    malformed: AlchemyCore.TestFixtures.Malformed,
    improper_requires: AlchemyCore.TestFixtures.ImproperRequires,
    invalid_child: AlchemyCore.TestFixtures.InvalidChild,
    invalid_child_start: AlchemyCore.TestFixtures.InvalidChildStart,
    protocol: AlchemyCore.TestFixtures.Protocol,
    event_a: AlchemyCore.TestFixtures.EventA,
    event_b: AlchemyCore.TestFixtures.EventB,
    same_filter_a: AlchemyCore.TestFixtures.SameFilterA,
    same_filter_b: AlchemyCore.TestFixtures.SameFilterB,
    exclusive_a: AlchemyCore.TestFixtures.ExclusiveA,
    exclusive_b: AlchemyCore.TestFixtures.ExclusiveB,
    mig_a: AlchemyCore.TestFixtures.MigA,
    mig_b: AlchemyCore.TestFixtures.MigB,
    mig_c: AlchemyCore.TestFixtures.MigC,
    collide_a: AlchemyCore.TestFixtures.CollideA,
    collide_b: AlchemyCore.TestFixtures.CollideB,
    rb_a: AlchemyCore.TestFixtures.RbA,
    rb_b: AlchemyCore.TestFixtures.RbB,
    same_name_a: AlchemyCore.TestFixtures.SameNameA,
    same_name_b: AlchemyCore.TestFixtures.SameNameB,
    scheduled: AlchemyCore.TestFixtures.Scheduled,
    bad_scheduled: AlchemyCore.TestFixtures.BadScheduled,
    scheduled_no_handler: AlchemyCore.TestFixtures.ScheduledNoHandler,
    old_version: AlchemyCore.TestFixtures.OldVersion,
    entity_valid: AlchemyCore.TestFixtures.EntityValid,
    entity_bad_key: AlchemyCore.TestFixtures.EntityBadKey,
    entity_bad_name: AlchemyCore.TestFixtures.EntityBadName,
    entity_wrong_owner: AlchemyCore.TestFixtures.EntityWrongOwner,
    entity_no_callbacks: AlchemyCore.TestFixtures.EntityNoCallbacks,
    entity_non_atom_module: AlchemyCore.TestFixtures.EntityNonAtomModule,
    entity_missing_terminate: AlchemyCore.TestFixtures.EntityMissingTerminate,
    entity_bad_metadata: AlchemyCore.TestFixtures.EntityBadMetadata,
    entity_bad_persistence: AlchemyCore.TestFixtures.EntityBadPersistence,
    entity_no_persistence: AlchemyCore.TestFixtures.EntityNoPersistence,
    entity_bad_restart_negative: AlchemyCore.TestFixtures.EntityBadRestartNegative,
    entity_bad_restart_atoms: AlchemyCore.TestFixtures.EntityBadRestartAtoms,
    entity_bad_restart_integer: AlchemyCore.TestFixtures.EntityBadRestartInteger,
    entity_unknown_component: AlchemyCore.TestFixtures.EntityUnknownComponent,
    entity_cross_ref: AlchemyCore.TestFixtures.EntityCrossRef,
    component_provider: AlchemyCore.TestFixtures.ComponentProvider,
    component_no_callbacks: AlchemyCore.TestFixtures.ComponentNoCallbacks,
    component_non_atom_module: AlchemyCore.TestFixtures.ComponentNonAtomModule,
    component_key_mismatch: AlchemyCore.TestFixtures.ComponentKeyMismatch,
    component_raising: AlchemyCore.TestFixtures.ComponentRaising,
    component_dup_a: AlchemyCore.TestFixtures.ComponentDupA,
    component_dup_b: AlchemyCore.TestFixtures.ComponentDupB,
    entity_lifecycle: AlchemyCore.TestFixtures.EntityLifecycle,
    pkg_a: AlchemyCore.TestFixtures.PkgA,
    pkg_b: AlchemyCore.TestFixtures.PkgB,
    pkg_same: AlchemyCore.TestFixtures.PkgSame,
    pkg_case: AlchemyCore.TestFixtures.PkgCase,
    pkg_lower: AlchemyCore.TestFixtures.PkgLower,
    pkg_invalid_name: AlchemyCore.TestFixtures.PkgInvalidName,
    pkg_invalid_segment: AlchemyCore.TestFixtures.PkgInvalidSegment,
    pkg_invalid_version: AlchemyCore.TestFixtures.PkgInvalidVersion,
    pkg_invalid_snapshot: AlchemyCore.TestFixtures.PkgInvalidSnapshot,
    pkg_invalid_key: AlchemyCore.TestFixtures.PkgInvalidKey,
    pkg_owner_mismatch: AlchemyCore.TestFixtures.PkgOwnerMismatch,
    pkg_unknown_metadata: AlchemyCore.TestFixtures.PkgUnknownMetadata,
    pkg_snapshot_not_exported: AlchemyCore.TestFixtures.PkgSnapshotNotExported,
    pkg_invalid_metadata: AlchemyCore.TestFixtures.PkgInvalidMetadata,
    pkg_valid: AlchemyCore.TestFixtures.PkgValid
  }

  def app(name), do: :"alchemy_fixture_#{name}"
  def module(name), do: Map.fetch!(@modules, name)

  def spec(name) do
    {:application, app(name),
     [
       description: ~c"Alchemy plugin test fixture",
       vsn: ~c"0.1.0",
       modules: [module(name)],
       registered: [],
       applications: [:kernel, :stdlib],
       env: [plugin_manifest: module(name)]
     ]}
  end

  def load(names) do
    Enum.each(names, fn name ->
      case :application.load(spec(name)) do
        :ok -> :ok
        {:error, {:already_loaded, _}} -> :ok
      end
    end)
  end

  def manifest(id, opts \\ []) do
    version = apply(Alchemy.Plugin, :contract_version, [])

    fields = [
      id: id,
      version: "1.0.0",
      requires: Keyword.get(opts, :requires, []),
      contract_version: Keyword.get(opts, :contract_version, version),
      registrations: Keyword.get(opts, :registrations, []),
      children: Keyword.get(opts, :children, [])
    ]

    # Include migrations only when the caller sets it. Existing fixtures then
    # keep building before that manifest field exists.
    fields =
      if Keyword.has_key?(opts, :migrations) do
        fields ++ [migrations: Keyword.fetch!(opts, :migrations)]
      else
        fields
      end

    manifest_module = Alchemy.Plugin.Manifest
    struct!(manifest_module, fields)
  end

  def registration(type, key, owner, module \\ __MODULE__, metadata \\ %{}) do
    registration_module = Alchemy.Plugin.Registration

    struct!(registration_module,
      type: type,
      key: key,
      owner: owner,
      module: module,
      contract_version: apply(Alchemy.Plugin, :contract_version, []),
      metadata: metadata
    )
  end

  def command_registration(owner, name, verbs, opts \\ []) do
    registration(:commands, {owner, name}, owner, __MODULE__, %{
      verbs: verbs,
      syntax: Keyword.get(opts, :syntax),
      overrides: Keyword.get(opts, :overrides),
      variant: Keyword.get(opts, :variant, false)
    })
  end

  def command_descriptor(owner, name, verbs, opts \\ []) do
    %{
      registration: command_registration(owner, name, verbs, opts),
      requires: Keyword.get(opts, :requires, [])
    }
  end

  def event_registration(owner, key, metadata) when is_map(metadata) do
    registration(:event_handlers, key, owner, __MODULE__.EventHandler, metadata)
  end

  # A plugin with one :entity_types registration plus any extra registrations.
  def entity_type_plugin(id, key, module, metadata, extra \\ []) do
    manifest(id, registrations: [registration(:entity_types, key, id, module, metadata) | extra])
  end

  def component_registration(owner, key, module),
    do: registration(:components, key, owner, module)

  # `owner` in metadata is optional. A snapshot that is not `{module, fun}`
  # still points `module` at DataPackageSnapshot so the registration stays a
  # well-formed struct and the package validator can reject the snapshot term.
  def data_package(owner, name, opts \\ []) when is_atom(owner) and is_binary(name) do
    snapshot_module = __MODULE__.DataPackageSnapshot
    snapshot = Keyword.get(opts, :snapshot, {snapshot_module, :snapshot})
    version = Keyword.get(opts, :version, 1)

    module =
      case snapshot do
        {mod, fun} when is_atom(mod) and is_atom(fun) -> mod
        _other -> snapshot_module
      end

    registration(:data_packages, {owner, name}, owner, module, %{
      name: name,
      version: version,
      owner: owner,
      snapshot: snapshot
    })
  end

  defmodule CommandA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:cmd_a,
        registrations: [AlchemyCore.TestFixtures.command_registration(:cmd_a, :look, ["look"])]
      )
    end
  end

  defmodule CommandB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:cmd_b,
        registrations: [AlchemyCore.TestFixtures.command_registration(:cmd_b, :inspect, ["look"])]
      )
    end
  end

  defmodule CommandDuplicate do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:cmd_duplicate,
        registrations: [
          AlchemyCore.TestFixtures.command_registration(:cmd_duplicate, :look, ["look"]),
          AlchemyCore.TestFixtures.command_registration(:cmd_duplicate, :look, ["l"])
        ]
      )
    end
  end

  defmodule VariantA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:variant_a,
        registrations: [
          AlchemyCore.TestFixtures.command_registration(:variant_a, :look, ["look"],
            variant: true
          )
        ]
      )
    end
  end

  defmodule VariantB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:variant_b,
        requires: [:variant_a],
        registrations: [
          AlchemyCore.TestFixtures.command_registration(:variant_b, :inspect, ["look"],
            variant: true
          )
        ]
      )
    end
  end

  defmodule A do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:a,
          registrations: [AlchemyCore.TestFixtures.registration(:commands, :a, :a, __MODULE__)]
        )
  end

  defmodule B do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:b,
          requires: [:a],
          registrations: [AlchemyCore.TestFixtures.registration(:commands, :b, :b, __MODULE__)]
        )
  end

  defmodule Missing do
    def manifest, do: AlchemyCore.TestFixtures.manifest(:missing, requires: [:absent_plugin])
  end

  defmodule CycleA do
    def manifest, do: AlchemyCore.TestFixtures.manifest(:cycle_a, requires: [:cycle_b])
  end

  defmodule CycleB do
    def manifest, do: AlchemyCore.TestFixtures.manifest(:cycle_b, requires: [:cycle_a])
  end

  defmodule DuplicateA do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:duplicate_a,
          registrations: [
            AlchemyCore.TestFixtures.registration(:commands, :shared, :duplicate_a, __MODULE__)
          ]
        )
  end

  defmodule DuplicateB do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:duplicate_b,
          registrations: [
            AlchemyCore.TestFixtures.registration(:commands, :shared, :duplicate_b, __MODULE__)
          ]
        )
  end

  defmodule BadVersion do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:bad_version,
        contract_version: apply(Alchemy.Plugin, :contract_version, []) + 1
      )
    end
  end

  defmodule AllTypes do
    # One module serves every registration type, so it implements both the
    # Alchemy.Entity and the Alchemy.Component callbacks.
    def manifest do
      registrations = [
        AlchemyCore.TestFixtures.registration(
          :protocol_handlers,
          :protocol,
          :all_types,
          __MODULE__
        ),
        AlchemyCore.TestFixtures.registration(
          :entity_types,
          {:all_types, :entity},
          :all_types,
          __MODULE__,
          %{container: false, components: [:all_types], persistence: :durable, restart: {3, 5}}
        ),
        AlchemyCore.TestFixtures.registration(:components, :all_types, :all_types, __MODULE__),
        AlchemyCore.TestFixtures.registration(:commands, :command, :all_types, __MODULE__, %{
          aliases: [:shortcut]
        }),
        AlchemyCore.TestFixtures.registration(:rulesets, :ruleset, :all_types, __MODULE__),
        AlchemyCore.TestFixtures.registration(:event_handlers, :event, :all_types, __MODULE__, %{
          subscriptions: [:fixture_event],
          filter: :all,
          mode: :async
        }),
        AlchemyCore.TestFixtures.registration(
          :scheduled_systems,
          :scheduled,
          :all_types,
          __MODULE__
        )
      ]

      AlchemyCore.TestFixtures.manifest(:all_types, registrations: registrations)
    end

    def init(data), do: {:ok, data}
    def handle_event(_event, _config), do: :ok
    def terminate(_reason, _state), do: :ok

    def key, do: :all_types
    def schema_version, do: 1
    def persistence, do: :durable
    def cast(data) when is_map(data), do: {:ok, data}
    def cast(_data), do: {:error, :invalid}
    def upgrade(_from, _data), do: {:error, :not_versioned}
  end

  defmodule Unlisted do
    def manifest do
      registrations =
        for {type, key} <- keys() do
          if type == :data_packages do
            snapshot = {AlchemyCore.TestFixtures.DataPackageSnapshot, :snapshot}

            AlchemyCore.TestFixtures.registration(
              type,
              key,
              :unlisted,
              AlchemyCore.TestFixtures.DataPackageSnapshot,
              %{name: "Unlisted", version: 1, snapshot: snapshot}
            )
          else
            AlchemyCore.TestFixtures.registration(type, key, :unlisted, __MODULE__)
          end
        end

      AlchemyCore.TestFixtures.manifest(:unlisted, registrations: registrations)
    end

    # The registry key this fixture uses for each registration type.
    def keys do
      [
        protocol_handlers: :unlisted,
        entity_types: {:unlisted, :unlisted},
        components: :unlisted,
        commands: :unlisted,
        rulesets: :unlisted,
        event_handlers: :unlisted,
        scheduled_systems: :unlisted,
        data_packages: {:unlisted, "Unlisted"}
      ]
    end
  end

  defmodule Crash do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:crash,
        children: [{AlchemyCore.TestFixtures.CrashWorker, []}]
      )
    end
  end

  defmodule CrashFirst do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:crash_first,
        children: [{AlchemyCore.TestFixtures.FailingWorker, []}]
      )
    end
  end

  defmodule DuplicateId do
    def manifest, do: AlchemyCore.TestFixtures.manifest(:a)
  end

  defmodule Malformed do
    def manifest, do: %{id: :malformed, requires: "invalid"}
  end

  defmodule ImproperRequires do
    def manifest do
      base = AlchemyCore.TestFixtures.manifest(:improper_requires)
      %{base | requires: [:a | :tail]}
    end
  end

  defmodule InvalidChild do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:invalid_child, children: [:not_a_real_worker])
    end
  end

  defmodule InvalidChildStart do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:invalid_child_start,
        children: [%{id: :worker, start: :invalid}]
      )
    end
  end

  defmodule Protocol do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:protocol,
        registrations: [
          AlchemyCore.TestFixtures.registration(
            :protocol_handlers,
            :test_line,
            :protocol,
            AlchemyCore.TestProtocol.Line,
            []
          )
        ]
      )
    end
  end

  defmodule EventA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:event_a,
        registrations: [
          AlchemyCore.TestFixtures.event_registration(:event_a, {:event_a, :listener}, %{
            filter: %{type: :fixture_a_event},
            mode: :sync,
            config: :event_a
          })
        ]
      )
    end
  end

  defmodule EventB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:event_b,
        registrations: [
          AlchemyCore.TestFixtures.event_registration(:event_b, {:event_b, :listener}, %{
            filter: %{type: :fixture_b_event},
            mode: :sync,
            config: :event_b
          })
        ]
      )
    end
  end

  defmodule SameFilterA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:same_filter_a,
        registrations: [
          AlchemyCore.TestFixtures.event_registration(
            :same_filter_a,
            {:same_filter_a, :listener},
            %{
              filter: %{type: :fixture_same_event},
              mode: :sync,
              order: 1,
              config: :same_filter_a
            }
          )
        ]
      )
    end
  end

  defmodule SameFilterB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:same_filter_b,
        registrations: [
          AlchemyCore.TestFixtures.event_registration(
            :same_filter_b,
            {:same_filter_b, :listener},
            %{
              filter: %{type: :fixture_same_event},
              mode: :sync,
              order: 0,
              config: :same_filter_b
            }
          )
        ]
      )
    end
  end

  defmodule ExclusiveA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:exclusive_a,
        registrations: [
          AlchemyCore.TestFixtures.event_registration(:exclusive_a, {:exclusive_a, :resolver}, %{
            filter: %{type: :fixture_exclusive_event},
            mode: :sync,
            exclusive: :fixture_resolver,
            config: :exclusive_a
          })
        ]
      )
    end
  end

  defmodule ExclusiveB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:exclusive_b,
        registrations: [
          AlchemyCore.TestFixtures.event_registration(:exclusive_b, {:exclusive_b, :resolver}, %{
            filter: %{type: :fixture_exclusive_event},
            mode: :sync,
            exclusive: :fixture_resolver,
            config: :exclusive_b
          })
        ]
      )
    end
  end

  defmodule EventHandler do
    @moduledoc false

    def handle_event(%{id: id}, {:forward, pid, tag}) when is_pid(pid) do
      send(pid, {:delivered, tag, id})
      :ok
    end

    def handle_event(_event, value), do: {:ok, value}
  end

  defmodule Scheduled do
    @moduledoc false

    def manifest do
      AlchemyCore.TestFixtures.manifest(:scheduled,
        registrations: [
          AlchemyCore.TestFixtures.registration(
            :scheduled_systems,
            :every_third,
            :scheduled,
            AlchemyCore.TestFixtures.TickSystem,
            %{every: 3, config: %{sink: :every_third}}
          ),
          AlchemyCore.TestFixtures.registration(
            :scheduled_systems,
            :every_tick,
            :scheduled,
            AlchemyCore.TestFixtures.TickSystem,
            %{config: %{sink: :every_tick}}
          )
        ]
      )
    end
  end

  defmodule BadScheduled do
    @moduledoc false

    def manifest do
      AlchemyCore.TestFixtures.manifest(:bad_scheduled,
        registrations: [
          AlchemyCore.TestFixtures.registration(
            :scheduled_systems,
            :zero,
            :bad_scheduled,
            AlchemyCore.TestFixtures.TickSystem,
            %{every: 0}
          )
        ]
      )
    end
  end

  defmodule ScheduledNoHandler do
    @moduledoc false

    def manifest do
      AlchemyCore.TestFixtures.manifest(:scheduled_no_handler,
        registrations: [
          AlchemyCore.TestFixtures.registration(
            :scheduled_systems,
            :no_handler,
            :scheduled_no_handler,
            __MODULE__,
            %{every: 2}
          )
        ]
      )
    end
  end

  defmodule TickSystem do
    @moduledoc """
    A scheduled system for tick scheduler tests. Its config map selects the
    behaviour for each tick:

      * `pid` and `tag`: send `{:tick, tag, number, event}` to `pid` first.
      * `active`: an atomics ref; an overlapping call sends `{:overlap, tag}`.
      * `barrier`: wait on an `AlchemyCore.EventBusHelpers.start_barrier/0`.
      * `crash_on`: tick numbers on which the handler raises, or `:all`.
      * `emit_to`: emit a `:tick_entity_event` to that target.
      * `sink`: record the tick in `AlchemyCore.TestFixtures.TickSink`.
    """

    @behaviour Alchemy.EventHandler

    @impl true
    def handle_event(%{payload: %{number: number}} = event, config) when is_map(config) do
      if pid = config[:pid], do: send(pid, {:tick, config[:tag], number, event})
      if sink = config[:sink], do: AlchemyCore.TestFixtures.TickSink.record(sink, event)

      with_active(config[:active], config, fn ->
        if barrier = config[:barrier], do: wait_for_release(barrier)

        if crash?(Map.get(config, :crash_on, []), number) do
          raise "tick fixture crash on #{number}"
        end

        if target = config[:emit_to] do
          {:ok, _event} =
            AlchemyCore.EventBus.emit(%{
              type: :tick_entity_event,
              schema_version: 1,
              source: {:system, :tick_fixture},
              target: target,
              payload: %{from: :tick, n: number}
            })
        end

        :ok
      end)
    end

    defp crash?(:all, _number), do: true
    defp crash?(numbers, number), do: number in numbers

    defp with_active(nil, _config, fun), do: fun.()

    defp with_active(active, config, fun) do
      if :atomics.add_get(active, 1, 1) > 1, do: send(config[:pid], {:overlap, config[:tag]})

      try do
        fun.()
      after
        :atomics.sub(active, 1, 1)
      end
    end

    defp wait_for_release(barrier) do
      send(barrier, {:wait, self()})

      receive do
        {:released, ^barrier} -> :ok
      end
    end
  end

  defmodule TickSink do
    @moduledoc """
    A registered, node-local collector of ticks recorded by `TickSystem`,
    for peer-node tests without distribution.
    """

    use GenServer

    def start, do: GenServer.start(__MODULE__, [], name: __MODULE__)

    def record(sink, event) do
      case Process.whereis(__MODULE__) do
        nil -> :ok
        pid -> send(pid, {:record, sink, event.payload.number, event.target, event.type})
      end
    end

    @doc "Waits until `sink` has at least `count` ticks, then returns them in order."
    def await(sink, count, timeout),
      do: GenServer.call(__MODULE__, {:await, sink, count}, timeout)

    @impl true
    def init(_), do: {:ok, %{ticks: %{}, waiters: []}}

    @impl true
    def handle_info({:record, sink, number, target, type}, state) do
      ticks =
        Map.update(state.ticks, sink, [{number, target, type}], &(&1 ++ [{number, target, type}]))

      state = %{state | ticks: ticks}

      waiters =
        Enum.reject(state.waiters, fn {from, waited, count} ->
          list = Map.get(ticks, waited, [])

          if length(list) >= count do
            GenServer.reply(from, list)
            true
          else
            false
          end
        end)

      {:noreply, %{state | waiters: waiters}}
    end

    @impl true
    def handle_call({:await, sink, count}, from, state) do
      list = Map.get(state.ticks, sink, [])

      if length(list) >= count,
        do: {:reply, list, state},
        else: {:noreply, %{state | waiters: [{from, sink, count} | state.waiters]}}
    end
  end

  defmodule OldVersion do
    # The contract version published before :components existed. A literal,
    # never derived from Alchemy.Plugin.contract_version/0.
    def manifest, do: AlchemyCore.TestFixtures.manifest(:old_version, contract_version: 1)
  end

  defmodule EntityValid do
    alias AlchemyCore.ComponentFixtures.{Aura, Health}
    alias AlchemyCore.FixtureEntities.SpawnEntity
    alias AlchemyCore.TestFixtures, as: F

    @durable %{container: false, components: [:health], persistence: :durable, restart: {3, 5}}

    def durable_key, do: {:entity_valid, :durable_thing}
    def transient_key, do: {:entity_valid, :transient_thing}
    def durable_container_key, do: {:entity_valid, :durable_container}
    def durable_metadata, do: @durable

    def manifest do
      F.entity_type_plugin(:entity_valid, durable_key(), SpawnEntity, @durable, [
        F.registration(:entity_types, durable_container_key(), :entity_valid, SpawnEntity, %{
          container: true,
          persistence: :durable
        }),
        F.registration(:entity_types, transient_key(), :entity_valid, SpawnEntity, %{
          persistence: :transient
        }),
        F.component_registration(:entity_valid, :health, Health),
        F.component_registration(:entity_valid, :aura, Aura)
      ])
    end
  end

  defmodule EntityBadKey do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_key,
          :goblin,
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :transient}
        )
  end

  defmodule EntityBadName do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_name,
          {:entity_bad_name, "goblin"},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :transient}
        )
  end

  defmodule EntityWrongOwner do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_wrong_owner,
          {:someone_else, :goblin},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :transient}
        )
  end

  defmodule EntityNoCallbacks do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_no_callbacks,
          {:entity_no_callbacks, :hollow},
          AlchemyCore.FixtureEntities.MissingAll,
          %{persistence: :transient}
        )
  end

  defmodule EntityNonAtomModule do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_non_atom_module,
          {:entity_non_atom_module, :thing},
          "not_a_module",
          %{persistence: :transient}
        )
  end

  defmodule EntityMissingTerminate do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_missing_terminate,
          {:entity_missing_terminate, :partial},
          AlchemyCore.FixtureEntities.MissingTerminate,
          %{persistence: :transient}
        )
  end

  defmodule EntityBadMetadata do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_metadata,
          {:entity_bad_metadata, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :durable, bogus: true}
        )
  end

  defmodule EntityBadPersistence do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_persistence,
          {:entity_bad_persistence, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :forever}
        )
  end

  defmodule EntityNoPersistence do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_no_persistence,
          {:entity_no_persistence, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{container: false}
        )
  end

  defmodule EntityBadRestartNegative do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_restart_negative,
          {:entity_bad_restart_negative, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :transient, restart: {3, -1}}
        )
  end

  defmodule EntityBadRestartAtoms do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_restart_atoms,
          {:entity_bad_restart_atoms, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :transient, restart: {:a, :b}}
        )
  end

  defmodule EntityBadRestartInteger do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_bad_restart_integer,
          {:entity_bad_restart_integer, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :transient, restart: 3}
        )
  end

  defmodule EntityUnknownComponent do
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_unknown_component,
          {:entity_unknown_component, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :durable, components: [:unregistered_component]}
        )
  end

  defmodule EntityCrossRef do
    # Defaults to a component another plugin registers, without requiring it.
    def manifest,
      do:
        AlchemyCore.TestFixtures.entity_type_plugin(
          :entity_cross_ref,
          {:entity_cross_ref, :thing},
          AlchemyCore.FixtureEntities.SpawnEntity,
          %{persistence: :durable, components: [:focus]}
        )
  end

  defmodule ComponentProvider do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_provider,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_provider,
              :focus,
              AlchemyCore.ComponentFixtures.Focus
            )
          ]
        )
  end

  defmodule ComponentNoCallbacks do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_no_callbacks,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_no_callbacks,
              :hollow,
              AlchemyCore.FixtureEntities.MissingAll
            )
          ]
        )
  end

  defmodule ComponentNonAtomModule do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_non_atom_module,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_non_atom_module,
              :hollow,
              "not_a_module"
            )
          ]
        )
  end

  defmodule ComponentKeyMismatch do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_key_mismatch,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_key_mismatch,
              :not_health,
              AlchemyCore.ComponentFixtures.Health
            )
          ]
        )
  end

  defmodule ComponentRaising do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_raising,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_raising,
              :raising,
              AlchemyCore.FixtureEntities.RaisingComponent
            )
          ]
        )
  end

  defmodule ComponentDupA do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_dup_a,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_dup_a,
              :health,
              AlchemyCore.ComponentFixtures.Health
            )
          ]
        )
  end

  defmodule ComponentDupB do
    def manifest,
      do:
        AlchemyCore.TestFixtures.manifest(:component_dup_b,
          registrations: [
            AlchemyCore.TestFixtures.component_registration(
              :component_dup_b,
              :health,
              AlchemyCore.ComponentFixtures.Health
            )
          ]
        )
  end

  defmodule MigA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:mig_a,
        migrations: Path.expand("../fixtures/migrations/mig_a", __DIR__)
      )
    end
  end

  defmodule MigB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:mig_b,
        requires: [:mig_a],
        migrations: Path.expand("../fixtures/migrations/mig_b", __DIR__)
      )
    end
  end

  defmodule MigC do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:mig_c,
        migrations: Path.expand("../fixtures/migrations/mig_c", __DIR__)
      )
    end
  end

  defmodule CollideA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:collide_a,
        migrations: Path.expand("../fixtures/migrations/collide_a", __DIR__)
      )
    end
  end

  defmodule CollideB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:collide_b,
        migrations: Path.expand("../fixtures/migrations/collide_b", __DIR__)
      )
    end
  end

  defmodule RbA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:rb_a,
        migrations: Path.expand("../fixtures/migrations/rb_a", __DIR__)
      )
    end
  end

  defmodule RbB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:rb_b,
        requires: [:rb_a],
        migrations: Path.expand("../fixtures/migrations/rb_b", __DIR__)
      )
    end
  end

  defmodule SameNameA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:same_name_a,
        migrations: Path.expand("../fixtures/migrations/same_name_a", __DIR__)
      )
    end
  end

  defmodule SameNameB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:same_name_b,
        migrations: Path.expand("../fixtures/migrations/same_name_b", __DIR__)
      )
    end
  end

  defmodule EntityLifecycle do
    alias AlchemyCore.ComponentFixtures.{Aura, Focus, Health, Poison}

    alias AlchemyCore.FixtureEntities.{
      BootFailingEntity,
      DurableContainerEntity,
      DurableMutableEntity,
      DurableRestartStormEntity,
      ReadyProbeEntity
    }

    alias AlchemyCore.TestFixtures, as: F

    def actor_key, do: {:entity_lifecycle, :actor}
    def container_key, do: {:entity_lifecycle, :container}
    def storm_key, do: {:entity_lifecycle, :storm}
    def boot_fail_key, do: {:entity_lifecycle, :boot_fail}
    def probe_container_key, do: {:entity_lifecycle, :probe_container}
    def probe_item_key, do: {:entity_lifecycle, :probe_item}

    def manifest do
      F.manifest(:entity_lifecycle,
        registrations: [
          F.registration(:entity_types, actor_key(), :entity_lifecycle, DurableMutableEntity, %{
            container: false,
            components: [:health],
            persistence: :durable,
            restart: {3, 5}
          }),
          F.registration(
            :entity_types,
            container_key(),
            :entity_lifecycle,
            DurableContainerEntity,
            %{container: true, persistence: :durable, restart: {3, 5}}
          ),
          F.registration(
            :entity_types,
            storm_key(),
            :entity_lifecycle,
            DurableRestartStormEntity,
            %{persistence: :durable, restart: {1, 60}}
          ),
          F.registration(
            :entity_types,
            boot_fail_key(),
            :entity_lifecycle,
            BootFailingEntity,
            %{persistence: :durable}
          ),
          F.registration(
            :entity_types,
            probe_container_key(),
            :entity_lifecycle,
            ReadyProbeEntity,
            %{container: true, persistence: :durable}
          ),
          F.registration(
            :entity_types,
            probe_item_key(),
            :entity_lifecycle,
            ReadyProbeEntity,
            %{persistence: :durable}
          ),
          F.component_registration(:entity_lifecycle, :health, Health),
          F.component_registration(:entity_lifecycle, :focus, Focus),
          F.component_registration(:entity_lifecycle, :aura, Aura),
          F.component_registration(:entity_lifecycle, :poison, Poison)
        ]
      )
    end
  end

  defmodule DataPackageSnapshot do
    @moduledoc false
    def snapshot(_arg), do: :ok
  end

  defmodule PkgA do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_a,
        registrations: [AlchemyCore.TestFixtures.data_package(:pkg_a, "Room")]
      )
    end
  end

  defmodule PkgB do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_b,
        registrations: [AlchemyCore.TestFixtures.data_package(:pkg_b, "Room")]
      )
    end
  end

  defmodule PkgSame do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_same,
        registrations: [
          AlchemyCore.TestFixtures.data_package(:pkg_same, "Room"),
          AlchemyCore.TestFixtures.data_package(:pkg_same, "Room")
        ]
      )
    end
  end

  defmodule PkgCase do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_case,
        registrations: [
          AlchemyCore.TestFixtures.data_package(:pkg_case, "Room"),
          AlchemyCore.TestFixtures.data_package(:pkg_case, "room")
        ]
      )
    end
  end

  defmodule PkgLower do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_lower,
        registrations: [AlchemyCore.TestFixtures.data_package(:pkg_lower, "room")]
      )
    end
  end

  defmodule PkgInvalidName do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_invalid_name,
        registrations: [AlchemyCore.TestFixtures.data_package(:pkg_invalid_name, "Röom")]
      )
    end
  end

  defmodule PkgInvalidSegment do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_invalid_segment,
        registrations: [AlchemyCore.TestFixtures.data_package(:pkg_invalid_segment, "Room.")]
      )
    end
  end

  defmodule PkgInvalidVersion do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_invalid_version,
        registrations: [
          AlchemyCore.TestFixtures.data_package(:pkg_invalid_version, "Room", version: 0)
        ]
      )
    end
  end

  defmodule PkgInvalidSnapshot do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_invalid_snapshot,
        registrations: [
          AlchemyCore.TestFixtures.data_package(:pkg_invalid_snapshot, "Room", snapshot: :bad)
        ]
      )
    end
  end

  defmodule PkgValid do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_valid,
        registrations: [AlchemyCore.TestFixtures.data_package(:pkg_valid, "Room")]
      )
    end
  end

  defmodule PkgInvalidKey do
    def manifest do
      registration = AlchemyCore.TestFixtures.data_package(:pkg_invalid_key, "Room")

      AlchemyCore.TestFixtures.manifest(:pkg_invalid_key,
        registrations: [%{registration | key: {:pkg_invalid_key, "Other"}}]
      )
    end
  end

  defmodule PkgOwnerMismatch do
    def manifest do
      registration = AlchemyCore.TestFixtures.data_package(:pkg_owner_mismatch, "Room")

      AlchemyCore.TestFixtures.manifest(:pkg_owner_mismatch,
        registrations: [%{registration | metadata: %{registration.metadata | owner: :other}}]
      )
    end
  end

  defmodule PkgUnknownMetadata do
    def manifest do
      registration = AlchemyCore.TestFixtures.data_package(:pkg_unknown_metadata, "Room")

      AlchemyCore.TestFixtures.manifest(:pkg_unknown_metadata,
        registrations: [%{registration | metadata: Map.put(registration.metadata, :extra, true)}]
      )
    end
  end

  defmodule PkgSnapshotNotExported do
    def manifest do
      AlchemyCore.TestFixtures.manifest(:pkg_snapshot_not_exported,
        registrations: [
          AlchemyCore.TestFixtures.data_package(:pkg_snapshot_not_exported, "Room",
            snapshot: {AlchemyCore.TestFixtures.DataPackageSnapshot, :missing}
          )
        ]
      )
    end
  end

  defmodule PkgInvalidMetadata do
    def manifest do
      registration = AlchemyCore.TestFixtures.data_package(:pkg_invalid_metadata, "Room")

      AlchemyCore.TestFixtures.manifest(:pkg_invalid_metadata,
        registrations: [%{registration | metadata: :bad}]
      )
    end
  end
end

defmodule AlchemyCore.TestFixtures.FailingWorker do
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, [])

  @impl true
  def init(_state), do: {:stop, :fixture_initial_failure}
end

defmodule AlchemyCore.TestFixtures.CrashWorker do
  use GenServer

  def start_link(_opts), do: GenServer.start_link(__MODULE__, [])

  @impl true
  def init(state) do
    if Application.get_env(:alchemy_core, :crash_fixture, false) do
      {:ok, state, {:continue, :crash}}
    else
      {:ok, state}
    end
  end

  @impl true
  def handle_continue(:crash, _state), do: raise("fixture worker crash")

  @impl true
  def handle_info(:crash, state), do: {:noreply, state, {:continue, :crash}}
end
