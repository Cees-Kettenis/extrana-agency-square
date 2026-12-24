defmodule Square.Repo.Migrations.CreateInsights do
  use Ecto.Migration

  def change do
    create table(:insight_notes) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :author_id, references(:actors, with: [agency_id: :agency_id], on_delete: :delete_all),
        null: false

      add :mention_id, references(:actors, with: [agency_id: :agency_id], on_delete: :delete_all)
      add :record_type, :string, null: false
      add :record_id, :bigint, null: false
      add :request_id, :uuid, null: false
      add :body, :text, null: false
      add :at, :utc_datetime, null: false
    end

    create unique_index(:insight_notes, [:agency_id, :author_id, :request_id])
    create index(:insight_notes, [:agency_id, :mention_id])
    create index(:insight_notes, [:agency_id, :record_type, :record_id, :id])

    create constraint(:insight_notes, :valid_note,
             check:
               "record_type IN ('listing','enquiry','contact','tenancy','booking','property') AND record_id > 0 AND char_length(trim(body)) BETWEEN 1 AND 1500"
           )

    create table(:inbox_choices, primary_key: false) do
      add :agency_id, references(:agencies, on_delete: :delete_all), primary_key: true

      add :actor_id, references(:actors, with: [agency_id: :agency_id], on_delete: :delete_all),
        primary_key: true

      add :key, :text, primary_key: true
      add :state, :string, null: false
      add :until, :date
    end

    create constraint(:inbox_choices, :valid_choice,
             check:
               "state IN ('pinned','dismissed','snoozed') AND (state = 'snoozed') = (\"until\" IS NOT NULL)"
           )
  end
end
