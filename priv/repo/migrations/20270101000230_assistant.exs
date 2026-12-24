defmodule Square.Repo.Migrations.Assistant do
  use Ecto.Migration

  def change do
    create table(:assistant_drafts) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :actor_id, :bigint, null: false
      add :record_id, :bigint, null: false
      add :tool, :string, null: false
      add :language, :string, null: false
      add :fields, :map, null: false
      add :saved_at, :utc_datetime, null: false
    end

    create unique_index(:assistant_drafts, [:agency_id, :actor_id, :record_id, :tool, :language],
             name: :assistant_draft_per_staff
           )

    execute "ALTER TABLE assistant_drafts ADD CONSTRAINT assistant_agency_actor_fk FOREIGN KEY (agency_id,actor_id) REFERENCES actors(agency_id,id) ON DELETE CASCADE",
            "ALTER TABLE assistant_drafts DROP CONSTRAINT assistant_agency_actor_fk"
  end
end
