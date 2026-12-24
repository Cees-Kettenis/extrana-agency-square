defmodule Square.Tools.Leave do
  use Ecto.Schema

  schema "staff_cover" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :cover_id, :integer
    field :starts_on, :date
    field :ends_on, :date
    field :cancelled_at, :utc_datetime
  end
end
