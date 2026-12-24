defmodule Square.Repo.Migrations.Appointments do
  use Ecto.Migration

  def change do
    create table(:visit_requests) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :enquiry_id,
          references(:enquiries,
            with: [agency_id: :agency_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :booking_id, :bigint
      add :starts_at, :utc_datetime, null: false
      add :token_hash, :binary, null: false
      add :expires_at, :utc_datetime, null: false
      add :cancelled_at, :utc_datetime
    end

    create unique_index(:bookings, [:agency_id, :id])

    execute "ALTER TABLE visit_requests ADD CONSTRAINT visit_requests_booking_fk FOREIGN KEY (agency_id, booking_id) REFERENCES bookings(agency_id, id) ON DELETE CASCADE",
            "ALTER TABLE visit_requests DROP CONSTRAINT visit_requests_booking_fk"

    create unique_index(:visit_requests, [:agency_id, :enquiry_id])
    create unique_index(:visit_requests, [:token_hash])

    create table(:calendar_feeds) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :actor_id,
          references(:actors,
            with: [agency_id: :agency_id],
            match: :full,
            on_delete: :delete_all
          ),
          null: false

      add :token_hash, :binary, null: false
      add :expires_at, :utc_datetime, null: false
      add :role, :string, null: false
    end

    create unique_index(:calendar_feeds, [:agency_id, :actor_id])
    create unique_index(:calendar_feeds, [:token_hash])
  end
end
