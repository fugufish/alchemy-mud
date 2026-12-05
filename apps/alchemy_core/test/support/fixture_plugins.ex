defmodule AlchemyCore.TestFixtures do
  @moduledoc false

  @modules %{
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
    same_name_b: AlchemyCore.TestFixtures.SameNameB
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

  def event_registration(owner, key, metadata) when is_map(metadata) do
    registration(:event_handlers, key, owner, __MODULE__.EventHandler, metadata)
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
    def manifest do
      registrations = [
        AlchemyCore.TestFixtures.registration(
          :protocol_handlers,
          :protocol,
          :all_types,
          __MODULE__
        ),
        AlchemyCore.TestFixtures.registration(:entity_types, :entity, :all_types, __MODULE__),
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

    def handle_event(_event, _config), do: :ok
  end

  defmodule Unlisted do
    def manifest do
      registrations =
        for type <- [
              :protocol_handlers,
              :entity_types,
              :commands,
              :rulesets,
              :event_handlers,
              :scheduled_systems
            ],
            do: AlchemyCore.TestFixtures.registration(type, :unlisted, :unlisted, __MODULE__)

      AlchemyCore.TestFixtures.manifest(:unlisted, registrations: registrations)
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
