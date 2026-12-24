defmodule Square.Repo.Migrations.Crm do
  use Ecto.Migration

  def change do
    create table(:contacts) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :name, :text, null: false
      add :phone, :text
      add :email, :text
      add :phone_key, :text
      add :email_key, :text
      add :roles, {:array, :text}, null: false
      add :owner_stage, :text
      add :follow_up, :date
      add :next_action, :text
      add :pending_review, :boolean, null: false, default: false
      add :created_at, :utc_datetime, null: false
    end

    create index(:contacts, [:agency_id, :agent_id])
    create index(:contacts, [:agency_id, :phone_key])
    create index(:contacts, [:agency_id, :email_key])

    create constraint(:contacts, :contactable,
             check: "phone_key IS NOT NULL OR email_key IS NOT NULL"
           )

    execute "ALTER SEQUENCE contacts_id_seq RESTART WITH 10000", "SELECT 1"

    create table(:enquiries) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :contact_id, references(:contacts), null: false
      add :listing_id, :bigint, null: false
      add :property_id, :bigint, null: false
      add :space_id, :bigint, null: false
      add :tenancy_id, :bigint
      add :listing_title, :text, null: false
      add :source, :text, null: false
      add :status, :text, null: false
      add :transaction, :text, null: false
      add :budget, :bigint
      add :move_in, :date
      add :areas, :text
      add :message, :text
      add :next_action, :text
      add :follow_up, :date
      add :agreed_value, :bigint
      add :reason, :text
      add :pending_review, :boolean, null: false, default: false
      add :created_at, :utc_datetime, null: false
    end

    create index(:enquiries, [:agency_id, :agent_id, :status])
    create index(:enquiries, [:agency_id, :contact_id])
    create index(:enquiries, [:agency_id, :listing_id])

    create constraint(:enquiries, :valid_stage,
             check: "status IN ('new','contacted','viewing','negotiation','won','lost')"
           )

    create constraint(:enquiries, :sale_price,
             check:
               "status <> 'won' OR transaction <> 'sale' OR (agreed_value IS NOT NULL AND agreed_value > 0)"
           )

    execute "ALTER SEQUENCE enquiries_id_seq RESTART WITH 10000", "SELECT 1"
  end
end
