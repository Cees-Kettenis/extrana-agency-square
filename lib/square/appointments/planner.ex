defmodule Square.Appointments.Planner do
  @moduledoc "A read-only day plan. All bookings and times stay unchanged."
  alias Square.{Clock, CRM, Inventory, Scope, Viewings}

  def routes(s, day) do
    start = Clock.utc(day, ~T[00:00:00])
    names = Scope.names(s)

    Viewings.between(s, start, DateTime.add(start, 1, :day))
    |> Enum.filter(&Viewings.open?/1)
    |> Enum.group_by(& &1.agent_id)
    |> Enum.map(fn {id, bookings} ->
      stops = Enum.map(bookings, &stop(s, &1))
      %{id: id, agent: names[id], stops: legs(stops), suggestion: suggest(stops)}
    end)
    |> Enum.sort_by(& &1.agent)
  end

  defp stop(s, b) do
    detail = Viewings.details(s, b)

    listing =
      with %{listing_id: id} <- CRM.enquiry(s, b.enquiry_id),
           do: Inventory.public_listing(s.agency_id, id)

    listing = listing || %{}

    %{
      id: b.id,
      property_id: b.property_id,
      property: detail.property,
      customer: detail.customer,
      status: b.status,
      starts_at: b.starts_at,
      ends_at: b.ends_at,
      area: Map.get(listing, :area),
      lat: Map.get(listing, :latitude),
      lon: Map.get(listing, :longitude)
    }
  end

  defp legs(stops) do
    Enum.zip_with([nil | stops], stops, fn prev, stop ->
      leg =
        if prev && prev.property_id != stop.property_id do
          %{gap: DateTime.diff(stop.starts_at, prev.ends_at, :minute), km: distance(prev, stop)}
        end

      Map.put(stop, :leg, leg)
    end)
  end

  # A different order is only useful if the available map points actually show
  # a shorter route. Keep the first appointment fixed. Never infer road times.
  def suggest([_, _, _ | _] = stops) do
    if Enum.all?(stops, &(is_number(&1.lat) and is_number(&1.lon))) do
      proposed = nearest(stops)
      if length_km(stops) - length_km(proposed) >= 0.5, do: proposed, else: []
    else
      []
    end
  end

  def suggest(_), do: []

  defp nearest([last]), do: [last]

  defp nearest([first | others]) do
    next = Enum.min_by(others, &distance(first, &1))
    [first | nearest([next | List.delete(others, next)])]
  end

  defp length_km(stops), do: Enum.zip_with(stops, tl(stops), &distance/2) |> Enum.sum()

  defp distance(%{lat: lat1, lon: lon1}, %{lat: lat2, lon: lon2})
       when is_number(lat1) and is_number(lat2) and is_number(lon1) and is_number(lon2) do
    east = (lon2 - lon1) * :math.cos((lat1 + lat2) * :math.pi() / 360)
    111.2 * :math.sqrt((lat2 - lat1) ** 2 + east ** 2)
  end

  defp distance(_, _), do: nil
end
