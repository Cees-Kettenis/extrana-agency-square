defmodule Square.Collections.Link do
  use Ecto.Schema

  schema "collection_links" do
    field :agency_id, :integer
    field :enquiry_id, :integer
    field :digest, :binary, redact: true
    field :expires_at, :utc_datetime
  end
end
