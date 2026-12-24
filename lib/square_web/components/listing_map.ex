defmodule SquareWeb.ListingMap do
  @moduledoc "Only public area pins cross the boundary to the map hook."
  use SquareWeb, :html

  attr :id, :string, required: true
  attr :mode, :string, values: ~w(results home edit), required: true
  attr :points, :list, default: []
  attr :selected, :integer, default: nil
  attr :area, :string, default: nil

  def canvas(assigns) do
    assigns = assign(assigns, :bounds, bounds(assigns.area))

    ~H"""
    <div class="listing-map">
      <div
        id={@id}
        role="region"
        aria-label={t("Approximate locations")}
        phx-hook="ListingMap"
        phx-update="ignore"
        data-mode={@mode}
        data-points={Jason.encode!(@points)}
        data-selected={@selected || ""}
        data-bounds={Jason.encode!(@bounds)}
        data-tile-url={Application.fetch_env!(:square, :map_tile_url)}
        data-zoom-in={t("Zoom in")}
        data-zoom-out={t("Zoom out")}
        class="listing-canvas"
      >
      </div>
      <p class="muted map-warning" role="status" hidden>
        {t("Map unavailable. Check your connection and try again.")}
      </p>
    </div>
    """
  end

  # A known area can guide manual placement without becoming a saved pin.
  defp bounds(area) do
    case Square.Stock.Geocoder.locate(area) do
      {:ok, point} -> [[point.latitude, point.longitude], [point.latitude, point.longitude]]
      _ -> Application.fetch_env!(:square, :map_bounds)
    end
  end

  attr :home, :map, required: true

  def area(assigns) do
    assigns = assign(assigns, :point, Square.Discovery.Filter.point(assigns.home))

    ~H"""
    <details :if={@point} class="home-area" id="home-area">
      <summary>{t("View area map")}</summary>
      <.canvas id="home-map" mode="home" points={[Tuple.to_list(@point)]} />
      <small>{t("The circle shows the approximate area, not the exact address.")}</small>
    </details>
    """
  end
end
