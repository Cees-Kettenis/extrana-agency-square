defmodule Square.Statements do
  @moduledoc "Rent billed in the selected months, with current net receipts against those charges."
  alias Square.{Clock, CRM, Inventory, Maintenance, Portals, Rentals, Scope}
  alias Square.Rentals.Ledger

  def for_owner(s, id, params) do
    with %{roles: roles, agent_id: agent} = owner <- CRM.assigned_contact(s, id),
         true <- "owner" in roles and Scope.allowed?(s, agent) do
      report(s, owner, Rentals.owner_charges(s, owner.id), params)
    else
      _ -> {:error, :not_found}
    end
  end

  def for_portal(token, params) do
    with {:ok, owner, charges} <- Portals.owner_charges(token) do
      report(%{agency_id: owner.agency_id}, owner, charges, params)
    end
  end

  defp report(s, owner, charges, params) do
    today = Clock.today(s)
    month = Calendar.strftime(today, "%Y-%m")

    with {:ok, first} <- parse_month(Map.get(params, "from", month)),
         {:ok, last} <- parse_month(Map.get(params, "to", month)),
         :ok <- in_order(first, last) do
      entries =
        for {tenancy, c} <- charges,
            not Date.before?(c.period, first) and not Date.after?(c.period, last) do
          space = Inventory.space(s, tenancy.space_id)

          label =
            if space.space_type == "whole",
              do: space.property_name,
              else: "#{space.property_name} · #{space.name}"

          %{
            id: c.id,
            label: label,
            period: c.period,
            billed: c.amount,
            received: Ledger.totals([c], today).settled,
            outstanding: c.balance
          }
        end

      totals =
        Map.new([:billed, :received, :outstanding], fn k ->
          {k, Enum.sum_by(entries, &Map.fetch!(&1, k))}
        end)

      # A staff statement stays assignment-scoped. A portal grant is already
      # restricted to the owner's complete portfolio within this agency.
      viewer = if match?(%Scope{}, s), do: s, else: s.agency_id
      expenses = Maintenance.expenses(viewer, owner.id, first, Date.end_of_month(last))

      {:ok,
       %{
         name: owner.name,
         first: first,
         last: last,
         today: today,
         totals: Map.merge(totals, %{expenses: expenses, net: totals.received - expenses}),
         rows: Enum.sort_by(entries, &{Date.to_gregorian_days(&1.period), &1.label})
       }}
    else
      {:error, _} -> {:error, :invalid_period}
    end
  end

  defp parse_month(<<month::binary-size(7)>>), do: Date.from_iso8601(month <> "-01")
  defp parse_month(_), do: {:error, :invalid_period}

  defp in_order(first, last),
    do: if(Date.after?(first, last), do: {:error, :invalid_period}, else: :ok)
end
