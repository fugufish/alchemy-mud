defmodule AlchemyCore.TestFixtures.SameNameB.Migrations.CreateItems do
  use Ecto.Migration

  def change do
    create table(:fixture_same_name_b_items) do
    end
  end
end
