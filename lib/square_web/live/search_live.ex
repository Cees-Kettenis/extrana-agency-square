defmodule SquareWeb.SearchLive do
  use SquareWeb, :live_view
  alias Square.{CRM, Inventory, Maintenance, Passport, Recent, Scope, Viewings, Rentals}

  @actions [
    {t_mark("Add an enquiry"), t_mark("Lead, buyer or renter"), "/enquiries?new=1"},
    {t_mark("Book a viewing"), t_mark("Calendar appointments"), "/calendar/new"},
    {t_mark("New contact"), t_mark("Contacts"), "/contacts?new=1"},
    {t_mark("Plan visits"), t_mark("Travel and calendar export"), "/planner"},
    {t_mark("Create a listing"), t_mark("New property for rent or sale"), "/listings/new"},
    {t_mark("Write a message"), t_mark("WhatsApp campaigns and permissions"), "/messages"},
    {t_mark("Draft with help"), t_mark("Assistant, translation and documents"), "/assistant"},
    {t_mark("Find opportunities"), t_mark("Inbox, mentions and suggested follow-ups"), "/inbox"},
    {t_mark("Record a repair"), t_mark("Maintenance and expenses"), "/maintenance"},
    {t_mark("Open a property"), t_mark("History, documents and inspections"), "/properties"},
    {t_mark("Open a tenancy"), t_mark("Rent payments and renewals"), "/rentals"},
    {t_mark("Review commissions"), t_mark("Agent fees and splits"), "/commissions"},
    {t_mark("Share a portal"), t_mark("Open an owner or tenant contact"), "/contacts"},
    {t_mark("Change password"), t_mark("My account and sign out"), "/account"}
  ]
  @management [
    {t_mark("Invite a teammate"), t_mark("Team, access and roles"), "/team?invite=1"},
    {t_mark("Arrange cover"), t_mark("Leave and handover"), "/coverage"},
    {t_mark("Import or export"), t_mark("Spreadsheet CSV and bulk changes"), "/transfer"},
    {t_mark("Edit agency"), t_mark("Brand, logo and subscription"), "/agency"}
  ]

  def handle_params(params, _, socket) do
    text = String.trim(to_string(params["q"] || "")) |> String.slice(0, 100)
    {:noreply, socket |> assign(page_title: t("Search"), query: text) |> refresh()}
  end

  def handle_event("clear", _, socket) do
    Recent.clear(socket.assigns.current_scope)
    {:noreply, refresh(socket)}
  end

  def refresh(socket) do
    %{current_scope: s, query: q} = socket.assigns

    rows =
      if q == "" do
        Recent.list(s)
      else
        records =
          for context <- [CRM, Inventory, Passport, Rentals, Viewings, Maintenance],
              r <- context.search(s, q),
              do: r

        actions = @actions ++ if(Scope.manager?(s), do: @management, else: [])

        shortcuts =
          for {title, detail, path} <- actions,
              String.contains?(
                String.downcase(Enum.join([title, detail, ui_text(title), ui_text(detail)], " ")),
                String.downcase(q)
              ),
              do: %{title: ui_text(title), detail: ui_text(detail), path: path, type: t("Action")}

        records ++ shortcuts
      end

    rows =
      for r <- Enum.uniq_by(rows, & &1.path) do
        type = r.path |> String.split(["/", "?"], trim: true) |> hd() |> String.capitalize()

        Map.merge(r, %{
          id: Base.url_encode64(r.path, padding: false),
          type: Map.get(r, :type, ui_text(type))
        })
      end

    socket |> assign(empty: rows == []) |> stream(:results, rows, reset: true)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} search_query={@query}>
      <div class="stack">
        <div class="page-head">
          <h1>
            {if @query == "",
              do: t("Recently opened"),
              else: t("Results for “%{query}”", query: @query)}
          </h1>
          <a :if={@query != ""} id="clear-search" href="/search">{t("Clear search")}</a>
          <button :if={@query == "" and !@empty} id="clear-recent" phx-click="clear">{t(
            "Clear history"
          )}</button>
        </div>
        <div :if={@query == "" or @empty} id="search-actions" class="actions">
          <.link class="button" navigate="/enquiries?new=1">{t("New enquiry")}</.link>
          <.link class="button" navigate="/calendar/new">{t("Book a viewing")}</.link>
          <.link class="button" navigate="/contacts?new=1">{t("New contact")}</.link>
          <.link class="button" navigate="/listings/new">{t("Create a listing")}</.link>
        </div>
        <section class="panel">
          <p :if={@empty} class="empty">
            {if @query != "", do: t("No matches.")} {t(
              "Try a name, property or action like “book” in the search bar."
            )}
          </p>
          <div class="records" id="results" phx-update="stream">
            <a :for={{id, r} <- @streams.results} id={id} href={r.path}><small>{r.type}</small><strong>{r.title}</strong><span>{r.detail}</span></a>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
