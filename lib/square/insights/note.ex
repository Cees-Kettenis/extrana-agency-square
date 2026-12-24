defmodule Square.Insights.Note do
  use Ecto.Schema

  schema "insight_notes" do
    field :agency_id, :integer
    field :record_type, :string
    field :record_id, :integer
    field :author_id, :integer
    field :mention_id, :integer
    field :request_id, Ecto.UUID
    field :body, :string
    field :at, :utc_datetime
  end
end
