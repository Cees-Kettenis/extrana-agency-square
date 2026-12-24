defmodule Square.Repo.Migrations.Stock do
  use Ecto.Migration

  def change do
    alter table(:properties) do
      add :tenure, :text
      add :latitude, :float
      add :longitude, :float
      add :amenities, {:array, :text}, null: false, default: []
    end

    create constraint(:properties, :area_pin,
             check:
               "(latitude IS NULL AND longitude IS NULL) OR (latitude IS NOT NULL AND longitude IS NOT NULL AND latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180)"
           )

    alter table(:listings) do
      add :bedrooms, :integer
      add :bathrooms, :integer
      add :parking, :integer
      add :floor_area, :integer
      add :furnishing, :text
      add :description, :text
      add :description_ms, :text
      add :description_zh, :text
      add :video_url, :text
      add :tour_url, :text
      add :panorama_url, :text
    end

    create constraint(:listings, :positive_listing_details,
             check: "bedrooms >= 0 AND bathrooms >= 0 AND parking >= 0 AND floor_area > 0"
           )

    create table(:listing_autosaves) do
      add :agency_id, references(:agencies, on_delete: :delete_all), null: false

      add :actor_id, references(:actors, with: [agency_id: :agency_id], on_delete: :delete_all),
        null: false

      add :draft_key, :text, null: false
      add :fields, :map, null: false
      add :saved_at, :utc_datetime, null: false
    end

    create unique_index(:listing_autosaves, [:agency_id, :actor_id, :draft_key])
  end
end
