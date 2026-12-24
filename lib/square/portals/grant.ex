defmodule Square.Portals.Grant do
  use Ecto.Schema

  schema "portal_grants" do
    field :agency_id, :integer
    field :contact_id, :integer
    field :issued_by, :integer
    field :role, :string
    field :digest, :binary, redact: true
    field :expires_at, :utc_datetime
  end
end
