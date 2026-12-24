defmodule Square.Commissions.Entry do
  use Ecto.Schema

  schema "commission_entries" do
    field :agency_id, :integer
    field :commission_id, :integer
    field :actor_id, :integer
    field :recipient, :string
    field :amount, :integer
    field :paid_on, :date
    field :reference, :string
    field :request_id, Ecto.UUID
    field :recorded_at, :utc_datetime
    field :reversal_id, :integer
    field :reason, :string
  end
end
