defmodule Square.Repo.Migrations.Communications do
  use Ecto.Migration

  def change do
    create table(:permissions) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :contact_id, :bigint, null: false
      add :actor_id, :bigint, null: false
      add :channel, :text, null: false
      add :purpose, :text, null: false
      add :granted, :boolean, null: false
      add :source, :text, null: false
      add :at, :utc_datetime, null: false
    end

    create index(:permissions, [:agency_id, :contact_id, :channel, :purpose, :id])

    create table(:templates) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :actor_id, :bigint, null: false
      add :name, :text, null: false
      add :body, :text, null: false
      add :at, :utc_datetime, null: false
    end

    create unique_index(:templates, [:agency_id, :name])

    create table(:campaigns) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :actor_id, :bigint, null: false
      add :request_id, :text, null: false
      add :segment, :text, null: false
      add :listing_id, :bigint
      add :body, :text, null: false
      add :follow_up, :text
      add :due_at, :utc_datetime, null: false
      add :approved_at, :utc_datetime, null: false
    end

    create unique_index(:campaigns, [:agency_id, :request_id])

    create table(:messages) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :recipient_id, :bigint, null: false
      add :source_type, :text, null: false
      add :source_id, :bigint, null: false
      add :key, :text, null: false
      add :purpose, :text, null: false
      add :channel, :text, null: false
      add :status, :text, null: false
      add :due_at, :utc_datetime, null: false
      add :processed_at, :utc_datetime
      add :body, :text, null: false
      add :reason, :text, null: false
      add :reply, :text
      add :replied_at, :utc_datetime
      add :follow_up, :boolean, null: false, default: false
    end

    create unique_index(:messages, [:agency_id, :key])
    create index(:messages, [:agency_id, :recipient_id])
    create index(:messages, [:agency_id, :due_at], where: "status = 'scheduled'")

    create constraint(:messages, :message_valid_state,
             check: "status IN ('scheduled', 'sent', 'skipped', 'cancelled', 'failed')"
           )

    create constraint(:messages, :message_valid_source,
             check: """
             channel = 'whatsapp' AND ((purpose = 'rent' AND source_type = 'charge') OR
             (purpose = 'viewing' AND source_type = 'booking') OR
             (purpose = 'marketing' AND source_type = 'campaign'))
             """
           )
  end
end
