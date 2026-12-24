defmodule Square.Dashboard do
  @moduledoc "Combines the same scoped work items that drive each drilldown."
  alias Square.{CRM, Rentals, Viewings, Tasks, Inventory, Clock}
  @priority [:collection, :overdue, :unanswered, :due, :follow_up, :viewing]
  def load(s, params) do
    date =
      case Date.from_iso8601(params["date"] || "") do
        {:ok, d} -> d
        _ -> Clock.today(s)
      end

    filter = %{
      date: date,
      agent_id: id(params["agent_id"]),
      property_id: id(params["property_id"])
    }

    kind = Enum.find(@priority, &(to_string(&1) == params["kind"]))

    all =
      for context <- [CRM, Rentals, Viewings, Tasks],
          item <- context.today(s, %{filter | property_id: nil}),
          do: item

    outcomes = Viewings.outcomes(s, %{filter | property_id: nil})
    ids = Enum.map(all, & &1.property_id) ++ Enum.map(outcomes, & &1.booking.property_id)

    visible =
      if filter.property_id,
        do: Enum.filter(all, &(&1.property_id == filter.property_id)),
        else: all

    groups = Enum.group_by(visible, & &1.kind)
    queue = for key <- @priority, is_nil(kind) or key == kind, item <- groups[key] || [], do: item

    metrics =
      Map.new(@priority, fn key ->
        items = groups[key] || []
        value = if key == :overdue, do: Enum.sum_by(items, & &1.amount), else: length(items)
        {key, value}
      end)

    %{
      items: queue,
      outcomes:
        Enum.filter(
          outcomes,
          &(is_nil(filter.property_id) or &1.booking.property_id == filter.property_id)
        ),
      metrics: metrics,
      kind: kind,
      filters: filter,
      properties: Inventory.work_properties(s, Enum.reject(ids, &is_nil/1))
    }
  end

  def id(value) do
    case Ecto.Type.cast(:integer, value) do
      {:ok, n} when is_integer(n) and n in 1..9_223_372_036_854_775_807 -> n
      _ -> nil
    end
  end
end
