defmodule Square.Rentals.Renewal do
  @moduledoc """
  A proposed term is a record of negotiations, never an active tenancy.
  The original tenancy supplies parties, space, billing day and deposit.
  """
  use Ecto.Schema

  schema "renewals" do
    field :agency_id, :integer
    field :tenancy_id, :integer
    field :status, :string
    field :start_date, :date
    field :end_date, :date
    field :rent, :integer
    field :recorded_at, :utc_datetime
  end

  def window(t, today) do
    days = Date.diff(t.end_date, today)

    if t.status == "active" and not Date.before?(today, t.start_date) and days in 0..90 do
      Enum.find([30, 60, 90], &(days <= &1))
    end
  end
end
