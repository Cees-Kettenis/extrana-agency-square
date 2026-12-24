defmodule Square.Communications.Message do
  use Ecto.Schema

  schema "messages" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :recipient_id, :integer
    field :source_type, :string
    field :source_id, :integer
    field :key, :string
    field :purpose, :string
    field :destination, :string
    field :channel, :string, default: "whatsapp"
    field :status, :string, default: "scheduled"
    field :due_at, :utc_datetime
    field :processed_at, :utc_datetime
    field :body, :string, default: ""
    field :reason, :string, default: "Awaiting simulated delivery"
    field :manual_actor_id, :integer
    field :manual_at, :utc_datetime
    field :reply, :string
    field :replied_at, :utc_datetime
    field :follow_up, :boolean, default: false
  end
end
