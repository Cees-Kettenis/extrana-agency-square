defmodule Square.Inventory.Property do
  use Ecto.Schema

  schema "properties" do
    field :agency_id, :integer
    field :amenities, {:array, :string}, default: []
    field :tenure, :string
    field :latitude, :float
    field :longitude, :float
    field :owner_id, :integer
    field :agent_id, :integer
    field :name, :string
    field :area, :string
    field :property_type, :string
    field :address, :string
    field :access_start, :time
    field :access_end, :time
    field :access_notes, :string
    field :sold, :boolean, default: false
  end
end
