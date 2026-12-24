defmodule SquareWeb.InboxLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Insights, Scope}

  @tabs [
    {"active", t_mark("For you")},
    {"notes", t_mark("Team notes")},
    {"snoozed", t_mark("Snoozed")},
    {"dismissed", t_mark("Dismissed")}
  ]

  @impl true
  def handle_params(params, _, socket) do
    tab = if List.keymember?(@tabs, params["tab"], 0), do: params["tab"], else: "active"

    {:noreply,
     socket
     |> assign(page_title: t("Inbox"), params: params, tabs: @tabs, tab: tab, error: nil)
     |> new_note()
     |> refresh()}
  end

  def refresh(%{assigns: %{current_scope: s, params: %{"record" => type} = params}} = socket) do
    case Insights.thread(s, type, params["id"]) do
      nil ->
        socket
        |> put_flash(:error, t("You no longer have access to these notes."))
        |> push_patch(to: "/inbox")

      data ->
        socket
        |> assign(
          subject: data.subject,
          colleagues: data.colleagues,
          names: data.names,
          unread: data.unread,
          empty: data.notes == [],
          page_title: t("Team notes")
        )
        |> stream(:notes, data.notes, reset: true)
    end
  end

  def refresh(%{assigns: %{current_scope: s, tab: "notes"}} = socket) do
    threads = Insights.recent(s)

    socket
    |> assign(subject: nil, empty: threads == [], names: Scope.names(s))
    |> stream(:threads, threads, reset: true)
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    items = Insights.list(s, socket.assigns.tab)

    socket
    |> assign(subject: nil, empty: items == [], names: Scope.names(s))
    |> stream(:suggestions, items, reset: true)
  end

  @impl true
  def handle_event("choose", %{"key" => key, "action" => action}, socket) do
    case Insights.choose(socket.assigns.current_scope, key, action) do
      {:ok, _} ->
        {:noreply, refresh(socket)}

      _ ->
        {:noreply,
         socket |> put_flash(:error, t("This item has changed. Check your inbox.")) |> refresh()}
    end
  end

  def handle_event(
        "post",
        %{"note" => %{"request_id" => request} = attrs},
        %{assigns: %{request_id: request, subject: %{id: id, type: type}}} = socket
      ) do
    case Insights.post(socket.assigns.current_scope, type, id, attrs, request) do
      {:ok, _} ->
        {:noreply, socket |> new_note() |> refresh()}

      {:error, error} when is_binary(error) ->
        {:noreply, assign(socket, form: to_form(attrs, as: :note), error: error)}

      _ ->
        {:noreply, socket |> put_flash(:error, t("Unable to save this note.")) |> refresh()}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp new_note(socket),
    do:
      assign(socket, form: to_form(%{}, as: :note), request_id: Ecto.UUID.generate(), error: nil)

  defp open_label("enquiry"), do: t("Open enquiry")
  defp open_label("booking"), do: t("Open booking")
  defp open_label("property"), do: t("Open property")
  defp open_label("contact"), do: t("Open contact")
  defp open_label("listing"), do: t("Open listing")
  defp open_label("tenancy"), do: t("Open tenancy")

  defp stamp(dt), do: local_date(Clock.local(dt), "%-d %b %Y · %H:%M")
  defp empty("snoozed"), do: t("Nothing snoozed.")
  defp empty("dismissed"), do: t("No dismissed items still apply.")
  defp empty(_), do: t("You’re caught up. Mentions and suggestions appear here.")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="inbox">
      <div class="inbox stack">
        <%= if @subject do %>
          <div class="page-head">
            <div>
              <.link patch="/inbox?tab=notes">← {t("Team notes")}</.link>
              <h1>{@subject.title}</h1>
            </div>
            <.link class="button" navigate={@subject.link}>{open_label(@subject.type)}</.link>
          </div>
          <.form id="team-note" for={@form} phx-submit="post" class="panel stack">
            <div class="stack" id={"note-fields-#{@request_id}"}>
              <input type="hidden" name="note[request_id]" value={@request_id} />
              <.input
                field={@form[:body]}
                type="textarea"
                rows="3"
                required
                maxlength="1500"
                label={t("Team note")}
                placeholder={t("What should a colleague know?")}
              />
              <div class="inbox-composer">
                <.input
                  :if={@colleagues != []}
                  field={@form[:mention_id]}
                  type="select"
                  options={@colleagues}
                  label={t("Mention a colleague")}
                  prompt={t("No notification")}
                />
                <button id="post-team-note" class="primary" phx-disable-with={t("Posting…")}>{t(
                  "Post note"
                )}</button>
              </div>
            </div>
            <small>{t("Visible to managers and colleagues with access to this record.")}</small>
            <p :if={@error} class="error" role="alert">{@error}</p>
          </.form>
          <div id="team-notes" class="inbox-rows" phx-update="stream">
            <article :for={{id, n} <- @streams.notes} id={id} class="inbox-note">
              <div class="page-head">
                <div class="actions">
                  <strong>{@names[n.author_id]}</strong>
                  <span :if={n.mention_id} class="badge">@{@names[n.mention_id]}</span>
                  <small>{stamp(n.at)}</small>
                </div>
                <button
                  :if={"mention-#{n.id}" in @unread}
                  id={"read-note-#{n.id}"}
                  phx-click="choose"
                  phx-value-key={"mention-#{n.id}"}
                  phx-value-action="dismiss"
                >{t("Mark read")}</button>
              </div>
              <p>{n.body}</p>
            </article>
          </div>
        <% else %>
          <div class="page-head">
            <h1>{t("Inbox")}</h1>
            <nav class="inbox-tabs" aria-label={t("Inbox views")}>
              <.link
                :for={{key, label} <- @tabs}
                id={"inbox-#{key}"}
                patch={if key == "active", do: "/inbox", else: "/inbox?tab=#{key}"}
                aria-current={@tab == key && "page"}
              >{ui_text(label)}</.link>
            </nav>
          </div>
          <%= if @tab == "notes" do %>
            <p :if={@empty} class="panel empty">
              {t("Open a record and choose Team notes to start a conversation.")}
              <.link navigate="/enquiries">{t("View enquiries")}</.link>
            </p>
            <div id="team-threads" class="inbox-rows" phx-update="stream">
              <.link
                :for={{id, row} <- @streams.threads}
                id={id}
                patch={row.subject.path}
                class="inbox-thread"
              >
                <div class="page-head">
                  <div class="actions">
                    <span class="badge">{Square.Activity.record_label(row.subject.type)}</span><strong>{row.subject.title}</strong>
                  </div>
                  <small>{stamp(row.note.at)}</small>
                </div>
                <p>{@names[row.note.author_id]} · {String.slice(row.note.body, 0, 160)}</p>
              </.link>
            </div>
          <% else %>
            <p :if={@empty} class="panel empty" id="inbox-empty">{empty(@tab)}</p>
            <div id="inbox-items" class="inbox-rows" phx-update="stream">
              <article :for={{id, row} <- @streams.suggestions} id={id} class="inbox-item">
                <div class="inbox-content">
                  <div class="actions">
                    <span class="badge">{row.category}</span>
                    <small :if={row.pinned}>{t("Pinned")}</small>
                    <small :if={@tab == "snoozed"}>{t("Returns %{date}",
                      date: local_date(row.until, "%-d %b %Y")
                    )}</small>
                    <small :if={
                      Scope.manager?(@current_scope) && row.agent_id &&
                        !String.starts_with?(row.id, "mention-")
                    }>
                      {@names[row.agent_id]}
                    </small>
                  </div>
                  <h2>{row.title}</h2>
                  <p>{row.detail}</p>
                </div>
                <div class="inbox-controls">
                  <.link id={"open-#{row.id}"} class="button" navigate={row.path}>{row.action}</.link>
                  <div :if={@tab == "active"} class="actions">
                    <button
                      id={"pin-#{row.id}"}
                      phx-click="choose"
                      phx-value-key={row.id}
                      phx-value-action={if row.pinned, do: "reset", else: "pin"}
                    >{if row.pinned, do: t("Unpin"), else: t("Pin")}</button>
                    <button
                      id={"snooze-#{row.id}"}
                      phx-click="choose"
                      phx-value-key={row.id}
                      phx-value-action="snooze"
                      title={t("Snooze until tomorrow")}
                    >{t("Snooze 1 day")}</button>
                    <button
                      id={"dismiss-#{row.id}"}
                      phx-click="choose"
                      phx-value-key={row.id}
                      phx-value-action="dismiss"
                    >{if String.starts_with?(row.id, "mention-"),
                      do: t("Mark read"),
                      else: t("Dismiss")}</button>
                  </div>
                  <button
                    :if={@tab != "active"}
                    id={"restore-#{row.id}"}
                    phx-click="choose"
                    phx-value-key={row.id}
                    phx-value-action="reset"
                  >{t("Restore")}</button>
                </div>
              </article>
            </div>
          <% end %>
        <% end %>
      </div>
    </Layouts.app>
    """
  end
end
