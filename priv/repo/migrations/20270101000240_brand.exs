defmodule Square.Repo.Migrations.Brand do
  use Ecto.Migration

  def change do
    alter table(:agencies) do
      add :tagline, :string, size: 100
      add :public_phone, :string, size: 30
      add :custom_domain, :string, size: 253
      add :logo_key, :string
      add :logo_data, :binary
    end

    create unique_index(:agencies, [:custom_domain])

    create constraint(:agencies, :brand_logo_size,
             check:
               "(logo_key IS NULL) = (logo_data IS NULL) AND octet_length(logo_data) <= 524288"
           )

    alter table(:actors) do
      add :ren, :string, size: 12
      add :public_phone, :string, size: 30
    end

    create unique_index(:actors, [:agency_id, :ren])

    create table(:agency_subscriptions, primary_key: false) do
      add :agency_id, references(:agencies, on_delete: :delete_all), primary_key: true
      add :trial_until, :date
      add :monthly_fee, :bigint
      add :anchor_day, :integer
      add :next_on, :date
    end

    create constraint(:agency_subscriptions, :monthly_terms,
             check: """
             (monthly_fee IS NULL AND anchor_day IS NULL AND next_on IS NULL)
             OR (monthly_fee IS NOT NULL AND monthly_fee > 0 AND
             anchor_day IS NOT NULL AND anchor_day BETWEEN 1 AND 31 AND next_on IS NOT NULL)
             """
           )

    create table(:agency_invoices) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :bill_to, :string, null: false
      add :starts_on, :date, null: false
      add :ends_on, :date, null: false
      add :amount, :bigint, null: false
      add :paid_on, :date
      add :reference, :string
    end

    create unique_index(:agency_invoices, [:agency_id, :starts_on])
    create unique_index(:agency_invoices, [:agency_id, :reference])

    create constraint(:agency_invoices, :invoice_details,
             check:
               "amount > 0 AND ends_on >= starts_on AND (paid_on IS NULL) = (reference IS NULL)"
           )
  end
end
