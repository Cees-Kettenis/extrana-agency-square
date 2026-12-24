defmodule Square.Repo.Migrations.Tools do
  use Ecto.Migration

  def change do
    create table(:staff_cover) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :cover_id, :bigint, null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      add :cancelled_at, :utc_datetime
    end

    for field <- ~w(agent_id cover_id) do
      execute """
              ALTER TABLE staff_cover ADD CONSTRAINT staff_cover_#{field}_fk
              FOREIGN KEY (agency_id, #{field}) REFERENCES actors(agency_id, id)
              DEFERRABLE INITIALLY DEFERRED
              """,
              "ALTER TABLE staff_cover DROP CONSTRAINT staff_cover_#{field}_fk"
    end

    create index(:staff_cover, [:agency_id, :ends_on])

    create constraint(:staff_cover, :valid_cover,
             check: "agent_id <> cover_id AND ends_on >= starts_on"
           )

    create constraint(:staff_cover, :distinct_leave,
             exclude:
               "gist (int8range(agent_id,agent_id,'[]') WITH &&, daterange(starts_on, ends_on, '[]') WITH &&) WHERE (cancelled_at IS NULL)"
           )
  end
end
