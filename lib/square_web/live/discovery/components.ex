defmodule SquareWeb.DiscoveryComponents do
  use SquareWeb, :html
  import SquareWeb.HomeComponents
  alias Square.Money

  attr :homes, :list, required: true

  def comparison(assigns) do
    prices = fn home -> Money.format(home.price) <> " " <> unit(home) end

    rows = [
      {t("Price"), prices},
      {t("Area"), & &1.area},
      {t("Type"), &ui_text(&1.property_type)},
      {t("Space"), fn h -> if h.space_type == "room", do: t("Room"), else: t("Whole home") end},
      {t("Available from"), &format_date(&1.available_from)},
      {t("Bedrooms"), &Map.get(&1, :bedrooms)},
      {t("Bathrooms"), &Map.get(&1, :bathrooms)},
      {t("Parking spaces"), &Map.get(&1, :parking)},
      {t("Furnishing"), fn h -> h[:furnishing] && ui_text(h.furnishing) end},
      {t("Tenure"), fn h -> h[:tenure] && ui_text(h.tenure) end},
      {t("Size (sq ft)"), &Map.get(&1, :floor_area)},
      {t("Features"), &Enum.join(additional_features(&1), ", ")},
      {t("Nearby"), &Enum.join(Map.get(&1, :amenities, []), ", ")}
    ]

    data =
      for {label, fun} <- rows,
          values = Enum.map(assigns.homes, fun),
          Enum.any?(values, &(&1 not in [nil, ""])) do
        {label, values, length(Enum.uniq(values)) > 1}
      end

    assigns = assign(assigns, rows: data)

    ~H"""
    <div
      class="ds-comparison table-wrap"
      tabindex="0"
      role="region"
      aria-label={t("Property comparison")}
    >
      <table>
        <thead>
          <tr>
            <th scope="col">{t("Compare")}</th>
            <th :for={home <- @homes} scope="col">
              <.link href={"/homes/#{home.id}"}><img src={hd(home.photos)} alt="" />{home.title}</.link>
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={{label, values, differs} <- @rows} class={differs && "ds-different"}>
            <th scope="row">{label}</th>
            <td :for={value <- values}>{if value in [nil, ""], do: t("Unlisted"), else: value}</td>
          </tr>
          <tr>
            <th scope="row">{t("Viewing")}</th>
            <td :for={home <- @homes}>
              <a
                href={"/visit/#{home.id}"}
                class="button"
                aria-label={t("Choose a time for %{title}", title: home.title)}
              >{t("Choose a time")}</a>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  attr :home, :map, required: true
  attr :saved, :boolean, required: true

  def favourite(assigns) do
    ~H"""
    <button
      id={"save-home-#{@home.id}"}
      type="button"
      class="ds-heart"
      phx-click="favourite"
      phx-value-id={@home.id}
      phx-value-save={to_string(!@saved)}
      aria-pressed={to_string(@saved)}
      aria-label={t("Save %{title}", title: @home.title)}
      title={if @saved, do: t("Remove from saved homes"), else: t("Save home")}
    >
      <.icon name="hero-heart" />
    </button>
    """
  end

  attr :home, :map, required: true
  attr :saved, :boolean, required: true
  attr :id, :string, required: true
  attr :today, :any, required: true
  attr :criteria, :map, required: true

  def property_card(assigns) do
    h = assigns.home
    cards = if h.features == [] or locale() != "en", do: facts(h), else: h.features
    highlights = Square.Inventory.highlights(%{h | features: cards}, assigns.criteria["q"])
    assigns = assign(assigns, url: ~p"/homes/#{h.id}?#{assigns.criteria}", highlights: highlights)

    ~H"""
    <article id={@id} class="sq-card" phx-click={JS.navigate(@url)}>
      <div class="sq-cover">
        <img src={hd(@home.photos)} alt="" loading="lazy" />
        <span>{listing_label(@home)}</span>
        <.favourite home={@home} saved={@saved} />
      </div>
      <div class="sq-price"><strong>{Money.format(@home.price)}</strong> {unit(@home)}</div>
      <h2><.link navigate={@url}>{@home.title}</.link></h2>
      <div class="sq-meta">{@home.area} · {ui_text(@home.property_type)}</div>
      <div :if={@home[:drive]} class="ds-commute">
        {t("About %{minutes} min from %{area}", minutes: @home.drive, area: @criteria["near"])}
      </div>
      <div :if={@highlights != []} class="sq-highlights">
        {Enum.join(@highlights, " · ")}
      </div>
      <div class="sq-bottom">
        <.availability home={@home} today={@today} /><span>{if @home.space_type == "room",
          do: t("View room"),
          else: t("View home")}
        <span aria-hidden="true">→</span></span>
      </div>
    </article>
    """
  end

  defp listing_label(%{transaction: "sale"}), do: t("For sale")
  defp listing_label(%{space_type: "room"}), do: t("Room for rent")
  defp listing_label(_), do: t("For rent")

  attr :pins, :list, required: true
  attr :pin, :any, required: true
  attr :origins, :list, required: true
  attr :filter, :any, required: true

  def area_map(assigns) do
    points =
      for p <- assigns.pins,
          do: %{id: p.id, lat: p.latitude, lng: p.longitude, label: pin_label(p)}

    assigns = assign(assigns, :points, points)

    ~H"""
    <div class="ds-map" id="area-map">
      <div>
        <div class="ds-map-fields">
          <.input
            field={@filter[:near]}
            label={t("Travel from")}
            type="select"
            prompt={t("Any area")}
            options={@origins}
          />
          <.input
            field={@filter[:minutes]}
            label={t("Drive time")}
            type="select"
            prompt={t("Any duration")}
            disabled={!@filter[:near].value}
            options={for n <- [10, 20, 30, 45, 60], do: {t("Up to %{minutes} min", minutes: n), n}}
          />
        </div>
        <p class="muted">
          {t(
            "Approximate locations. Times use straight-line distance from the area's mapped homes at 30 km/h. Actual routes and traffic vary."
          )}
        </p>
        <div class="row ds-choose">
          <button
            :for={pin <- @pins}
            id={"pin-#{pin.id}"}
            type="button"
            aria-pressed={to_string(pin.id == @pin)}
            phx-click="pin"
            phx-value-id={pin.id}
          >{pin.id} · {pin_label(pin)}</button>
        </div>
        <a :if={@pin} class="map-jump" href="#portfolio">{t("View results")} ↓</a>
      </div>
      <SquareWeb.ListingMap.canvas
        :if={@pins != []}
        mode="results"
        id="results-map"
        points={@points}
        selected={@pin}
      />
      <p :if={@pins == []} class="muted">{t("No map locations for these filters.")}</p>
    </div>
    """
  end

  defp pin_label(pin) do
    areas = pin.group |> Enum.map(& &1.area) |> Enum.uniq() |> Enum.join(" / ")
    "#{areas} (#{length(pin.group)})"
  end

  attr :form, :any, required: true
  attr :home, :map, required: true
  attr :total, :any, required: true

  def move_in_cost(assigns) do
    ~H"""
    <details class="ds-costs">
      <summary>
        {t("Estimated move-in cost")}
        <strong id="cost-total">{if @total, do: Money.format(@total)}</strong>
      </summary>
      <p>
        {t(
          "First month %{rent} plus the amounts below. Adjust these estimates and check the terms with the agent.",
          rent: Money.format(@home.price)
        )}
      </p>
      <.form for={@form} id="move-in-cost" phx-change="costs" phx-submit="costs">
        <.input
          field={@form[:security]}
          label={t("Security deposit (RM)")}
          type="number"
          min="0"
          step="0.01"
          required
        />
        <.input
          field={@form[:utilities]}
          label={t("Utility deposit (RM)")}
          type="number"
          min="0"
          step="0.01"
          required
        />
        <.input
          field={@form[:fees]}
          label={t("Other fees (RM)")}
          type="number"
          min="0"
          step="0.01"
          required
        />
      </.form>
      <p :if={!@total} role="alert" class="error">
        {t("Enter a positive amount or zero in each field, with up to two decimals.")}
      </p>
    </details>
    """
  end
end
