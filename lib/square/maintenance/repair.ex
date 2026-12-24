defmodule Square.Maintenance.Repair do
  use Ecto.Schema

  schema "repairs" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :property_id, :integer
    field :owner_id, :integer
    field :tenant_id, :integer
    field :tenancy_id, :integer
    field :issue, :string
    field :reported_at, :utc_datetime
    field :status, :string, default: "new"
    field :revision, :integer, default: 1
    field :contractor, :string
    field :work, :string
    field :quote, :integer
    field :owner_note, :string
    field :scheduled_on, :date
    field :completed_on, :date
    field :invoice_ref, :string
    field :invoice_amount, :integer
    field :cancel_reason, :string
    field :property, :string, virtual: true
    field :photos, {:array, :string}, virtual: true, default: []
  end
end
