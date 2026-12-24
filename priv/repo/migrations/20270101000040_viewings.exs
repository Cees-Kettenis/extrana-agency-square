defmodule Square.Repo.Migrations.Viewings do
  use Ecto.Migration

  def change do
    create table(:bookings) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :enquiry_id, :bigint, null: false
      add :contact_id, :bigint, null: false
      add :property_id, :bigint, null: false
      add :space_id, :bigint, null: false
      add :starts_at, :utc_datetime, null: false
      add :ends_at, :utc_datetime, null: false
      add :available_from, :time, null: false
      add :available_until, :time, null: false
      add :meeting_location, :text, null: false
      add :private_notes, :text, null: false, default: ""
      add :status, :text, null: false
      add :revision, :integer, null: false, default: 1
      add :confirmed_at, :utc_datetime
      add :feedback, :text, null: false, default: ""
      add :follow_up, :date
    end

    execute("ALTER SEQUENCE bookings_id_seq RESTART WITH 10000", "SELECT 1")
    create index(:bookings, [:agency_id, :starts_at])
    create index(:bookings, [:agency_id, :enquiry_id])

    create constraint(:bookings, :valid_range,
             check: "ends_at > starts_at AND available_until > available_from"
           )

    create constraint(:bookings, :known_status,
             check:
               "status IN ('proposed','confirmed','rescheduled','cancelled','completed','no_show')"
           )

    # Built-in range operators avoid needing a btree_gist extension. The context
    # additionally locks the agency to account for rooms within a whole property.
    for key <- ~w(agent_id contact_id space_id) do
      create constraint(:bookings, "bookings_#{key}_conflict",
               exclude:
                 "gist (int8range(#{key}, #{key}, '[]') WITH &&, tsrange(starts_at, ends_at, '[)') WITH &&) WHERE (status IN ('proposed','confirmed','rescheduled'))"
             )
    end
  end
end
