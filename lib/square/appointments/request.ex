defmodule Square.Appointments.Request do
  use Ecto.Schema

  schema "visit_requests" do
    field :agency_id, :integer
    field :enquiry_id, :integer
    field :booking_id, :integer
    field :starts_at, :utc_datetime
    field :token_hash, :binary, redact: true
    field :expires_at, :utc_datetime
    field :cancelled_at, :utc_datetime
  end
end
