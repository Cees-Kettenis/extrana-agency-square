defmodule Square.Rentals.Tenancy do
  use Ecto.Schema

  schema "tenancies" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :request_id, :string
    field :enquiry_id, :integer
    field :property_id, :integer
    field :previous_tenancy_id, :integer
    field :move_in_on, :date
    field :move_out_on, :date
    field :settled_on, :date
    field :deducted, :integer
    field :deposit_reason, :string
    field :space_id, :integer
    field :owner_id, :integer
    field :start_date, :date
    field :end_date, :date
    field :rent, :integer
    field :deposit, :integer
    field :billing_day, :integer
    field :status, :string, default: "active"
    field :paused, :boolean, default: false
    field :pause_reason, :string
    field :tenant_ids, {:array, :integer}, virtual: true, default: []
  end
end
