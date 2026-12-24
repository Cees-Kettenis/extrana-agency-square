defmodule Square.Repo.Migrations.Commissions do
  use Ecto.Migration

  def change do
    create table(:commissions) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :enquiry_id, references(:enquiries, with: [agency_id: :agency_id]), null: false
      add :agent_id, references(:actors, with: [agency_id: :agency_id]), null: false
      add :basis, :bigint, null: false
      add :gross, :bigint, null: false
      add :rate_bps, :integer
      add :agent_bps, :integer, null: false
      add :broker, :string
      add :broker_bps, :integer, null: false
      add :referrer, :string
      add :referral, :bigint, null: false
      add :created_at, :utc_datetime, null: false
      add :voided_at, :utc_datetime
      add :void_reason, :string
    end

    create unique_index(:commissions, [:agency_id, :enquiry_id], where: "voided_at IS NULL")
    create unique_index(:commissions, [:agency_id, :id])

    create constraint(:commissions, :commission_terms,
             check: """
             basis > 0 AND gross > 0 AND (rate_bps IS NULL OR rate_bps BETWEEN 1 AND 10000)
             AND agent_bps BETWEEN 0 AND 10000 AND broker_bps BETWEEN 0 AND 10000
             AND referral >= 0 AND referral + round(gross::numeric * broker_bps / 10000) <= gross
             AND (broker_bps = 0) = (broker IS NULL)
             AND (referral = 0) = (referrer IS NULL)
             AND (voided_at IS NULL) = (void_reason IS NULL)
             """
           )

    create table(:commission_entries) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :commission_id, references(:commissions, with: [agency_id: :agency_id]), null: false
      add :actor_id, references(:actors, with: [agency_id: :agency_id]), null: false
      add :recipient, :string, null: false
      add :amount, :bigint, null: false
      add :paid_on, :date, null: false
      add :reference, :string, null: false
      add :request_id, :uuid, null: false
      add :recorded_at, :utc_datetime, null: false
      add :reversal_id, :bigint
      add :reason, :string
    end

    create unique_index(:commission_entries, [:agency_id, :request_id])
    create unique_index(:commission_entries, [:agency_id, :commission_id, :id])
    create unique_index(:commission_entries, [:reversal_id])

    create constraint(:commission_entries, :commission_payout,
             check: """
             recipient IN ('agent', 'broker', 'referrer')
             AND ((amount > 0 AND reversal_id IS NULL AND reason IS NULL)
             OR (amount < 0 AND reversal_id IS NOT NULL AND reason IS NOT NULL))
             """
           )

    execute """
            ALTER TABLE commission_entries ADD CONSTRAINT reverse_same_commission
            FOREIGN KEY (agency_id, commission_id, reversal_id)
            REFERENCES commission_entries(agency_id, commission_id, id)
            """,
            "ALTER TABLE commission_entries DROP CONSTRAINT reverse_same_commission"
  end
end
