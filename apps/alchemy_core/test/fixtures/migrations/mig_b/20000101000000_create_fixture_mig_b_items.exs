defmodule AlchemyCore.TestFixtures.Migrations.CreateFixtureMigBItems do
  use Ecto.Migration

  def change do
    # References mig_a's table so this migration fails if it runs first.
    create table(:fixture_mig_b_items) do
      add(:mig_a_item_id, references(:fixture_mig_a_items), null: false)
    end
  end
end
