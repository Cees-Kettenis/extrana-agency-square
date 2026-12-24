defmodule SquareWeb.PortalAccessLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Portals}

  def mount(%{"id" => id}, _, socket) do
    {:ok, socket |> assign(id: id, page_title: t("Portal access"), issued: nil) |> refresh()}
  end

  def refresh(socket) do
    %{id: id, current_scope: scope, issued: issued} = socket.assigns
    access = Portals.access(scope, id)

    issued =
      if access && issued do
        case Portals.resolve(issued.token) do
          {:ok, %{contact_id: person}} when person == access.id -> issued
          _ -> nil
        end
      end

    assign(socket, access: access, issued: issued)
  end

  def handle_event("issue", %{"role" => role}, socket) do
    case Portals.issue(socket.assigns.current_scope, socket.assigns.id, role) do
      {:ok, token} ->
        url = SquareWeb.Endpoint.url() <> "/portal/" <> token

        {:noreply,
         socket
         |> clear_flash()
         |> assign(:issued, %{role: role, token: token, url: url})
         |> refresh()}

      _ ->
        unavailable(socket)
    end
  end

  def handle_event("revoke", %{"role" => role}, socket) do
    case Portals.revoke(socket.assigns.current_scope, socket.assigns.id, role) do
      {:ok, :revoked} ->
        {:noreply, socket |> refresh() |> put_flash(:info, t("Portal access revoked."))}

      _ ->
        unavailable(socket)
    end
  end

  defp unavailable(socket) do
    {:noreply,
     socket
     |> refresh()
     |> put_flash(:error, t("This link is unavailable. Check the contact's current assignment."))}
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="contacts">
      <div :if={@access} class="stack portal-access">
        <div>
          <.link navigate={"/contacts/#{@access.id}"}>← {@access.name}</.link>
          <h1>{t("Portal access")}</h1>
        </div>
        <section :for={entry <- @access.entries} id={"access-#{entry.role}"} class="panel stack">
          <div>
            <h2>{if entry.role == "owner", do: t("Owner portal"), else: t("Tenant portal")}</h2>
            <p class="muted">
              {if entry.role == "owner",
                do: t("View properties, rent statements and shared files. Review repair quotes."),
                else: t("View tenancies, payments and shared files. Report repairs.")}
            </p>
          </div>
          <p :if={entry.expires} class="row">
            <span :if={entry.active} class="badge success">{t("Active")}</span>
            <span :if={!entry.active} class="badge">{t("Paused · staff access changed")}</span>
            {t("Expires %{date} at %{time} MYT",
              date: local_date(Clock.local(entry.expires), "%-d %b %Y"),
              time: local_date(Clock.local(entry.expires), "%H:%M")
            )}
          </p>
          <p :if={!entry.can_issue}>
            {t("Ask a manager to create a link. Another agent manages some of these records.")}
          </p>
          <div :if={@issued && @issued.role == entry.role} class="stack">
            <.input
              id="portal-url"
              name="portal-url"
              label={t("Private link")}
              readonly
              value={@issued.url}
            />
            <div class="actions">
              <button
                type="button"
                class="primary"
                id="copy-portal"
                data-source="portal-url"
                phx-click={JS.dispatch("square:copy")}
              >{t("Copy link")}</button>
              <a href={@issued.url} target="_blank" rel="noopener noreferrer">{t("Open portal")} ↗</a>
            </div>
            <p class="muted">
              {t(
                "Copy this link before leaving. Only share it with %{name}. Anyone with the link can use it.",
                name: @access.name
              )}
            </p>
          </div>
          <div class="actions">
            <button
              :if={entry.can_issue && !(@issued && @issued.role == entry.role)}
              id={"issue-#{entry.role}"}
              class="primary"
              phx-click="issue"
              phx-value-role={entry.role}
              phx-disable-with={t("Creating…")}
              data-confirm={
                if entry.expires, do: t("Replace the current link? It will stop working immediately.")
              }
            >{if entry.expires, do: t("Replace link"), else: t("Create 7-day link")}</button>
            <button
              :if={entry.expires}
              id={"revoke-#{entry.role}"}
              class="danger"
              phx-click="revoke"
              phx-value-role={entry.role}
              data-confirm={t("Revoke this link immediately?")}
            >{t("Revoke access")}</button>
          </div>
        </section>
      </div>
      <section :if={!@access} class="panel stack" id="access-unavailable">
        <h1>{t("Portal unavailable")}</h1>
        <p>{t("Choose an assigned owner or tenant.")}</p>
        <.link navigate="/contacts">{t("Go to contacts")}</.link>
      </section>
    </Layouts.app>
    """
  end
end
