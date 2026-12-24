defmodule Square.Rentals.Policy do
  @moduledoc """
  Daily reminders are identified by their local date. After a human review,
  the next reminder is one interval after that review, never on review day.
  """

  use Ecto.Schema
  import Ecto.Changeset

  schema "rent_policies" do
    field :agency_id, :integer
    field :lead, :integer, default: 3
    field :late, :integer, default: 3
    field :interval, :integer, default: 7
    field :escalate, :integer, default: 10
  end

  def change(policy, params) do
    changeset = cast(policy, params, [:lead, :late, :interval, :escalate])

    changeset
    |> validate_required([:lead, :late, :interval, :escalate])
    |> validate_number(:lead, greater_than: 0, less_than_or_equal_to: 28)
    |> validate_number(:late, greater_than: 0, less_than_or_equal_to: 30)
    |> validate_number(:interval, greater_than: 0, less_than_or_equal_to: 30)
    |> validate_number(:escalate,
      greater_than: get_field(changeset, :late) || 0,
      less_than_or_equal_to: 90
    )
  end

  def steps(%{reviewed_on: %Date{} = reviewed}, policy, today) do
    # Keep one more step scheduled beyond the current clock.
    count = max(1, div(Date.diff(today, reviewed), policy.interval) + 1)
    for i <- 1..count, do: Date.add(reviewed, i * policy.interval)
  end

  def steps(%{due_on: due}, policy, _today) do
    late_steps = Enum.to_list(policy.late..(policy.escalate - 1)//policy.interval)
    Enum.map([-policy.lead, 0 | late_steps], &Date.add(due, &1))
  end

  def escalate?(charge, policy, today) do
    is_nil(charge.escalated_on) and is_nil(charge.reviewed_on) and
      Date.diff(today, charge.due_on) >= policy.escalate
  end

  def waiting?(charge), do: not is_nil(charge.escalated_on) and is_nil(charge.reviewed_on)
  def latest(days, today), do: Enum.find(Enum.reverse(days), &(Date.compare(&1, today) != :gt))
end
