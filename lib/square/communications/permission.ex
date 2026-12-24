defmodule Square.Communications.Permission do
  use Ecto.Schema

  schema "permissions" do
    field :agency_id, :integer
    field :actor_id, :integer
    field :contact_id, :integer
    field :purpose, :string
    field :destination, :string
    field :channel, :string, default: "whatsapp"
    field :source, :string
    field :granted, :boolean
    field :at, :utc_datetime
  end
end
