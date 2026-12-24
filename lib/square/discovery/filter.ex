defmodule Square.Discovery.Filter do
  @moduledoc "Apply the same public search criteria to results and opted-in saved searches."
  alias Square.{Inventory, Money}
  import Square.I18n, only: [t: 1, t: 2, ui_text: 1]

  @fields ~w(q min max area transaction property_type space_type sort near minutes)
  @prices ~r/\b(under|below|up to|max(?:imum)?|less than|over|above|at least|from)\s*(?:rm\s*)?([0-9,]+(?:\.\d{1,2})?)\s*([km]?)\b/iu

  def criteria(params) do
    params
    |> Map.take(@fields)
    |> Map.filter(fn {_, v} -> is_binary(v) and String.trim(v) != "" and byte_size(v) <= 200 end)
    |> Map.new(fn {k, v} -> {k, String.trim(v)} end)
    |> then(fn f -> if f["near"], do: f, else: Map.delete(f, "minutes") end)
  end

  # Carry only public navigation state through viewing requests.
  def return_query(%{"from" => "saved"}), do: %{"from" => "saved"}

  def return_query(params) do
    filters = criteria(params)

    if params["map"] == "1" or Map.has_key?(filters, "near") do
      query = Map.put(filters, "map", "1")
      if id = Square.Dashboard.id(params["at"]), do: Map.put(query, "at", id), else: query
    else
      filters
    end
  end

  def label(criteria) do
    for key <- @fields, value = criteria[key], key != "sort" do
      case key do
        "min" -> t("From RM%{amount}", amount: value)
        "max" -> t("Up to RM%{amount}", amount: value)
        "near" -> t("Near %{area}", area: value)
        "minutes" -> t("%{minutes} min", minutes: value)
        "property_type" -> if value in Inventory.types(), do: ui_text(value), else: value
        "transaction" -> if value == "sale", do: t("For sale"), else: t("For rent")
        "space_type" -> if value == "whole", do: t("Whole home"), else: t("Room")
        _ -> value
      end
    end
    |> Enum.join(" · ")
    |> case do
      "" -> t("All homes")
      text -> text
    end
  end

  def apply_to(homes, criteria) do
    parsed = parse(criteria)
    origin = centre(homes, criteria["near"])

    minutes =
      if criteria["minutes"] in ~w(10 20 30 45 60), do: String.to_integer(criteria["minutes"])

    with true <- !criteria["near"] || !is_nil(origin),
         {:ok, results} <- Inventory.filter(homes, parsed) do
      selected =
        for h <- results,
            matches_features?(h, parsed),
            time = if(origin, do: drive(origin, point(h)), else: nil) || :unknown,
            is_nil(origin) or (time != :unknown and (is_nil(minutes) or time <= minutes)) do
          Map.put(h, :drive, if(time != :unknown, do: time))
        end

      {:ok,
       if(origin && !criteria["sort"], do: Enum.sort_by(selected, & &1.drive), else: selected)}
    else
      false -> {:error, t("Choose an area with a map location.")}
      error -> error
    end
  end

  defp matches_features?(h, parsed) do
    beds = parsed["bedrooms"]
    furnished = parsed["furnished"]

    bed_match =
      !beds || h[:bedrooms] == beds ||
        (is_nil(h[:bedrooms]) &&
           Enum.any?(h.features, &Regex.match?(~r/\b#{beds}\s*bed(room)?s?\b/i, &1)))

    furnish_match =
      !furnished ||
        !Regex.match?(~r/\bunfurnished\b/i, h[:furnishing] || Enum.join(h.features, " "))

    bed_match && furnish_match
  end

  # Normalise only for matching. A saved search keeps its original wording and
  # must yield the same results when the scheduler runs in another language.
  defp search_terms(q) do
    q
    |> String.downcase()
    |> String.replace(~r/\b(?:kondo|kondominium)\b|共管公寓/u, " condo ")
    |> String.replace(~r/\b(?:pangsapuri|apartmen)\b|公寓/u, " apartment ")
    |> String.replace(~r/\bbanglo\b|独立式洋房/u, " bungalow ")
    |> String.replace(~r/\b(?:rumah\s+)?teres\b|排屋/u, " terrace ")
    |> String.replace(
      ~r/\b(\d{1,2})\s*bilik(?:\s+tidur)?\b|(\d{1,2})\s*(?:间卧室|间房|房间|卧室|室|房)/u,
      " \\1\\2 bedrooms "
    )
    |> String.replace(~r/\bbilik\b|单间|房间/u, " room ")
    |> String.replace(~r/\b(?:disewa|sewa)\b|租房|出租/u, " rent ")
    |> String.replace(~r/\b(?:beli|dijual)\b|买房|出售/u, " sale ")
    |> String.replace(~r/\b(?:kurang daripada|bawah)\b|低于/u, " under ")
    |> String.replace(~r/\b(?:sehingga|maksimum)\b|不超过/u, " up to ")
    |> String.replace(~r/\b(?:melebihi|lebih daripada)\b|高于/u, " over ")
    |> String.replace(~r/\b(?:di|dengan|untuk|cari)\b|的/u, " ")
  end

  defp parse(criteria) do
    q = search_terms(criteria["q"] || "")

    q =
      String.replace(
        q,
        ~r/\bbetween\s+(?:rm\s*)?([0-9,.]+[km]?)\s+and\s+(?:rm\s*)?([0-9,.]+[km]?)\b/u,
        "from \\1 up to \\2"
      )

    f =
      Regex.scan(@prices, q)
      |> Enum.reduce(criteria, fn [_, rule, value, suffix], acc ->
        key = if rule in ["over", "above", "at least", "from"], do: "min", else: "max"
        number = String.replace(value, ",", "")

        price =
          case Money.parse(number) do
            {:ok, n} ->
              amount = n * Map.get(%{"k" => 1_000, "m" => 1_000_000}, suffix, 1)

              delta =
                cond do
                  rule in ["under", "below", "less than"] -> -1
                  rule in ["over", "above"] -> 1
                  true -> 0
                end

              Money.input(max(0, amount + delta))

            _ ->
              "invalid"
          end

        Map.update(acc, key, price, fn explicit ->
          with {:ok, a} <- Money.parse(explicit), {:ok, b} <- Money.parse(price) do
            Money.input(if key == "max", do: min(a, b), else: max(a, b))
          else
            _ -> "invalid"
          end
        end)
      end)

    f =
      cond do
        Regex.match?(~r/\b(sale|buy|purchase)\b/u, q) -> Map.put_new(f, "transaction", "sale")
        Regex.match?(~r/\b(rent|rental|renting)\b/u, q) -> Map.put_new(f, "transaction", "rent")
        true -> f
      end

    beds =
      case Regex.run(~r/\b(\d{1,2})[ -]?(?:bedrooms?|br|beds?)\b/u, q) do
        [_, value] -> String.to_integer(value)
        _ -> nil
      end

    terms =
      q
      |> String.replace(@prices, "")
      |> String.replace(
        ~r/\b(?:find|show|me|a|an|and|or|the|for|with|in|near|to|buy|sale|purchase|rent|renting|rental|please|looking|homes?|properties|property|of|at|per|month)\b/u,
        " "
      )
      |> String.replace(~r/\b(\d{1,2})[ -]?(?:bedrooms?|br|beds?)\b/u, "")
      |> String.replace(~r/\bcondos\b/u, "condo")
      |> String.replace(~r/\brooms\b/u, "room")
      |> String.trim()

    Map.merge(f, %{
      "q" => terms,
      "bedrooms" => beds,
      "furnished" => Regex.match?(~r/\bfurnished\b/u, terms)
    })
  end

  def point(%{latitude: lat, longitude: lon}) when is_number(lat) and is_number(lon),
    do: {Float.round(lat * 1.0, 2), Float.round(lon * 1.0, 2)}

  def point(_), do: nil

  defp centre(_, nil), do: nil

  defp centre(homes, area) do
    points = for h <- homes, h.area == area, p = point(h), do: p

    case points do
      [] ->
        nil

      points ->
        {lats, lons} = Enum.unzip(points)
        {Enum.sum(lats) / length(points), Enum.sum(lons) / length(points)}
    end
  end

  # Straight-line estimate at a user-visible fixed speed, never a route or live traffic.
  defp drive(_, nil), do: nil

  defp drive({x, y}, {a, b}) do
    north = 111 * (x - a)
    east = 111 * (y - b) * :math.cos((x + a) * :math.pi() / 360)
    max(1, ceil(:math.sqrt(north * north + east * east) * 60 / 30))
  end

  def pins(homes) do
    grouped =
      homes |> Enum.filter(&point/1) |> Enum.group_by(&point/1) |> Enum.sort()

    for {{{lat, lon}, group}, i} <- Enum.with_index(grouped, 1) do
      %{id: i, latitude: lat, longitude: lon, group: group}
    end
  end
end
