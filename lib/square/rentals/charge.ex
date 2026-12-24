defmodule Square.Rentals.Charge do
  use Ecto.Schema

  schema "charges" do
    field :agency_id, :integer
    field :tenancy_id, :integer
    field :period, :date
    field :due_on, :date
    field :amount, :integer
    field :escalated_on, :date
    field :promised_on, :date
    field :reviewed_on, :date
    field :revision, :integer, default: 0
    field :balance, :integer, virtual: true
  end
end
