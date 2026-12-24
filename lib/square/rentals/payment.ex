defmodule Square.Rentals.Payment do
  use Ecto.Schema

  schema "rent_payments" do
    field :agency_id, :integer
    field :tenancy_id, :integer
    field :request_id, :string
    field :amount, :integer
    field :date, :date
    field :reference, :string
    field :method, :string
    field :reversal_of, :integer
    field :reason, :string
    field :allocations, {:array, :map}, virtual: true
    field :reversed, :boolean, virtual: true, default: false
  end
end
