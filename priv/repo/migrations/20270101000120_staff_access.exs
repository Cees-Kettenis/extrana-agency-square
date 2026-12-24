defmodule Square.Repo.Migrations.StaffAccess do
  use Ecto.Migration

  def change do
    # Fixtures use explicit, stable identifiers.
    execute "SELECT setval('actors_id_seq', GREATEST(10000, COALESCE(MAX(id), 0) + 1), false) FROM actors",
            "SELECT 1"

    alter table(:agencies) do
      add :demo, :boolean, default: false, null: false
    end

    execute "UPDATE agencies SET demo = true WHERE id = 1 AND name = 'Straits Realty'", "SELECT 1"

    alter table(:actors) do
      add :email, :text
      add :status, :text, null: false, default: "active"
      add :password_hash, :binary
      add :setup_hash, :binary
      add :setup_until, :utc_datetime
      add :last_login, :utc_datetime
      add :failures, :integer, null: false, default: 0
      add :locked_until, :utc_datetime
    end

    create constraint(:actors, :valid_staff_role, check: "role IN ('manager','agent')")

    create constraint(:actors, :valid_staff_status,
             check: "status IN ('active','invited','disabled')"
           )

    create unique_index(:actors, [:agency_id, :email])

    create table(:staff_sessions, primary_key: false) do
      add :digest, :binary, primary_key: true
      add :actor_id, references(:actors, on_delete: :delete_all), null: false
      add :expires_at, :utc_datetime, null: false
    end

    create index(:staff_sessions, [:actor_id])
  end
end
