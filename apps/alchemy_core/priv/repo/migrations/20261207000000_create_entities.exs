defmodule Alchemy.Repo.Migrations.CreateEntities do
  use Ecto.Migration

  def change do
    create table(:entities, primary_key: false) do
      add(:id, :uuid, primary_key: true, null: false)
      add(:type, :text, null: false)
      add(:parent_id, references(:entities, type: :uuid, on_delete: :nothing))
      add(:owner_plugin, :text)
      add(:lock_version, :integer, null: false, default: 0)
      add(:quarantined_at, :timestamptz)
    end

    create table(:entity_components, primary_key: false) do
      add(:entity_id, references(:entities, type: :uuid, on_delete: :delete_all),
        primary_key: true,
        null: false
      )

      add(:key, :text, primary_key: true, null: false)
      add(:schema_version, :integer, null: false)
      add(:data, :map, null: false)
      add(:updated_at, :timestamptz, null: false)
    end
  end
end
