defmodule SquareWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use SquareWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  embed_templates "layouts/*"

  @links [
    {"today", t_mark("Today"), "M4 4h6v6H4z M14 4h6v6h-6z M4 14h6v6H4z M14 14h6v6h-6z"},
    {"inbox", t_mark("Inbox"), "bell"},
    {"enquiries", t_mark("Enquiries"),
     "M3 13l3-9h12l3 9v6a1 1 0 0 1-1 1H4a1 1 0 0 1-1-1z M3 13h5l2 3h4l2-3h5"},
    {"calendar", t_mark("Calendar"),
     "M4 5h16v16H4z M4 10h16 M8 3v4 M16 3v4 M8 14h2 M14 14h2 M8 17h2"},
    {"contacts", t_mark("Contacts"),
     "M14 21v-2a5 5 0 0 0-5-5H7a5 5 0 0 0-5 5v2 M8 3a4 4 0 1 0 .01 0 M16 4a4 4 0 0 1 0 7 M17 14a6 6 0 0 1 5 6"},
    {"owners", t_mark("Owner leads"), "M8 15a6 6 0 1 1 4-5l9 0v4h-3v3h-4l-2-3z M6 10h.1"},
    {"messages", t_mark("Messages"),
     "M21 11a9 9 0 0 1-13 8l-6 2 2-6a9 9 0 1 1 17-4z M8 10h8 M8 14h5"},
    {"assistant", t_mark("Writing assistant"), "pencil"},
    {"properties", t_mark("Properties"), "building"},
    {"listings", t_mark("Listings"), "M3 10l9-7 9 7 M5 9v12h14V9 M10 21v-7h4v7"},
    {"rentals", t_mark("Rentals"),
     "M4 5h14v4H4a2 2 0 0 1 0-4 M2 7v12a2 2 0 0 0 2 2h17V9h-3 M21 13h-6v4h6"},
    {"maintenance", t_mark("Repairs"), "wrench"},
    {"commissions", t_mark("Commissions"), "banknotes"},
    {"activity", t_mark("Activity"), "M3 12a9 9 0 1 0 2-6L3 8 M3 3v5h5 M12 7v5l3 2"},
    {"team", t_mark("Team & roles"),
     "M3 21v-2a5 5 0 0 1 5-5h4a5 5 0 0 1 5 5v2 M10 3a4 4 0 1 0 .01 0 M17 10l2 2 4-5"},
    {"agency", t_mark("Agency profile"), "storefront"},
    {"operations", t_mark("Scheduled work"),
     "M3 7h4 M11 7h10 M3 17h10 M17 17h4 M7 5h4v4H7z M13 15h4v4h-4z"},
    {"demo", t_mark("Demo controls"),
     "M3 7h4 M11 7h10 M3 17h10 M17 17h4 M7 5h4v4H7z M13 15h4v4h-4z"}
  ]

  attr :flash, :map, required: true
  attr :current_scope, :map, default: nil
  attr :search_query, :string, default: ""
  attr :active, :string, default: ""
  slot :inner_block, required: true

  def app(assigns) do
    assigns =
      assign(assigns,
        links:
          Enum.reject(@links, fn {key, _, _} ->
            (key == "operations" and Square.Scope.enabled?()) or
              (key in ["team", "operations", "agency"] and
                 !match?(%{role: :manager}, assigns.current_scope)) or
              (key == "demo" and !Square.Scope.enabled?())
          end),
        unread: assigns.current_scope && Square.Insights.unread_count(assigns.current_scope),
        market: market(),
        agency: assigns.current_scope && Square.Accounts.agency_name()
      )

    ~H"""
    <div :if={@current_scope} class="shell">
      <a href="#workspace" class="skip-link">{t("Skip to content")}</a>
      <aside class="rail">
        <a href="/today" class="brand"><img src="/images/mark.svg" width="33" height="33" alt="" />Agency Square</a>
        <button
          id="mobile-nav"
          aria-expanded="false"
          aria-controls="navigation"
          phx-click={
            JS.toggle_class("expanded", to: "#navigation")
            |> JS.toggle_attribute({"aria-expanded", "true", "false"})
          }
        >
          {t("Menu")}
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 5h18 M3 12h18 M3 19h18" /></svg>
        </button>
        <nav id="navigation" aria-label={t("Workspace")}>
          <%= for {item,label,path} <- @links do %>
            <span :if={item in ["today", "properties", "commissions"]} class="nav-group">{%{
              "today" => t("Workspace"),
              "properties" => t("Portfolio"),
              "commissions" => t("Agency")
            }[item]}</span>
            <a
              href={"/"<>item}
              aria-current={item == @active && "page"}
              class={item == @active && "active"}
            >
              <svg :if={String.starts_with?(path, "M")} viewBox="0 0 24 24" aria-hidden="true"><path d={
                path
              } /></svg>
              <.icon :if={!String.starts_with?(path, "M")} name={"hero-" <> path} class="nav-icon" />{ui_text(
                label
              )}
              <span
                :if={item == "inbox" && @unread > 0}
                class="mention-count"
                title={t("Unread mentions")}
              >{@unread}</span>
            </a>
          <% end %>
        </nav>
        <div class="branch"><strong>{@agency}</strong><span>{@market}</span></div>
      </aside>
      <div class="workspace">
        <header class="topbar">
          <.form for={%{}} action="/search" method="get" id="global-search" role="search">
            <button
              class="search-submit"
              title={t("Search or show recent records")}
              aria-label={t("Search or show recent records")}
            ><svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="10" cy="10" r="7" /><path d="M15 15l6 6" /></svg></button>
            <input
              type="search"
              placeholder={t("Search…")}
              name="q"
              value={@search_query}
              aria-label={t("Search workspace")}
              maxlength="100"
            />
            <kbd>/</kbd>
          </.form>
          <a href="/" target="_blank" rel="noopener" class="visit-site" title={t("Public site")}>{t(
            "Public site"
          )}
          <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M10 5H4v15h15v-6 M12 12l9-9 M14 3h7v7" /></svg></a>
          <SquareWeb.Theme.picker />
          <a href="/account" class="identity" title={t("My account")}>
            <span class="avatar">{initials(@current_scope.name)}</span>
            <span><strong>{@current_scope.name}</strong><small>{if @current_scope.role == :manager,
              do: t("Manager"),
              else: t("Agent")}</small></span>
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
          </a>
        </header>
        <main id="workspace" class="content">{render_slot(@inner_block)}</main>
      </div>
    </div>
    <main :if={!@current_scope} class="public">{render_slot(@inner_block)}</main>
    <.flash_group flash={@flash} />
    """
  end

  def market do
    case Application.fetch_env!(:square, :market) do
      "Malaysia" -> t("Malaysia")
      region -> region
    end
  end

  def initials(name), do: name |> String.split() |> Enum.take(2) |> Enum.map_join(&String.first/1)

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        id="client-error"
        kind={:error}
        title={t("We can't find the internet")}
        phx-disconnected={
          show(".phx-client-error #client-error")
          |> JS.remove_attribute("hidden", to: ".phx-client-error #client-error")
        }
        phx-connected={hide("#client-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {t("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>

      <.flash
        id="server-error"
        kind={:error}
        title={t("Something went wrong!")}
        phx-disconnected={
          show(".phx-server-error #server-error")
          |> JS.remove_attribute("hidden", to: ".phx-server-error #server-error")
        }
        phx-connected={hide("#server-error") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {t("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end
end
