defmodule Square.Repo.Migrations.Renewals do
  use Ecto.Migration

  def change do
    create table(:renewals) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :tenancy_id,
          references(:tenancies, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :status, :string, null: false
      add :start_date, :date
      add :end_date, :date
      add :rent, :bigint
      add :recorded_at, :utc_datetime, null: false
    end

    create unique_index(:renewals, [:agency_id, :tenancy_id])

    create constraint(:renewals, :valid_renewal,
             check: """
             (status IN ('interested','declined') AND start_date IS NULL AND end_date IS NULL AND rent IS NULL)
             OR (status = 'proposed' AND start_date IS NOT NULL AND end_date IS NOT NULL AND end_date >= start_date AND rent IS NOT NULL AND rent > 0)
             """
           )
  end
end
