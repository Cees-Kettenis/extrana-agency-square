defmodule Square.Stock.Details do
  @moduledoc "Optional public listing facts. Area pins are rounded before storage."
  alias Square.Inventory.{Listing, Property}
  import Square.I18n, only: [t: 1, t_mark: 1]
  import Ecto.Changeset

  @listing ~w(bedrooms bathrooms parking floor_area furnishing description description_ms description_zh video_url tour_url)a
  @property ~w(latitude longitude tenure)a
  @copy ~w(description description_ms description_zh)a
  @furnishing [t_mark("Unfurnished"), t_mark("Partly furnished"), t_mark("Fully furnished")]
  @tenure [t_mark("Freehold"), t_mark("Leasehold")]

  def furnishing, do: @furnishing
  def tenure, do: @tenure
  def public_fields, do: @listing ++ [:panorama_url]
  def property_fields, do: @property ++ [:amenities]

  def inputs(listing) do
    facts = Map.take(listing, @listing) |> Map.merge(Map.take(listing.space.property, @property))
    facts = Map.put(facts, :amenities, Enum.join(listing.space.property.amenities, ", "))
    facts = Map.put(facts, :panorama, listing.panorama_url)
    Map.new(facts, fn {key, value} -> {to_string(key), value} end)
  end

  def property(%Property{} = p, params) do
    attrs = p |> cast(params, @property) |> validate_inclusion(:tenure, @tenure)
    lat = get_field(attrs, :latitude)
    lon = get_field(attrs, :longitude)
    nearby = params["amenities"]

    cond do
      !attrs.valid? ->
        {:error, t("Check the tenure and map coordinates.")}

      (lat == nil and lon != nil) or (lat != nil and lon == nil) ->
        {:error, t("Enter both coordinates, or leave both blank.")}

      lat != nil and (abs(lat) > 90 or abs(lon) > 180) ->
        {:error, t("Latitude must be between -90 and 90, longitude between -180 and 180.")}

      nearby != nil and (!is_binary(nearby) or byte_size(nearby) > 1000) ->
        {:error, t("Shorten the list of nearby places.")}

      true ->
        pin =
          if lat, do: %{latitude: Float.round(lat, 2), longitude: Float.round(lon, 2)}, else: %{}

        values =
          if nearby,
            do: %{
              amenities:
                nearby
                |> String.split(",")
                |> Enum.map(&String.trim/1)
                |> Enum.reject(&(&1 == ""))
                |> Enum.uniq()
            },
            else: %{}

        {:ok, attrs.changes |> Map.merge(pin) |> Map.merge(values)}
    end
  end

  def listing(%Listing{} = l, params) do
    cs =
      l
      |> cast(params, @listing)
      |> validate_inclusion(:furnishing, @furnishing)
      |> validate_number(:floor_area, greater_than: 0, less_than: 100_000_000)
      |> validate_length(:video_url, max: 1000)
      |> validate_length(:tour_url, max: 1000)
      |> validate_copy()

    cs =
      Enum.reduce([:bedrooms, :bathrooms, :parking], cs, fn name, acc ->
        validate_number(acc, name, greater_than_or_equal_to: 0, less_than: 10000)
      end)

    cond do
      !cs.valid? ->
        {:error, t("Check the room counts, floor area and description lengths.")}

      !Enum.all?([:video_url, :tour_url], &safe_url?(get_field(cs, &1))) ->
        {:error, t("Use a public link starting with https:// for videos and tours.")}

      true ->
        {:ok, cs.changes}
    end
  end

  def copy(listing, attrs) do
    cs = listing |> cast(attrs, @copy) |> validate_copy()

    if cs.valid? and Enum.any?(cs.changes, fn {_, v} -> is_binary(v) and String.trim(v) != "" end) do
      {:ok, Map.reject(cs.changes, fn {_, v} -> is_nil(v) or String.trim(v) == "" end)}
    else
      {:error, t("Use a new description of up to 3,000 characters.")}
    end
  end

  defp validate_copy(cs), do: Enum.reduce(@copy, cs, &validate_length(&2, &1, max: 3000))

  defp safe_url?(nil), do: true

  defp safe_url?(url) do
    with false <- String.contains?(url, ["\\", " ", "\n", "\r", "\t"]),
         {:ok, %URI{scheme: "https", host: host, userinfo: nil}} when host not in ["", nil] <-
           URI.new(url) do
      true
    else
      _ -> false
    end
  end
end
