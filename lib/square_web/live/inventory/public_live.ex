defmodule SquareWeb.PublicLive do
  use SquareWeb, :live_view
  import SquareWeb.HomeComponents
  import SquareWeb.DiscoveryComponents
  alias Square.{Brand, Clock, CRM, Dashboard, Discovery, Inventory, Money}
  alias Square.Discovery.Filter

  def mount(_params, %{"discovery_key" => key}, socket) do
    agency_id = Application.fetch_env!(:square, :public_agency_id)
    visitor = Discovery.visitor(agency_id, key)

    if connected?(socket) do
      Phoenix.PubSub.subscribe(Square.PubSub, "agency:#{agency_id}")
      Phoenix.PubSub.subscribe(Square.PubSub, Discovery.topic(visitor))
    end

    {:ok,
     assign(socket,
       visitor: visitor,
       agency_id: agency_id,
       market: Layouts.market()
     )}
  end

  # A first live navigation from another public page may predate the browser cookie.
  def mount(params, _, socket) do
    path =
      case socket.assigns.live_action do
        :show -> ~p"/homes/#{params["id"]}"
        :compare -> ~p"/compare"
        :saved -> ~p"/saved"
        _ -> ~p"/"
      end

    {:ok, redirect(socket, to: path)}
  end

  def handle_params(params, _uri, socket) do
    socket =
      assign(socket,
        params: params,
        criteria: Filter.criteria(params),
        received: false,
        error: nil,
        form: nil,
        costs: nil,
        chosen: nil,
        show_map: params["map"] == "1" || Map.has_key?(params, "near"),
        focus_id: Dashboard.id(params["at"])
      )

    {:noreply, load(socket)}
  end

  def handle_info(:changed, socket), do: {:noreply, load(socket)}

  defp load(socket) do
    a = socket.assigns
    all = Discovery.homes(a.agency_id)
    saved = Discovery.saved(a.visitor, all)

    socket =
      assign(socket,
        today: Clock.today(a.visitor),
        brand: Brand.public(a.agency_id),
        saved_ids: saved.ids,
        saved_count: length(saved.homes),
        alert_count: saved.unread,
        results_query: results_query(a, a.focus_id),
        visit_query: Filter.return_query(a.params)
      )

    case a.live_action do
      :show ->
        listing = Inventory.public_listing(a.agency_id, a.params["id"])
        home = listing && Inventory.public_fields(listing)
        profile = listing && Brand.agent(a.agency_id, listing.agent_id)

        form =
          if home, do: %{"areas" => home.area, "budget" => Money.input(home.price)}, else: %{}

        similar = if home, do: Discovery.similar(all, home), else: []

        socket
        |> assign(
          home: home,
          profile: profile,
          form: a.form || to_form(form, as: :enquiry),
          page_title: if(home, do: home.title, else: t("Unavailable")),
          similar_count: length(similar)
        )
        |> estimate(if(a.costs, do: a.costs.params, else: %{}))
        |> stream(:similar, similar, reset: true)

      :index ->
        {matches, error} =
          case Filter.apply_to(all, a.criteria) do
            {:ok, list} -> {list, nil}
            {:error, msg} -> {[], msg}
          end

        geotagged = Enum.filter(all, &Filter.point/1)
        pins = if a.show_map, do: Filter.pins(matches), else: []
        selected = Enum.find(pins, fn pin -> Enum.any?(pin.group, &(&1.id == a.focus_id)) end)
        visible = if selected, do: selected.group, else: matches

        socket
        |> assign(
          filter: to_form(a.criteria, as: :filter),
          error: error,
          areas: options(all, :area),
          types: for(type <- options(all, :property_type), do: {ui_text(type), type}),
          origins: options(geotagged, :area),
          pins: pins,
          pin: selected && selected.id,
          count: length(visible),
          total: length(all),
          search_saved: Enum.find(saved.searches, &(&1.criteria == a.criteria)),
          page_title: t("Homes in %{market}", market: a.market)
        )
        |> stream(:homes, visible, reset: true)

      :saved ->
        socket
        |> assign(page_title: t("Saved homes"), search_count: length(saved.searches))
        |> stream(:searches, saved.searches, reset: true)
        |> stream(:homes, saved.homes, reset: true)

      :compare ->
        chosen =
          if a.chosen,
            do: Enum.filter(a.chosen, &MapSet.member?(saved.ids, &1)),
            else: Enum.map(Enum.take(saved.homes, 4), & &1.id)

        socket
        |> assign(
          page_title: t("Compare homes"),
          chosen: chosen,
          comparing: Enum.filter(saved.homes, &(&1.id in chosen))
        )
        |> stream(:choices, saved.homes, reset: true)
    end
  end

  # Carry a public listing ID through navigation. Numbered pins can change as stock changes.
  defp results_query(%{show_map: true, criteria: filters}, focus) do
    query = Map.put(filters, "map", "1")
    if focus, do: Map.put(query, "at", focus), else: query
  end

  defp results_query(a, _), do: a.criteria

  defp options(homes, key),
    do: homes |> Enum.map(&Map.fetch!(&1, key)) |> Enum.uniq() |> Enum.sort()

  defp estimate(%{assigns: %{home: %{transaction: "rent", period: "month"} = h}} = socket, params) do
    {params, total} = Discovery.costs(h, params)
    assign(socket, costs: to_form(params, as: :costs), total_cost: total)
  end

  defp estimate(socket, _), do: assign(socket, costs: nil, total_cost: nil)

  def handle_event("costs", %{"costs" => p}, socket) when is_map(p),
    do: {:noreply, estimate(socket, p)}

  def handle_event("filter", %{"filter" => criteria}, socket) when is_map(criteria) do
    filters = Filter.criteria(criteria)
    query = if socket.assigns.show_map, do: Map.put(filters, "map", "1"), else: filters
    {:noreply, push_patch(socket, to: ~p"/?#{query}", replace: true)}
  end

  def handle_event("map", _, socket) do
    a = socket.assigns

    query =
      if a.show_map,
        do: Map.drop(a.criteria, ["near", "minutes"]),
        else: Map.put(a.criteria, "map", "1")

    {:noreply, push_patch(socket, to: ~p"/?#{query}", replace: true)}
  end

  def handle_event("pin", %{"id" => id}, socket) do
    a = socket.assigns
    pin = Enum.find(a.pins, &(&1.id == Dashboard.id(id)))
    focus = if pin && pin.id != a.pin, do: hd(pin.group).id
    {:noreply, push_patch(socket, to: ~p"/?#{results_query(a, focus)}", replace: true)}
  end

  def handle_event("favourite", %{"id" => id, "save" => value}, socket) do
    case Dashboard.id(id) do
      nil ->
        {:noreply, socket}

      listing_id ->
        changed(socket, Discovery.favourite(socket.assigns.visitor, listing_id, value == "true"))
    end
  end

  def handle_event("save_search", _, socket) do
    changed(socket, Discovery.save_search(socket.assigns.visitor, socket.assigns.criteria))
  end

  def handle_event("search", %{"id" => id, "action" => action}, socket) do
    case Dashboard.id(id) do
      nil ->
        {:noreply, socket}

      search_id ->
        changed(socket, Discovery.update_search(socket.assigns.visitor, search_id, action))
    end
  end

  def handle_event(
        "toggle_compare",
        %{"id" => id},
        %{assigns: %{live_action: :compare} = a} = socket
      ) do
    n = Dashboard.id(id)

    chosen =
      cond do
        n in a.chosen -> List.delete(a.chosen, n)
        length(a.chosen) < 4 and MapSet.member?(a.saved_ids, n) -> [n | a.chosen]
        true -> a.chosen
      end

    {:noreply, socket |> assign(:chosen, chosen) |> load()}
  end

  def handle_event(
        "enquire",
        %{"enquiry" => params},
        %{assigns: %{home: %{id: id}, received: false}} = socket
      ) do
    case CRM.intake(socket.assigns.agency_id, id, params) do
      {:ok, e} ->
        receipt = Square.Appointments.receipt(socket.assigns.visitor, e)

        {:noreply,
         assign(socket,
           received: true,
           next_visit:
             ~p"/visit/#{id}?#{Map.put(socket.assigns.visit_query, "receipt", receipt)}",
           error: nil
         )}

      {:error, :unavailable} ->
        {:noreply, assign(socket, home: nil)}

      {:error, reason} ->
        msg = if is_binary(reason), do: reason, else: t("Check your details, then try again.")
        {:noreply, assign(socket, error: msg, form: to_form(params, as: :enquiry))}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp changed(socket, {:ok, _}), do: {:noreply, load(socket)}

  defp changed(socket, {:error, message}) do
    msg = if is_binary(message), do: message, else: t("Could not save the change. Try again.")
    {:noreply, put_flash(socket, :error, msg)}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="sq-portfolio">
        <header class="sq-masthead">
          <a class="sq-wordmark" href="/">
            <img :if={@brand.logo} src={@brand.logo} alt="" />
            <span :if={!@brand.logo} aria-hidden="true"></span>{@brand.name}
          </a>
          <.link id="saved-homes" navigate="/saved">
            {t("Saved")}{if @saved_count > 0, do: " (#{@saved_count})"}
            <span :if={@alert_count > 0} class="badge">{t("%{count} new", count: @alert_count)}</span>
          </.link>
          <SquareWeb.Theme.picker />
          <a href="/today" class="sq-workspace">
            {t("Staff access")} <span aria-hidden="true">↗</span>
          </a>
        </header>
        <div :if={@live_action in [:saved, :compare]} class="sq-wrap ds-saved stack">
          <div class="page-head">
            <h1>{@page_title}</h1>
            <div class="actions">
              <.link navigate="/">{t("Browse homes")}</.link>
              <.link
                :if={@live_action == :saved && @saved_count > 1}
                navigate="/compare"
                id="compare-homes"
                class="button primary"
              >{t("Compare homes")}</.link>
            </div>
          </div>
          <%= if @live_action == :saved do %>
            <div :if={@search_count > 0}>
              <h2>{t("Saved searches")}</h2>
              <p class="muted">{t("Turn on alerts for new matches here on this browser.")}</p>
            </div>
            <section id="saved-searches" phx-update="stream">
              <div :for={{id, query} <- @streams.searches} id={id} class="ds-search">
                <div class="page-head">
                  <.link navigate={~p"/?#{query.criteria}"}>{query.label}</.link>
                  <div class="actions">
                    <button
                      id={"alerts-#{query.id}"}
                      phx-click="search"
                      phx-value-id={query.id}
                      phx-value-action={if query.enabled, do: "off", else: "on"}
                      aria-pressed={to_string(query.enabled)}
                    >
                      {if query.enabled, do: t("Turn off alerts"), else: t("Turn on alerts")}
                    </button>
                    <button
                      id={"remove-search-#{query.id}"}
                      phx-click="search"
                      phx-value-id={query.id}
                      phx-value-action="remove"
                    >{t("Remove")}</button>
                  </div>
                </div>
                <div :if={query.unread != []} class="row ds-alerts">
                  <strong>{t("New matches")}</strong>
                  <.link :for={home <- query.unread} navigate={"/homes/#{home.id}"}>{home.title}</.link>
                  <button phx-click="search" phx-value-id={query.id} phx-value-action="read">{t(
                    "Mark seen"
                  )}</button>
                </div>
              </div>
            </section>
            <p :if={@saved_count == 0} class="muted">
              {t("Tap a heart to keep a home on this browser. Only available homes appear here.")}
            </p>
            <section id="favourites" phx-update="stream" class="sq-homes">
              <.property_card
                :for={{id, h} <- @streams.homes}
                id={id}
                home={h}
                today={@today}
                saved={true}
                criteria={%{"from" => "saved"}}
              />
            </section>
          <% else %>
            <div :if={@saved_count > 1}>
              <p class="muted">{t("Choose up to four homes. Highlighted rows show differences.")}</p>
              <div class="row ds-choose" id="comparison-choices" phx-update="stream">
                <button
                  :for={{id, h} <- @streams.choices}
                  id={id}
                  phx-click="toggle_compare"
                  phx-value-id={h.id}
                  aria-pressed={to_string(h.id in @chosen)}
                  disabled={h.id not in @chosen && length(@chosen) >= 4}
                >{h.title}</button>
              </div>
            </div>
            <.comparison :if={length(@comparing) >= 2} homes={@comparing} />
            <p :if={length(@comparing) < 2}>{t("Choose at least two saved homes to compare.")}</p>
          <% end %>
        </div>
        <div :if={@live_action == :index} class="sq-wrap">
          <.form
            :if={@total > 0}
            for={@filter}
            phx-change="filter"
            phx-submit="filter"
            id="home-filters"
            role="search"
          >
            <div class="sq-title">
              <div>
                <h1>{@page_title}</h1>
                <p :if={@brand.tagline} class="muted">{@brand.tagline}</p>
              </div>
              <.input
                field={@filter[:q]}
                type="search"
                label={t("Search listings")}
                placeholder={t("Try “2 bed condo under RM3,000”")}
                maxlength="100"
                phx-debounce="220"
              />
            </div>
            <div class="sq-filters">
              <.input
                field={@filter[:transaction]}
                type="select"
                label={t("Looking to")}
                options={[{t("Buy or rent"), ""}, {t("For rent"), "rent"}, {t("For sale"), "sale"}]}
              />
              <.input
                field={@filter[:area]}
                type="select"
                label={t("Area")}
                prompt={t("All areas")}
                options={@areas}
              />
              <.input
                field={@filter[:space_type]}
                type="select"
                label={t("Space")}
                options={[{t("Any space"), ""}, {t("Whole home"), "whole"}, {t("Room"), "room"}]}
              />
              <.input
                field={@filter[:property_type]}
                type="select"
                label={t("Property type")}
                prompt={t("All types")}
                options={@types}
              />
              <.input
                field={@filter[:min]}
                type="number"
                min="0"
                step="0.01"
                phx-debounce="250"
                label={t("Min price (RM)")}
                placeholder={t("Any")}
              />
              <.input
                field={@filter[:max]}
                type="number"
                min="0"
                step="0.01"
                phx-debounce="250"
                label={t("Max price (RM)")}
                placeholder={t("Any")}
              />
            </div>
            <div class="sq-results">
              <strong id="listing-count" role="status">{tn("1 listing", "%{count} listings", @count)}</strong>
              <.link :if={map_size(@criteria) > 0} patch={~p"/"} class="sq-reset" id="clear-filters">{t(
                "Clear all"
              )}</.link>
              <button
                :if={@origins != []}
                id="show-map"
                type="button"
                phx-click="map"
                aria-expanded={to_string(@show_map)}
                aria-label={if @show_map, do: t("Close map"), else: t("Map & travel")}
              >
                <%= if @show_map do %>
                  {t("Close map")}
                <% else %>
                  <span class="ds-travel">{t("Map & travel")}</span>
                  <span class="ds-map-short">{t("Map")}</span>
                <% end %>
              </button>
              <button
                :if={!@search_saved && !@error}
                type="button"
                id="save-search"
                phx-click="save_search"
              >{t("Save search")}</button>
              <.link
                :if={@search_saved}
                id="saved-search"
                navigate={"/saved#searches-#{@search_saved.id}"}
              >
                {if @search_saved.enabled, do: t("Alerts on"), else: t("Saved · Manage alerts")}
              </.link>
              <.link :if={@saved_count > 1} navigate="/compare" id="compare-homes">{t("Compare")}</.link>
              <.input
                field={@filter[:sort]}
                type="select"
                aria-label={t("Sort listings")}
                options={[
                  {t("Sort by"), ""},
                  {t("Lowest price"), "low"},
                  {t("Highest price"), "high"},
                  {t("Available first"), "available"}
                ]}
              />
            </div>
            <.area_map :if={@show_map} pins={@pins} pin={@pin} origins={@origins} filter={@filter} />
          </.form>
          <p :if={@error} role="alert" class="error">{@error}</p>
          <section id="portfolio" phx-update="stream" class="sq-homes">
            <.property_card
              :for={{id, h} <- @streams.homes}
              id={id}
              home={h}
              today={@today}
              saved={MapSet.member?(@saved_ids, h.id)}
              criteria={@results_query}
            />
          </section>
          <div :if={@count == 0 && !@error} class="sq-empty">
            <h1 :if={@total == 0}>
              {t("No homes are available in %{market} right now.", market: @market)}
            </h1>
            <h2 :if={@total > 0}>{t("No homes match these filters.")}</h2>
            <.link :if={@total > 0} patch={~p"/"} class="button primary">{t("Show all listings")}</.link>
          </div>
        </div>
        <div :if={@live_action == :show} class="sq-wrap">
          <div :if={!@received} class="sq-back">
            <.link :if={@params["from"] == "saved"} id="back-to-results" navigate="/saved">← {t(
              "Saved homes"
            )}</.link>
            <.link
              :if={@params["from"] != "saved"}
              id="back-to-results"
              navigate={~p"/?#{@results_query}"}
            >
              ← {if map_size(@results_query) == 0, do: t("All homes"), else: t("Back to results")}
            </.link>
            <div :if={@home} class="sq-share">
              <.favourite home={@home} saved={MapSet.member?(@saved_ids, @home.id)} />
              <a class="button" id="brochure" href={"/brochure/#{@home.id}"}>{t("Brochure")}</a>
              <button
                id="copy-home-link"
                phx-hook=".CopyHomeLink"
                data-copied={t("Link copied")}
                type="button"
              >{t("Copy link")}</button>
              <input id="home-link" aria-label={t("Public link")} type="text" readonly hidden />
              <script :type={Phoenix.LiveView.ColocatedHook} name=".CopyHomeLink">
                export default {
                  mounted() {
                    this.el.addEventListener("click", async () => {
                      const publicLink = location.origin + location.pathname
                      try {
                        await navigator.clipboard.writeText(publicLink)
                        this.el.textContent = this.el.dataset.copied
                      } catch {
                        const input = document.getElementById("home-link")
                        input.value = publicLink
                        input.hidden = false
                        input.select()
                      }
                    })
                  }
                }
              </script>
            </div>
          </div>
          <div :if={@received} id="enquiry-received" role="status" class="sq-empty">
            <h1>{t("Enquiry received")}</h1>
            <p :if={@home}>{@home.title}</p>
            <div class="receipt-next">
              <a :if={@home} id="add-viewing" class="button primary" href={@next_visit}>{t(
                "Choose a viewing time"
              )}</a>
              <a href={if @params["from"] == "saved", do: "/saved", else: ~p"/?#{@results_query}"}>{t(
                "Browse other homes"
              )}</a>
            </div>
          </div>
          <div :if={!@home && !@received} id="listing-unavailable" class="sq-empty">
            <h1>{t("This listing is no longer available.")}</h1>
            <p>{t("No enquiry has been recorded.")}</p>
            <a href={if @params["from"] == "saved", do: "/saved", else: ~p"/?#{@results_query}"}>{t(
              "See available homes"
            )}</a>
          </div>
          <div :if={@home && !@received} class="sq-detail">
            <.home_details home={@home} today={@today}>
              <:action>
                <div class="ds-book">
                  <a
                    class="button primary"
                    id="book-visit"
                    href={~p"/visit/#{@home.id}?#{@visit_query}"}
                  >{t("Request a viewing")}</a>
                  <a class="button sq-mobile-action" href="#public-enquiry">{t("Enquire")}</a>
                </div>
              </:action>
              <:extra>
                <.move_in_cost :if={@costs} form={@costs} home={@home} total={@total_cost} />
              </:extra>
            </.home_details>
            <div class="sq-enquiry">
              <.form
                for={@form}
                id="public-enquiry"
                aria-label={t("Property enquiry")}
                phx-submit="enquire"
                class="sq-fields"
              >
                <h2>{t("Ask the agent")}</h2>
                <div :if={@profile} class="ds-agent">
                  <strong>{@profile.name}</strong>
                  · {@profile.ren}
                  <div :if={@profile.phone}>{@profile.phone}</div>
                </div>
                <p>
                  {t("Leave your name and either an email or phone number.")}
                </p>
                <.input
                  field={@form[:name]}
                  label={t("Your name")}
                  autocomplete="name"
                  required
                  maxlength="100"
                />
                <.input
                  field={@form[:email]}
                  type="email"
                  label={t("Email")}
                  autocomplete="email"
                />
                <.input
                  field={@form[:phone]}
                  type="tel"
                  label={t("Phone")}
                  autocomplete="tel"
                />
                <.input
                  field={@form[:message]}
                  type="textarea"
                  rows="2"
                  label={t("Message")}
                  placeholder={t("When could I view this property?")}
                />
                <div class="sq-pair">
                  <.input
                    field={@form[:budget]}
                    type="number"
                    step="0.01"
                    min="0.01"
                    label={t("Budget (RM)")}
                  />
                  <.input
                    field={@form[:move_in]}
                    type="date"
                    label={t("Move-in date")}
                    min={Date.to_iso8601(@today)}
                  />
                </div>
                <.input field={@form[:areas]} label={t("Preferred areas")} />
                <p :if={@error} class="error" role="alert">{@error}</p>
                <button
                  id="submit-enquiry"
                  class="primary"
                  type="submit"
                  phx-disable-with={t("Recording…")}
                >{t("Send enquiry")}</button>
              </.form>
            </div>
          </div>
          <div :if={@home && !@received && @similar_count > 0} class="ds-similar">
            <h2>{t("Similar homes")}</h2>
            <section id="similar-homes" phx-update="stream" class="sq-homes">
              <.property_card
                :for={{id, h} <- @streams.similar}
                id={id}
                home={h}
                today={@today}
                saved={MapSet.member?(@saved_ids, h.id)}
                criteria={@results_query}
              />
            </section>
          </div>
        </div>
        <footer :if={@brand.phone} class="sq-footer">{@brand.name} · {@brand.phone}</footer>
      </div>
    </Layouts.app>
    """
  end
end
