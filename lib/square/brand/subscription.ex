defmodule Square.Brand.Subscription do
  use Ecto.Schema

  @primary_key {:agency_id, :integer, autogenerate: false}
  schema "agency_subscriptions" do
    field :trial_until, :date
    field :monthly_fee, :integer
    field :anchor_day, :integer
    field :next_on, :date
  end
end
