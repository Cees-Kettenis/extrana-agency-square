defmodule Square.Repo.Migrations.Maintenance do
  use Ecto.Migration

  def change do
    create table(:repairs) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :property_id, :bigint, null: false
      add :owner_id, :bigint, null: false
      add :tenancy_id, :bigint
      add :tenant_id, :bigint
      add :issue, :text, null: false
      add :reported_at, :utc_datetime, null: false
      add :status, :string, null: false, default: "new"
      add :revision, :integer, null: false, default: 1
      add :contractor, :string
      add :work, :text
      add :quote, :bigint
      add :owner_note, :text
      add :scheduled_on, :date
      add :completed_on, :date
      add :invoice_ref, :string
      add :invoice_amount, :bigint
      add :cancel_reason, :text
    end

    create unique_index(:repairs, [:agency_id, :id])
    create index(:repairs, [:agency_id, :agent_id, :status])
    create index(:repairs, [:agency_id, :owner_id, :completed_on])
    create index(:repairs, [:agency_id, :tenant_id])

    for {column, parent} <- [
          agent_id: :actors,
          property_id: :properties,
          owner_id: :contacts,
          tenancy_id: :tenancies,
          tenant_id: :contacts
        ] do
      execute """
              ALTER TABLE repairs ADD CONSTRAINT repairs_#{column}_fk
              FOREIGN KEY (agency_id, #{column}) REFERENCES #{parent}(agency_id, id)
              DEFERRABLE INITIALLY DEFERRED
              """,
              "ALTER TABLE repairs DROP CONSTRAINT repairs_#{column}_fk"
    end

    create constraint(:repairs, :repair_status,
             check: """
               status IN ('new','quoted','approved','declined','scheduled','completed','cancelled')
               AND (quote IS NULL OR quote > 0)
               AND (status NOT IN ('quoted','approved','declined','scheduled','completed') OR quote IS NOT NULL)
               AND (status NOT IN ('scheduled','completed') OR scheduled_on IS NOT NULL)
               AND (status <> 'completed' OR (completed_on IS NOT NULL AND invoice_ref IS NOT NULL
                    AND invoice_amount IS NOT NULL AND invoice_amount BETWEEN 1 AND quote))
             """
           )

    create table(:repair_photos) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :repair_id, :bigint, null: false
      add :kind, :string, null: false
      add :content_type, :string, null: false
      add :content, :binary, null: false
    end

    create unique_index(:repair_photos, [:agency_id, :repair_id, :kind])

    execute """
              ALTER TABLE repair_photos ADD CONSTRAINT repair_photos_repair_id_fk
              FOREIGN KEY (agency_id,repair_id) REFERENCES repairs(agency_id,id) ON DELETE CASCADE
            """,
            "ALTER TABLE repair_photos DROP CONSTRAINT repair_photos_repair_id_fk"

    create constraint(:repair_photos, :repair_photo_valid,
             check: """
               kind IN ('issue','completion','invoice') AND content_type IN ('image/jpeg','image/png','image/webp')
               AND octet_length(content) BETWEEN 1 AND 8000000
             """
           )
  end
end
