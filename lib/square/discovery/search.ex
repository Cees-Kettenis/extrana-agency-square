defmodule Square.Discovery.Search do
  use Ecto.Schema

  schema "guest_searches" do
    field :agency_id, :integer
    field :visitor, :binary, redact: true
    field :criteria, :map
    field :granted_at, :utc_datetime
    field :withdrawn_at, :utc_datetime
    field :previous, {:array, :integer}, default: []
    field :unread, {:array, :integer}, default: []
  end
end
