defmodule Alchemy.Repo.Migrations.CreateNotifierQueue do
  use Ecto.Migration

  def change do
    create table(:notifier_routes, primary_key: false) do
      add(:route_key, :text, primary_key: true)
      add(:last_sequence, :bigint, null: false, default: 0)
    end

    create table(:notifier_messages, primary_key: false) do
      add(:id, :text, primary_key: true)
      add(:direction, :text, null: false)
      add(:route_key, references(:notifier_routes, column: :route_key, type: :text), null: false)
      add(:sequence, :bigint, null: false)
      add(:message_type, :text, null: false)
      add(:payload, :map, null: false)
      add(:schema_version, :integer, null: false)
      add(:session_id, :text)
      add(:session_incarnation, :text)
      add(:state, :text, null: false, default: "pending")
      add(:available_at, :timestamptz, null: false)
      add(:lease_expires_at, :timestamptz)
      add(:expires_at, :timestamptz)
      add(:lease_owner, :uuid)
      add(:attempts, :integer, null: false, default: 0)
      add(:postponements, :integer, null: false, default: 0)
      add(:failure_count, :integer, null: false, default: 0)
      add(:last_error, :text)
      add(:inserted_at, :timestamptz, null: false)
      add(:updated_at, :timestamptz, null: false)
    end

    create(unique_index(:notifier_messages, [:route_key, :sequence]))
    create(index(:notifier_messages, [:available_at], where: "state = 'pending'"))

    create(index(:notifier_messages, [:lease_expires_at], where: "state = 'leased'"))
    create(index(:notifier_messages, [:expires_at], where: "state IN ('pending', 'leased')"))

    create(
      constraint(:notifier_messages, :notifier_messages_id_format_check,
        check: "id ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'"
      )
    )

    create(
      constraint(:notifier_messages, :notifier_messages_state_check,
        check: "state IN ('pending', 'leased', 'acked', 'dead_letter', 'expired')"
      )
    )
  end
end
