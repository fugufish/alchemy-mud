defmodule AlchemyCore.TestFixtures.SameNameA.Migrations.CreateItems do
  use Ecto.Migration

  def change do
    create table(:fixture_same_name_a_items) do
    end
  end
end
