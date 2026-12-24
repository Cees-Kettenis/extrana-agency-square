defmodule Square.Inventory.Space do
  use Ecto.Schema
  alias Square.Inventory.Property

  schema "spaces" do
    field :agency_id, :integer
    field :space_type, :string
    field :name, :string
    belongs_to :property, Property
  end
end
