defmodule Square.CRM.Enquiry do
  use Ecto.Schema

  schema "enquiries" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :contact_id, :integer
    field :listing_id, :integer
    field :listing_title, :string
    field :property_id, :integer
    field :space_id, :integer
    field :tenancy_id, :integer
    field :source, :string
    field :transaction, :string
    field :preferred_transaction, :string
    field :preferred_space_type, :string
    field :status, :string
    field :budget, :integer
    field :move_in, :date
    field :areas, :string
    field :message, :string
    field :next_action, :string
    field :follow_up, :date
    field :agreed_value, :integer
    field :reason, :string
    field :pending_review, :boolean, default: false
    field :created_at, :utc_datetime
    belongs_to :contact, Square.CRM.Contact, define_field: false
  end
end
