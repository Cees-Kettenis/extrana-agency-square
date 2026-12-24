defmodule Square.Communications.Template do
  use Ecto.Schema

  schema "templates" do
    field :agency_id, :integer
    field :actor_id, :integer
    field :name, :string
    field :body, :string
    field :at, :utc_datetime
  end
end
