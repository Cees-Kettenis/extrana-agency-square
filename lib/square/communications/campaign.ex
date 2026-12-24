defmodule Square.Communications.Campaign do
  use Ecto.Schema

  schema "campaigns" do
    field :agency_id, :integer
    field :actor_id, :integer
    field :request_id, :string
    field :segment, :string
    field :listing_id, :integer
    field :body, :string
    field :follow_up, :string
    field :due_at, :utc_datetime
    field :approved_at, :utc_datetime
  end
end
