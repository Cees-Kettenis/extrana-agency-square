defmodule Square.Repo.Migrations.Rentals do
  use Ecto.Migration

  def change do
    create table(:tenancies) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :request_id, :string, null: false
      add :enquiry_id, :bigint
      add :property_id, :bigint, null: false
      add :space_id, :bigint, null: false
      add :owner_id, :bigint, null: false
      add :agent_id, :bigint, null: false
      add :start_date, :date, null: false
      add :end_date, :date, null: false
      add :rent, :bigint, null: false
      add :deposit, :bigint, null: false
      add :billing_day, :integer, null: false
      add :status, :string, null: false, default: "active"
      add :paused, :boolean, null: false, default: false
      add :pause_reason, :text
    end

    execute "ALTER SEQUENCE tenancies_id_seq RESTART WITH 10000", "SELECT 1"
    create unique_index(:tenancies, [:agency_id, :request_id])
    create unique_index(:tenancies, [:agency_id, :enquiry_id])
    create index(:tenancies, [:agency_id, :space_id])

    create constraint(:tenancies, :valid_terms,
             check:
               "rent > 0 AND deposit >= 0 AND start_date <= end_date AND billing_day BETWEEN 1 AND 31"
           )

    create table(:tenancy_tenants) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :tenancy_id, references(:tenancies, on_delete: :delete_all), null: false
      add :contact_id, :bigint, null: false
    end

    create unique_index(:tenancy_tenants, [:tenancy_id, :contact_id])

    create table(:charges) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :tenancy_id, references(:tenancies, on_delete: :delete_all), null: false
      add :period, :date, null: false
      add :due_on, :date, null: false
      add :amount, :bigint, null: false
      add :escalated_on, :date
      add :promised_on, :date
      add :reviewed_on, :date
      add :revision, :integer, null: false, default: 0
    end

    execute "ALTER SEQUENCE charges_id_seq RESTART WITH 10000", "SELECT 1"
    create unique_index(:charges, [:tenancy_id, :period])

    create constraint(:charges, :valid_charge,
             check: "amount > 0 AND EXTRACT(day FROM period) = 1"
           )

    create table(:rent_payments) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :tenancy_id, references(:tenancies, on_delete: :delete_all), null: false
      add :request_id, :string, null: false
      add :amount, :bigint, null: false
      add :date, :date, null: false
      add :reference, :string, null: false
      add :method, :string, null: false
      add :reversal_of, references(:rent_payments, on_delete: :delete_all)
      add :reason, :text
    end

    create unique_index(:rent_payments, [:agency_id, :request_id])
    create unique_index(:rent_payments, [:reversal_of])

    create constraint(:rent_payments, :valid_payment,
             check:
               "(amount > 0 AND reversal_of IS NULL) OR (amount < 0 AND reversal_of IS NOT NULL AND length(trim(reason)) > 0 AND reason IS NOT NULL)"
           )

    create table(:allocations) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :payment_id, references(:rent_payments, on_delete: :delete_all), null: false
      add :charge_id, references(:charges, on_delete: :delete_all), null: false
      add :amount, :bigint, null: false
    end

    create unique_index(:allocations, [:payment_id, :charge_id])
    create index(:allocations, [:charge_id])
    create constraint(:allocations, :nonzero_allocation, check: "amount <> 0")

    create table(:rent_policies) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :lead, :integer, null: false
      add :late, :integer, null: false
      add :interval, :integer, null: false
      add :escalate, :integer, null: false
    end

    create unique_index(:rent_policies, [:agency_id])

    create constraint(:rent_policies, :valid_rent_policy,
             check:
               "lead BETWEEN 1 AND 28 AND late BETWEEN 1 AND 30 AND interval BETWEEN 1 AND 30 AND escalate > late AND escalate <= 90"
           )
  end
end
