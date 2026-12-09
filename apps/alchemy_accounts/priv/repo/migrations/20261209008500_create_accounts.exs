defmodule AlchemyAccounts.Repo.Migrations.CreateAccounts do
  use Ecto.Migration

  def change do
    create table(:accounts, primary_key: false) do
      add(:id, :uuid, primary_key: true, null: false)
      add(:name, :text, null: false)
      add(:email, :text, null: true)
      add(:password_hash, :text, null: false)

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create(unique_index(:accounts, [:name], name: :accounts_name_index))

    create(
      unique_index(:accounts, [:email],
        name: :accounts_email_index,
        where: "email IS NOT NULL"
      )
    )

    # Backs up the changeset's canonical-name validation.
    create(
      constraint(:accounts, :accounts_name_format, check: "name ~ '^[a-z0-9_]{3,20}$'")
    )
  end
end
