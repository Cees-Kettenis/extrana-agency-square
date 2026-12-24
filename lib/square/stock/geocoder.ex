defmodule Square.Stock.Geocoder do
  @moduledoc """
  Match Malaysian addresses locally. Use the most specific matching part, then
  narrow its possible locations by state, postcode and nearby address parts.
  The approximate pin must be an observed cell, never an average between towns.
  """
  alias Square.Stock.{LocationIndex, Malaysia}
  import Square.Stock.LocationIndex, only: [key: 1]

  @abbreviations %{
    "jln" => "jalan",
    "lrg" => "lorong",
    "lbh" => "lebuh",
    "tmn" => "taman",
    "tg" => "tanjung",
    "sg" => "sungai",
    "kg" => "kampung",
    "psrn" => "persiaran",
    "bdr" => "bandar",
    "bt" => "batu",
    "bkt" => "bukit",
    "georgetown" => "george town",
    "jb" => "johor bahru",
    "kk" => "kota kinabalu",
    "pj" => "petaling jaya",
    "rd" => "road",
    "st" => "street"
  }
  @postcode ~r/\b[0-9]{5}\b/u
  @prefixes ~w(jalan lorong lebuh persiaran taman kampung jln lrg lbh psrn tmn kg)
  @house_number ~r/^(?:(?:no\.?|unit|lot|blok|block)\s*)?#?[a-z]?\d[\da-z\/-]*\s+/u
  @foreign ~r/(?:^|[\s,，;])(?:singapore|brunei(?: darussalam)?|thailand|indonesia|菲律宾|新加坡|泰国|印尼|文莱|汶莱)\s*(?:\d+)?(?:$|[,，;])/u

  def locate(address, area \\ "")

  def locate(address, area) when is_binary(address) and byte_size(address) in 3..600 do
    area = if is_binary(area) and byte_size(area) <= 200, do: area, else: ""

    with {:ok, parts} <- parse(address),
         {:ok, hints} <- parse(area),
         {:ok, states} <- states(parts, hints) do
      resolve(matches(parts, states), matches(hints, states))
    end
  end

  def locate(_, _), do: :unknown

  defp parse(input) do
    value = String.downcase(input)

    if Regex.match?(@foreign, value) do
      :unknown
    else
      parts =
        value
        |> String.replace(@postcode, ",\\0,")
        |> String.split(~r/[,，;\n]/u, trim: true)
        |> Enum.flat_map(&part/1)

      {:ok, parts}
    end
  end

  # Check the full street before looking for a state suffix. "Jalan Perak"
  # and "Jalan Johor" are street names in several different states.
  defp part(value) do
    key = value |> key() |> String.replace(~r/(^|\s)(malaysia|马来西亚)$/u, "")
    street = String.replace(key, @house_number, "")

    cond do
      key == "" or street in @prefixes ->
        []

      state = Malaysia.region(key) ->
        [{:state, state}]

      Regex.match?(@postcode, key) ->
        [{:postcode, key}]

      match = lookup(key) || (street != key && lookup(street)) ->
        [match]

      true ->
        with_suffix(street) || []
    end
  end

  defp with_suffix(value) do
    words = String.split(value)

    Enum.find_value(min(5, length(words) - 1)..1//-1, fn size ->
      {first, last} = Enum.split(words, -size)
      suffix = Enum.join(last, " ")
      prefix = Enum.join(first, " ")

      cond do
        prefix in @prefixes ->
          nil

        state = Malaysia.region(suffix) ->
          part(prefix) ++ [{:state, state}]

        true ->
          with %{kind: "area"} = place <- lookup(suffix),
               %{} = match <- lookup(prefix),
               [_ | _] = points <- narrow(match.points, place.points) do
            [%{match | points: points}]
          else
            _ -> nil
          end
      end
    end)
  end

  defp lookup(value) do
    entries =
      case LocationIndex.lookup(value) do
        [] ->
          value
          |> String.split()
          |> Enum.map_join(" ", fn word ->
            Map.get(@abbreviations, String.trim_trailing(word, "."), word)
          end)
          |> LocationIndex.lookup()

        rows ->
          rows
      end

    # A building named after a town must not displace that town as a hint.
    if entries != [] do
      first = Enum.find(entries, hd(entries), &(&1.kind == "area"))

      points =
        for row <- entries, row.kind == first.kind, point <- row.points, uniq: true, do: point

      %{first | points: points}
    end
  end

  defp states(parts, hints) do
    states = for {:state, region} <- parts ++ hints, uniq: true, do: region
    codes = for {:postcode, code} <- parts ++ hints, uniq: true, do: code
    postal_states = for code <- codes, {id, _} <- Malaysia.postal_areas(code), uniq: true, do: id

    cond do
      length(states) > 1 or length(codes) > 1 -> :ambiguous
      states == [] -> {:ok, postal_states}
      postal_states == [] or hd(states) in postal_states -> {:ok, states}
      true -> :unknown
    end
  end

  defp matches(parts, states) do
    parts
    |> Enum.map(fn
      {:state, _} -> nil
      {:postcode, code} -> lookup(code) || postal_town(code, states)
      match -> match
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(fn row ->
      %{row | points: Enum.filter(row.points, fn {id, _, _} -> states == [] or id in states end)}
    end)
  end

  # GeoNames is only a crosswalk. Use actual OSM town locations for these
  # fallbacks and show the town name so an agent can see what matched.
  defp postal_town(code, states) do
    towns =
      for {state, town} <- Malaysia.postal_areas(code), state in states, uniq: true, do: key(town)

    with [town] <- towns, %{kind: "area"} = row <- lookup(town) do
      row
    else
      _ -> nil
    end
  end

  defp resolve(address, area) do
    building = Enum.find(address, &(&1.kind in ["building", "estate"]))
    street = Enum.find(address, &(&1.kind == "road"))
    postal = Enum.find(address, &(&1.kind == "postcode"))
    place = Enum.find(address, &(&1.kind == "area"))

    case building || street || postal || place do
      nil ->
        :unknown

      %{points: []} ->
        :unknown

      target ->
        references = [postal, street, place] ++ area

        points =
          references
          |> Enum.reject(&(&1 == nil or &1 == target))
          |> Enum.reduce(target.points, fn hint, points -> narrow(points, hint.points) end)

        choose(target.name, points)
    end
  end

  defp narrow([], _), do: []
  defp narrow(_, []), do: []

  defp narrow(points, reference) do
    ranked =
      for {state, _, _} = point <- points do
        distances = for {^state, _, _} = other <- reference, do: distance(point, other)
        {Enum.min(distances, fn -> :far end), point}
      end

    {nearest, _} = Enum.min(ranked)

    cond do
      nearest <= 1 -> for {d, p} <- ranked, d <= 1, do: p
      nearest <= 100 -> for {d, p} <- ranked, d <= nearest + 2, do: p
      nearest <= 900 -> for {d, p} <- ranked, d <= 900, do: p
      true -> []
    end
  end

  defp choose(_, []), do: :unknown

  defp choose(name, [{state, _, _} | _] = points) do
    n = length(points)
    centre = {state, Enum.sum_by(points, &elem(&1, 1)) / n, Enum.sum_by(points, &elem(&1, 2)) / n}

    if Enum.all?(points, &(elem(&1, 0) == state and distance(&1, centre) <= 4)) do
      {_, lat, lon} = Enum.min_by(points, &distance(&1, centre))
      {:ok, %{name: name, state: Malaysia.name(state), latitude: lat / 100, longitude: lon / 100}}
    else
      :ambiguous
    end
  end

  defp distance({_, x, y}, {_, a, b}), do: (x - a) * (x - a) + (y - b) * (y - b)
end
