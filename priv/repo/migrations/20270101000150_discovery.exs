defmodule Square.Repo.Migrations.Discovery do
  use Ecto.Migration

  def change do
    create table(:guest_favourites) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :visitor, :binary, null: false

      add :listing_id,
          references(:listings, with: [agency_id: :agency_id], on_delete: :delete_all),
          null: false
    end

    create unique_index(:guest_favourites, [:agency_id, :visitor, :listing_id])

    create table(:guest_searches) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :visitor, :binary, null: false
      add :criteria, :map, null: false
      add :granted_at, :utc_datetime
      add :withdrawn_at, :utc_datetime
      add :previous, {:array, :bigint}, null: false, default: []
      add :unread, {:array, :bigint}, null: false, default: []
    end

    create unique_index(:guest_searches, [:agency_id, :visitor, :criteria])

    create index(:guest_searches, [:agency_id],
             where: "granted_at IS NOT NULL AND withdrawn_at IS NULL"
           )
  end
end
