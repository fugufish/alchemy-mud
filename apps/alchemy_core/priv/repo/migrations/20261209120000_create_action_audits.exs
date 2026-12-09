defmodule Alchemy.Repo.Migrations.CreateActionAudits do
  use Ecto.Migration

  def change do
    create table(:action_audits, primary_key: false) do
      add(:id, :uuid, primary_key: true, null: false)
      add(:idempotency_key, :text, null: false)
      add(:action_id, :uuid, null: false)
      add(:actor_id, :text, null: false)
      add(:apply_to_id, :text, null: false)
      add(:ruleset_id, :text, null: false)
      add(:ruleset_version, :integer, null: false)
      add(:content_version, :integer, null: false)
      add(:action_kind, :text, null: false)
      add(:action_kind_version, :integer, null: false)
      add(:rng_algorithm, :text, null: false)
      add(:rng_version, :integer, null: false)
      add(:seed, :bytea, null: false)
      add(:trace, :map, null: false)
      add(:outcome, :map, null: false)
      add(:resolution, :bytea, null: false)
      add(:replay_input, :bytea, null: false)
      add(:status, :text, null: false, default: "unapplied")
      add(:dispatch_attempts, :integer, null: false, default: 0)
      add(:dispatched_at, :timestamptz)
      add(:last_error, :text)
      add(:applied_at, :timestamptz)

      timestamps(type: :timestamptz)
    end

    create(unique_index(:action_audits, [:idempotency_key]))
    create(unique_index(:action_audits, [:action_id]))
    create(index(:action_audits, [:inserted_at], where: "status = 'unapplied'"))

    create(
      constraint(:action_audits, :action_audits_status_check,
        check: "status IN ('unapplied', 'applied')"
      )
    )
  end
end
