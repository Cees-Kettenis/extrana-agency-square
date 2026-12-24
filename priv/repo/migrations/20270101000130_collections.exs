defmodule Square.Repo.Migrations.Collections do
  use Ecto.Migration

  def change do
    create table(:collection_links) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :enquiry_id,
          references(:enquiries, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :digest, :binary, null: false
      add :expires_at, :utc_datetime, null: false
    end

    create unique_index(:collection_links, [:agency_id, :enquiry_id])
    create unique_index(:collection_links, [:digest])

    create table(:collection_responses) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :enquiry_id,
          references(:enquiries, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :listing_id,
          references(:listings, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :reaction, :text
      add :reason, :text
      add :question, :text
      add :updated_at, :utc_datetime, null: false
    end

    create unique_index(:collection_responses, [:agency_id, :enquiry_id, :listing_id])

    create constraint(:collection_responses, :valid_collection_reaction,
             check: "reaction IN ('favourite', 'dismissed')"
           )
  end
end
