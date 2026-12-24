defmodule Square.Repo.Migrations.Passport do
  use Ecto.Migration

  def change do
    alter table(:tenancies) do
      add :previous_tenancy_id,
          references(:tenancies, with: [agency_id: :agency_id], on_delete: :delete_all)

      add :move_in_on, :date
      add :move_out_on, :date
      add :settled_on, :date
      add :deducted, :bigint
      add :deposit_reason, :text
    end

    create unique_index(:tenancies, [:agency_id, :previous_tenancy_id])

    create constraint(:tenancies, :valid_handover,
             check: """
             (move_in_on IS NULL OR move_in_on BETWEEN start_date AND end_date)
             AND (move_out_on IS NULL OR (move_in_on IS NOT NULL AND move_out_on >= move_in_on))
             AND ((settled_on IS NULL AND deducted IS NULL AND deposit_reason IS NULL) OR
               (settled_on IS NOT NULL AND move_out_on IS NOT NULL AND settled_on >= move_out_on
               AND deducted IS NOT NULL AND deducted BETWEEN 0 AND deposit
               AND (deducted = 0 OR (deposit_reason IS NOT NULL AND length(trim(deposit_reason)) > 0))))
             """
           )

    create table(:passport_files) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :property_id,
          references(:properties, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :tenancy_id,
          references(:tenancies, with: [agency_id: :agency_id], on_delete: :delete_all)

      add :owner_id, references(:contacts, with: [agency_id: :agency_id]), null: false
      add :actor_id, references(:actors, with: [agency_id: :agency_id]), null: false
      add :kind, :string, null: false
      add :label, :string, null: false
      add :condition, :text
      add :filename, :string, null: false
      add :logged_at, :utc_datetime, null: false
      add :audience, :string, null: false, default: "staff"
    end

    create index(:passport_files, [:agency_id, :property_id])
    create unique_index(:passport_files, [:agency_id, :filename])

    create constraint(:passport_files, :valid_attachment,
             check: """
             (kind = 'document' OR (kind IN ('arrival', 'departure') AND tenancy_id IS NOT NULL AND condition IS NOT NULL))
             AND audience IN ('staff', 'owner', 'tenant', 'both')
             AND (tenancy_id IS NOT NULL OR audience IN ('staff', 'owner'))
             """
           )
  end
end
