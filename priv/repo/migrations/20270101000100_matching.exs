defmodule Square.Repo.Migrations.Matching do
  use Ecto.Migration

  def change do
    alter table(:enquiries) do
      add :preferred_transaction, :text
      add :preferred_space_type, :text
    end

    create constraint(:enquiries, :match_transaction,
             check: "preferred_transaction IN ('rent','sale')"
           )

    create constraint(:enquiries, :match_space,
             check: "preferred_space_type IN ('whole','room','any')"
           )

    create table(:shortlist_items) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :enquiry_id,
          references(:enquiries, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false

      add :listing_id,
          references(:listings, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false
    end

    create unique_index(:shortlist_items, [:agency_id, :enquiry_id, :listing_id])
  end
end
