defmodule AlchemyCore.RollFixtures do
  @moduledoc false

  import Ecto.Query

  alias Alchemy.Entity.Components
  alias AlchemyCore.ComponentFixtures.Health

  @action AlchemyCore.Action
  @dice Alchemy.Dice
  @rng Alchemy.Dice.Rng
  @resolution Alchemy.Ruleset.Resolution

  @audit_columns [
    {:id, "id::text"},
    {:idempotency_key, "idempotency_key"},
    {:action_id, "action_id::text"},
    {:actor_id, "actor_id"},
    {:apply_to_id, "apply_to_id"},
    {:ruleset_id, "ruleset_id"},
    {:ruleset_version, "ruleset_version"},
    {:content_version, "content_version"},
    {:action_kind, "action_kind"},
    {:action_kind_version, "action_kind_version"},
    {:rng_algorithm, "rng_algorithm"},
    {:rng_version, "rng_version"},
    {:seed, "seed"},
    {:trace, "trace"},
    {:outcome, "outcome"},
    {:resolution, "resolution"},
    {:replay_input, "replay_input"},
    {:status, "status"},
    {:dispatch_attempts, "dispatch_attempts"},
    {:dispatched_at, "dispatched_at"},
    {:last_error, "last_error"},
    {:applied_at, "applied_at"},
    {:inserted_at, "inserted_at"},
    {:updated_at, "updated_at"}
  ]

  def initial_hp, do: 1
  def applied_hp, do: 6
  def initial_components, do: %{health: %{hp: initial_hp()}}
  def applied_components, do: %{health: %{hp: applied_hp()}}

  def kat1_seed, do: <<1::little-64, 2::little-64, 3::little-64, 4::little-64>>
  def kat1_draws, do: [11_520, 0, 1_509_978_240, 1_215_971_899_390_074_240]

  def kat2_seed, do: :binary.list_to_bin(Enum.to_list(0..31))

  def kat2_draws do
    [
      13_557_399_450_712_487_245,
      2_706_373_525_000_986_293,
      88_962_455_226_424_365,
      6_983_253_530_562_599_197
    ]
  end

  def kat2_state do
    {6_855_048_917_700_326_174, 1_545_119_199_433_181_481, 8_654_012_874_410_023_483,
     13_566_507_328_401_951_058}
  end

  def fixed_seed, do: kat2_seed()

  def kat3_request do
    %{
      groups: [
        %{count: 2, sides: 6, explode: true, advantage: 1},
        %{count: 1, sides: 20}
      ],
      modifiers: [%{source: :bonus, value: 3}],
      target: 15,
      context: %{
        ruleset_version: 1,
        action_id: "00000000-0000-0000-0000-000000000001",
        actor_id: "actor-1"
      }
    }
  end

  def kat3_next_state do
    {17_732_555_862_507_795_301, 3_623_816_369_519_206_412, 11_261_338_571_069_188_389,
     4_350_933_251_529_279}
  end

  def kat3_trace do
    %{
      ruleset_version: 1,
      action_id: "00000000-0000-0000-0000-000000000001",
      actor_id: "actor-1",
      rng: %{algorithm: :xoshiro256ss, version: 1, seed: kat2_seed()},
      groups: [
        %{
          sides: 6,
          count: 2,
          advantage: %{choice: :advantage, extra: 1},
          dice: [
            %{faces: [2], value: 2, kept: true},
            %{faces: [6, 4], value: 10, kept: true},
            %{faces: [2], value: 2, kept: false}
          ]
        },
        %{
          sides: 20,
          count: 1,
          advantage: %{choice: :none, extra: 0},
          dice: [%{faces: [6], value: 6, kept: true}]
        }
      ],
      explosions: [%{group: 0, die: 1, face: 4}],
      modifiers: [%{source: :bonus, value: 3}],
      running_totals: [
        %{step: {:die, 0, 0}, value: 2, total: 2},
        %{step: {:die, 0, 1}, value: 10, total: 12},
        %{step: {:die, 1, 0}, value: 6, total: 18},
        %{step: {:modifier, 0}, value: 3, total: 21}
      ],
      total: 21,
      target: 15,
      outcome: :success
    }
  end

  def rng_new, do: apply(@rng, :new, [])
  def rng_seed(bytes), do: apply(@rng, :seed, [bytes])
  def rng_next64(rng), do: apply(@rng, :next64, [rng])
  def rng_current, do: apply(@rng, :current, [])
  def rng_describe(rng), do: apply(@rng, :describe, [rng])
  def dice_roll(request, rng), do: apply(@dice, :roll, [request, rng])
  def max_explosions, do: apply(@dice, :max_explosions, [])

  def take_next(rng, n) when is_integer(n) and n > 0 do
    Enum.map_reduce(1..n, rng, fn _, rng ->
      {value, next} = rng_next64(rng)
      {value, next}
    end)
  end

  def plain(%_{} = value), do: value |> Map.from_struct() |> plain()

  def plain(value) when is_map(value),
    do: Map.new(value, fn {key, inner} -> {key, plain(inner)} end)

  def plain(value) when is_list(value), do: Enum.map(value, &plain/1)
  def plain(value), do: value

  @doc "An intent whose actor is the entity that applies the outcome."
  def intent(actor_id) when is_binary(actor_id) do
    %{
      action: %{id: :strike, version: 1},
      effects: [],
      ruleset_id: :stub,
      ruleset_version: 1,
      content_version: 1,
      actor: actor_id
    }
  end

  def snapshot(marker), do: %{marker: marker, captured: true}

  def idempotency_key do
    "t104-" <> Integer.to_string(System.unique_integer([:positive]))
  end

  def change_request do
    %{op: :put, component: Health, data: %{hp: applied_hp()}}
  end

  def resolve(resolver, intent, snapshot, roll_context) do
    send(self(), {:roll_fixture_resolve, resolver, intent, snapshot})

    request = %{
      groups: [%{count: 1, sides: 6}],
      modifiers: [],
      target: 1,
      context: %{
        ruleset_version: Map.fetch!(roll_context, :ruleset_version),
        action_id: Map.fetch!(roll_context, :action_id),
        actor_id: Map.fetch!(roll_context, :actor_id)
      }
    }

    case dice_roll(request, Map.fetch!(roll_context, :rng)) do
      {:error, reason} ->
        {:error, reason}

      {roll, _next, trace} ->
        outcome = %{total: Map.fetch!(roll, :total), outcome: Map.fetch!(roll, :outcome)}

        {:ok,
         struct(@resolution,
           outcome: outcome,
           change_requests: [change_request()],
           events: [],
           traces: [trace]
         )}
    end
  end

  def attach_entity!(test_pid \\ self()) do
    id = AlchemyCore.Entity.Id.generate()
    AlchemyCore.EntityHelpers.attach!(id, __MODULE__.Entity, %{test_pid: test_pid})
    id
  end

  def entity_view(id) do
    pid = AlchemyCore.EntitySupervisor.whereis(id)
    %{components: components, applications: applications} = :sys.get_state(pid).entity_state

    %{
      applications: applications,
      components: Components.state(components)
    }
  end

  def perform(intent, snapshot, key, opts \\ []) do
    opts =
      opts
      |> Keyword.put(:idempotency_key, key)
      |> Keyword.put_new(:resolver, __MODULE__.StubResolver)
      |> Keyword.put_new(:repo, Alchemy.Repo)

    apply(@action, :perform, [intent, snapshot, opts])
  end

  def apply_action(key, opts \\ []) do
    opts = Keyword.put_new(opts, :repo, Alchemy.Repo)
    apply(@action, :apply, [key, opts])
  end

  def replay(key, opts \\ []) do
    opts =
      opts
      |> Keyword.put_new(:resolver, __MODULE__.StubResolver)
      |> Keyword.put_new(:repo, Alchemy.Repo)

    apply(@action, :replay, [key, opts])
  end

  def audit_table? do
    %{rows: [[present]]} =
      Alchemy.Repo.query!("SELECT to_regclass('public.action_audits') IS NOT NULL", [])

    present
  end

  def force_insert_fault! do
    Alchemy.Repo.query!(
      "ALTER TABLE action_audits ADD CONSTRAINT t104_force_fail CHECK (false) NOT VALID"
    )

    :ok
  end

  def count_audits(key) do
    %{rows: [[count]]} =
      Alchemy.Repo.query!("SELECT count(*) FROM action_audits WHERE idempotency_key = $1", [key])

    count
  end

  def fetch_audit(key) when is_binary(key) do
    columns = Enum.map_join(@audit_columns, ", ", fn {_name, sql} -> sql end)

    %{rows: rows} =
      Alchemy.Repo.query!("SELECT #{columns} FROM action_audits WHERE idempotency_key = $1", [key])

    case rows do
      [] ->
        nil

      [row] ->
        @audit_columns |> Enum.map(&elem(&1, 0)) |> Enum.zip(row) |> Map.new()

      other ->
        raise "expected one action_audits row for #{inspect(key)}, got #{length(other)}"
    end
  end

  def fetch_audit!(key) do
    fetch_audit(key) || raise "no action_audits row for #{inspect(key)}"
  end

  def update_audit!(key, changes) when is_list(changes) do
    query = from(row in "action_audits", where: row.idempotency_key == ^key)
    {count, _} = Alchemy.Repo.update_all(query, set: changes)
    count
  end

  def decode_replay_input(bin) when is_binary(bin) do
    :erlang.binary_to_term(bin, [:safe])
  end

  defmodule StubResolver do
    @moduledoc false

    def resolve(intent, snapshot, roll_context) do
      AlchemyCore.RollFixtures.resolve(__MODULE__, intent, snapshot, roll_context)
    end

    def active_version do
      {:ok, %{ruleset_id: :stub, ruleset_version: 1, content_version: 1}}
    end
  end

  defmodule MismatchedResolver do
    @moduledoc false

    def resolve(intent, snapshot, roll_context) do
      AlchemyCore.RollFixtures.resolve(__MODULE__, intent, snapshot, roll_context)
    end

    def active_version do
      {:ok, %{ruleset_id: :stub, ruleset_version: 2, content_version: 1}}
    end
  end

  defmodule Entity do
    @moduledoc false

    alias Alchemy.Entity.Components
    alias AlchemyCore.ComponentFixtures.Health

    def init(%{test_pid: test_pid} = data) do
      components =
        Map.get_lazy(data, :components, fn ->
          {:ok, seeded} = Components.put(Components.new(), Health, %{hp: 1})
          seeded
        end)

      {:ok, %{test_pid: test_pid, components: components, applications: 0}}
    end

    def handle_event(%{type: :action_apply, payload: payload}, state) do
      components =
        Enum.reduce(payload.change_requests, state.components, fn request, components ->
          {:ok, updated} = apply_request(components, request)
          updated
        end)

      send(state.test_pid, {:applied, payload.idempotency_key})
      {:ok, :ok, %{state | components: components, applications: state.applications + 1}}
    end

    def handle_event(_event, state), do: {:ok, :ok, state}

    def terminate(_reason, _state), do: :ok

    defp apply_request(components, %{op: :put, component: module, data: data}) do
      Components.put(components, module, data)
    end
  end
end
