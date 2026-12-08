defmodule AlchemyCalendar.Repo.Migrations.CreateCalendarRevisions do
  use Ecto.Migration

  def change do
    create table(:calendar_revisions) do
      add(:world_id, :text, null: false)
      add(:revision, :integer, null: false)

      add(:hours_per_day, :integer, null: false)
      add(:minutes_per_hour, :integer, null: false)

      add(:month_names, {:array, :text}, null: false)
      add(:month_days, {:array, :integer}, null: false)
      add(:weekdays, {:array, :text}, null: false)

      # Empty-array default. Only season and holiday columns have one.
      add(:season_names, {:array, :text}, null: false, default: fragment("'{}'"))
      add(:season_start_days, {:array, :integer}, null: false, default: fragment("'{}'"))
      add(:season_end_days, {:array, :integer}, null: false, default: fragment("'{}'"))

      add(:holiday_names, {:array, :text}, null: false, default: fragment("'{}'"))
      add(:holiday_months, {:array, :integer}, null: false, default: fragment("'{}'"))
      add(:holiday_days, {:array, :integer}, null: false, default: fragment("'{}'"))

      add(:dawn_start, :integer, null: false)
      add(:day_start, :integer, null: false)
      add(:dusk_start, :integer, null: false)
      add(:night_start, :integer, null: false)

      add(:used_at, :utc_datetime_usec)

      timestamps(type: :utc_datetime_usec)
    end

    create(
      constraint(:calendar_revisions, :calendar_revisions_hours_per_day_check,
        check: "hours_per_day > 0"
      )
    )

    create(
      constraint(:calendar_revisions, :calendar_revisions_minutes_per_hour_check,
        check: "minutes_per_hour > 0"
      )
    )

    create(
      constraint(:calendar_revisions, :calendar_revisions_revision_check, check: "revision > 0")
    )

    create(
      unique_index(:calendar_revisions, [:world_id, :revision],
        name: :calendar_revisions_world_id_revision_index
      )
    )
  end
end
