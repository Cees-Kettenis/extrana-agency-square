defmodule Square.Collections.Response do
  use Ecto.Schema

  schema "collection_responses" do
    field :agency_id, :integer
    field :enquiry_id, :integer
    field :listing_id, :integer
    field :reaction, :string
    field :reason, :string
    field :question, :string
    field :updated_at, :utc_datetime
  end
end
