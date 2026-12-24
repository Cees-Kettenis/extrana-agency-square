defmodule Square.Inventory.Listing do
  use Ecto.Schema
  alias Square.Inventory.Space

  schema "listings" do
    field :agency_id, :integer
    field :furnishing, :string
    field :description, :string
    field :description_ms, :string
    field :description_zh, :string
    field :video_url, :string
    field :tour_url, :string
    field :panorama_url, :string
    field :bedrooms, :integer
    field :bathrooms, :integer
    field :parking, :integer
    field :floor_area, :integer
    field :agent_id, :integer
    field :title, :string
    field :price, :integer
    field :transaction, :string
    field :period, :string
    field :available_from, :date
    field :features, {:array, :string}
    field :photos, {:array, :string}
    field :notes, :string
    field :status, :string, default: "draft"
    belongs_to :space, Space
  end
end
