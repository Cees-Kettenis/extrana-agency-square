defmodule Square.Repo.Migrations.Inventory do
  use Ecto.Migration

  def change do
    create table(:properties) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :owner_id, :bigint, null: false
      add :agent_id, :bigint, null: false
      add :name, :text, null: false
      add :area, :text, null: false
      add :property_type, :text, null: false
      add :address, :text, null: false
      add :access_start, :time, null: false
      add :access_end, :time, null: false
      add :access_notes, :text
      add :sold, :boolean, null: false, default: false
    end

    create constraint(:properties, :access_window, check: "access_start < access_end")

    create unique_index(:properties, [:agency_id, "lower(btrim(address))"],
             name: :private_address
           )

    create table(:spaces) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :property_id, references(:properties, on_delete: :delete_all), null: false
      add :space_type, :text, null: false
      add :name, :text, null: false
    end

    create constraint(:spaces, :space_kind, check: "space_type IN ('whole','room')")

    create unique_index(:spaces, [:property_id],
             where: "space_type = 'whole'",
             name: :whole_space
           )

    create unique_index(:spaces, [:property_id, "lower(btrim(name))"], name: :unique_space_name)

    create table(:listings) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false
      add :space_id, references(:spaces, on_delete: :delete_all), null: false
      add :agent_id, :bigint, null: false
      add :title, :text, null: false
      add :price, :bigint, null: false
      add :transaction, :text, null: false
      add :period, :text, null: false
      add :available_from, :date, null: false
      add :features, {:array, :text}, null: false
      add :photos, {:array, :text}, null: false
      add :notes, :text
      add :status, :text, null: false
    end

    create index(:listings, [:agency_id, :status])
    create constraint(:listings, :asking_price, check: "price > 0")

    create constraint(:listings, :market,
             check:
               "\"transaction\" IN ('rent','sale') AND status IN ('draft','published','withdrawn','archived')"
           )

    create unique_index(:listings, [:space_id, :transaction],
             where: "status = 'published'",
             name: :one_ad_per_space
           )

    for table <- ~w(properties spaces listings) do
      execute("ALTER SEQUENCE #{table}_id_seq RESTART WITH 10000", "SELECT 1")
    end
  end
end
