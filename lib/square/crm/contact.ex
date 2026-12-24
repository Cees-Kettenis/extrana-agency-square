defmodule Square.CRM.Contact do
  use Ecto.Schema

  schema "contacts" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :name, :string
    field :phone, :string
    field :email, :string
    field :phone_key, :string
    field :email_key, :string
    field :roles, {:array, :string}
    field :owner_stage, :string
    field :next_action, :string
    field :follow_up, :date
    field :pending_review, :boolean, default: false
    field :created_at, :utc_datetime
  end
end
