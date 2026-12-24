defmodule Square.WorkItem do
  use Ecto.Schema

  schema "tasks" do
    field :agency_id, :integer
    field :agent_id, :integer
    field :contact_id, :integer
    field :property_id, :integer
    field :key, :string
    field :kind, :string
    field :title, :string
    field :detail, :string
    field :path, :string
    field :due_on, :date
    field :status, :string
  end
end
