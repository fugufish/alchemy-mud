defmodule AlchemyCalendar.Repo.Migrations.CreateWorldClocks do
  use Ecto.Migration

  def change do
    create table(:world_clocks) do
      # The composite key (world_id, revision) must name an existing calendar revision.
      add(
        :world_id,
        references(:calendar_revisions,
          column: :world_id,
          type: :text,
          with: [revision: :revision],
          on_delete: :nothing
        ),
        null: false
      )

      add(:revision, :integer, null: false)

      add(:instant_minutes, :bigint, null: false)
      add(:remainder_numerator, :bigint, null: false)
      add(:remainder_denominator, :bigint, null: false)
      add(:anchor_utc, :utc_datetime_usec, null: false)

      add(:epoch_year, :integer, null: false)
      add(:rate_numerator, :bigint, null: false)
      add(:rate_denominator, :bigint, null: false)
      add(:paused, :boolean, null: false)

      timestamps(type: :utc_datetime_usec)
    end

    create(unique_index(:world_clocks, [:world_id]))

    create(
      constraint(:world_clocks, :world_clocks_instant_minutes_check,
        check: "instant_minutes >= 0"
      )
    )

    create(
      constraint(:world_clocks, :world_clocks_remainder_check,
        check: "remainder_numerator >= 0 AND remainder_numerator < remainder_denominator"
      )
    )

    create(
      constraint(:world_clocks, :world_clocks_remainder_denominator_check,
        check: "remainder_denominator > 0"
      )
    )

    create(constraint(:world_clocks, :world_clocks_revision_check, check: "revision > 0"))
    create(constraint(:world_clocks, :world_clocks_epoch_year_check, check: "epoch_year > 0"))

    create(
      constraint(:world_clocks, :world_clocks_rate_numerator_check, check: "rate_numerator > 0")
    )

    create(
      constraint(:world_clocks, :world_clocks_rate_denominator_check,
        check: "rate_denominator > 0"
      )
    )
  end
end
