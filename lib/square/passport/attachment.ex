defmodule Square.Passport.Attachment do
  use Ecto.Schema

  schema "passport_files" do
    field :agency_id, :integer
    field :property_id, :integer
    field :tenancy_id, :integer
    field :owner_id, :integer
    field :actor_id, :integer
    field :kind, :string
    field :label, :string
    field :condition, :string
    field :filename, :string
    field :logged_at, :utc_datetime
    field :audience, :string, default: "staff"
  end
end
