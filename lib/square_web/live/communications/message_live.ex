defmodule SquareWeb.MessageLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Communications, CRM, Inventory, Scope}

  @tabs [
    {t_mark("Marketing"), "compose"},
    {t_mark("Outbox"), "outbox"},
    {t_mark("Permissions"), "permissions"},
    {t_mark("Templates"), "templates"}
  ]
  @audiences [
    {t_mark("All owners"), "owner"},
    {t_mark("All prospective renters"), "renter"},
    {t_mark("All buyers"), "buyer"},
    {t_mark("All tenants"), "tenant"}
  ]

  @default_source t_mark("Contact request")

  @impl true
  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(page_title: t("Messages"), tabs: @tabs, review: nil, form: nil)
     |> stream_configure(:messages, dom_id: &"message-#{&1.id}")}
  end

  @impl true
  def handle_params(params, _, socket) do
    tab = params["tab"] || "compose"
    purpose = params["purpose"] || "marketing"
    requested = params["contact_id"] || params["id"]
    tab = if tab in ~w(compose outbox permissions templates), do: tab, else: "compose"
    purpose = if purpose in ~w(marketing rent viewing), do: purpose, else: "marketing"

    socket =
      assign(socket,
        prepared: nil,
        tab: tab,
        purpose: purpose,
        requested: requested,
        filter:
          if(params["filter"] in ~w(marketing rent viewing), do: params["filter"], else: "all"),
        form: nil,
        review: nil,
        template_form: to_form(%{}, as: "template")
      )

    {:noreply, refresh(socket)}
  end

  # An intervening change can invalidate the number, assignment or permission.
  def refresh(socket), do: socket |> assign(prepared: nil) |> load()

  defp load(socket) do
    %{current_scope: s, requested: id, tab: tab, purpose: purpose} = socket.assigns
    contacts = CRM.contacts(s)
    selected = id && Enum.find(contacts, &(to_string(&1.id) == id))

    if id && !selected do
      socket
      |> put_flash(:error, t("That contact is unavailable."))
      |> push_navigate(to: "/messages")
    else
      templates = Communications.templates(s)
      now = Clock.now(s)

      socket =
        assign(socket,
          now: now,
          selected: selected,
          templates: templates,
          agents: Scope.names(s)
        )

      case tab do
        "compose" ->
          defaults = %{
            "segment" => if(selected, do: "contact:#{id}", else: "owner"),
            "body" => if(templates == [], do: "", else: hd(templates).body)
          }

          audience =
            Enum.map(@audiences, fn {label, key} -> {ui_text(label), key} end) ++
              Enum.map(contacts, &{&1.name, "contact:#{&1.id}"})

          listings = Inventory.published(s.agency_id) |> Enum.map(&{&1.title, &1.id})

          assign(socket,
            audience: audience,
            listings: listings,
            form: socket.assigns.form || to_form(defaults, as: "draft")
          )

        "outbox" ->
          items =
            if selected,
              do: Communications.for_contact(s, selected.id),
              else: Communications.messages(s)

          filter = socket.assigns.filter
          items = if filter == "all", do: items, else: Enum.filter(items, &(&1.purpose == filter))

          rows =
            Enum.map(items, fn m ->
              contact = CRM.contact(s, m.recipient_id)

              %{
                id: m.id,
                m: m,
                prepared: m.id == socket.assigns.prepared and is_nil(m.manual_at),
                name: contact.name,
                text:
                  if(m.purpose == "marketing", do: m.body, else: Communications.content(s, m)),
                reply_form: to_form(%{}, as: "reply", id: "reply-#{m.id}")
              }
            end)

          socket |> assign(empty: rows == []) |> stream(:messages, rows, reset: true)

        "permissions" ->
          events =
            Communications.permissions(s)
            |> Enum.filter(&(&1.purpose == purpose))
            |> Enum.group_by(& &1.contact_id)

          rows =
            for c <- contacts do
              history = Map.get(events, c.id, [])
              latest = List.first(history)

              state = Communications.permission_state(c, purpose, latest)

              %{
                id: c.id,
                c: c,
                history: history,
                latest: latest,
                state: state,
                granted: state in [:granted, :service],
                form:
                  to_form(%{"source" => ui_text(@default_source)},
                    id: "source-#{c.id}",
                    as: "decision"
                  )
              }
            end

          socket |> assign(empty: rows == []) |> stream(:permissions, rows, reset: true)

        "templates" ->
          socket
      end
    end
  end

  @impl true
  def handle_event("edit", %{"draft" => params}, socket) do
    {:noreply, assign(socket, form: to_form(params, as: "draft"), review: nil)}
  end

  def handle_event("use-template", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.templates, &(to_string(&1.id) == id)) do
      nil ->
        failure(socket, :not_found)

      t ->
        params = Map.put(socket.assigns.form.params, "body", t.body)
        {:noreply, assign(socket, form: to_form(params, as: "draft"), review: nil)}
    end
  end

  def handle_event("preview", %{"draft" => params}, socket) do
    socket = assign(socket, form: to_form(params, as: "draft"), review: nil)

    case Communications.preview(socket.assigns.current_scope, params) do
      {:ok, p} -> {:noreply, assign(socket, :review, p)}
      {:error, err} -> failure(socket, err)
    end
  end

  def handle_event("approve", _, %{assigns: %{review: nil}} = socket),
    do: failure(socket, t_mark("Preview your message before scheduling it."))

  def handle_event("approve", _, socket) do
    case Communications.approve(socket.assigns.current_scope, socket.assigns.review) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Scheduled in the simulated outbox."))
         |> push_patch(to: "/messages?tab=outbox")}

      {:error, err} ->
        failure(assign(socket, :review, nil), err)
    end
  end

  def handle_event("save-template", %{"template" => params}, socket) do
    result =
      Communications.save_template(socket.assigns.current_scope, params["name"], params["body"])

    form = if match?({:ok, _}, result), do: %{}, else: params

    complete(
      assign(socket, :template_form, to_form(form, as: "template")),
      result,
      t("Template saved.")
    )
  end

  def handle_event("permission", %{"id" => id, "grant" => grant, "decision" => params}, socket) do
    result =
      Communications.permission(
        socket.assigns.current_scope,
        id_number(id),
        socket.assigns.purpose,
        grant == "true",
        if(params["source"] == ui_text(@default_source),
          do: @default_source,
          else: params["source"]
        )
      )

    complete(
      socket,
      result,
      t("Permission recorded. Scheduled messages will be checked again at delivery.")
    )
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    complete(
      socket,
      Communications.cancel_outreach(socket.assigns.current_scope, id_number(id)),
      t("Cancelled remaining messages in this sequence.")
    )
  end

  def handle_event("fail", %{"id" => id}, socket) do
    complete(
      socket,
      Communications.simulate_failure(socket.assigns.current_scope, id_number(id)),
      t("Simulation outcome recorded.")
    )
  end

  def handle_event("prepare", %{"id" => id}, socket) do
    case Communications.prepare_handoff(socket.assigns.current_scope, id_number(id)) do
      {:ok, m} -> {:noreply, socket |> assign(prepared: m.id) |> load()}
      {:error, msg} -> failure(socket, msg)
    end
  end

  def handle_event("manual", %{"id" => id}, socket) do
    key = id_number(id)

    if socket.assigns.prepared == key do
      result = Communications.mark_manual(socket.assigns.current_scope, key)

      case result do
        {:ok, _} -> complete(socket, result, t("Manual send recorded."))
        {:error, reason} -> failure(refresh(socket), reason)
      end
    else
      failure(socket, t_mark("Check permission first."))
    end
  end

  def handle_event("reply", %{"id" => id, "reply" => %{"text" => text}}, socket) do
    complete(
      socket,
      Communications.reply(socket.assigns.current_scope, id_number(id), text),
      t("Outreach stopped. A reply task is on Today.")
    )
  end

  defp id_number(id) do
    case Integer.parse(id) do
      {n, ""} when n in 1..9_223_372_036_854_775_807 -> n
      _ -> -1
    end
  end

  defp complete(socket, {:ok, _}, msg),
    do: {:noreply, socket |> put_flash(:info, msg) |> refresh()}

  defp complete(socket, {:error, reason}, _), do: failure(socket, reason)

  defp failure(socket, reason) do
    msg =
      if is_binary(reason),
        do: ui_text(reason),
        else: t("That record is unavailable. Check your selection and try again.")

    {:noreply, put_flash(socket, :error, msg)}
  end

  defp stamp(dt), do: local_date(Clock.local(dt), "%d %b %Y · %H:%M")
  defp state("sent"), do: t("Simulated sent")
  defp state("skipped"), do: t("Skipped")
  defp state("scheduled"), do: t("Scheduled")
  defp state("failed"), do: t("Failed")
  defp state("cancelled"), do: t("Cancelled")
  defp state(status), do: String.capitalize(status)
  defp role("owner"), do: t("owner")
  defp role("tenant"), do: t("tenant")
  defp role("buyer"), do: t("buyer")
  defp role("renter"), do: t("renter")
  defp role(other), do: other
  defp purpose("all"), do: t("All messages")
  defp purpose("rent"), do: t("Rent notices")
  defp purpose("viewing"), do: t("Viewing notices")
  defp purpose("marketing"), do: t("Marketing")

  defp permission_hint("marketing"),
    do:
      t(
        "Marketing needs explicit permission. A withdrawal takes effect at the next delivery check."
      )

  defp permission_hint("rent"),
    do:
      t(
        "Service notices require a current rent record and a valid phone. An opt-out here only affects these notices."
      )

  defp permission_hint("viewing"),
    do:
      t(
        "Service notices require a current viewing record and a valid phone. An opt-out here only affects these notices."
      )

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="messages">
      <div class="msg-workspace stack">
        <div class="page-head">
          <div>
            <.link
              :if={@selected && @tab == "compose"}
              id="back-to-contact"
              navigate={"/contacts/#{@selected.id}"}
            >← {t("Back to contact")}</.link>
            <h1>{t("Messages")}</h1>
            <span class="muted">{t(
              "WhatsApp delivery is simulated. Copy approved messages to send them yourself."
            )}</span>
          </div>
          <a
            :if={Scope.manager?(@current_scope)}
            class="button"
            href={if Scope.enabled?(), do: "/demo", else: "/operations"}
          >{if Scope.enabled?(), do: t("Demo controls"), else: t("Scheduled work")}</a>
        </div>
        <div class="msg-tabs" aria-label={t("Messages")}>
          <.link
            :for={{label, key} <- @tabs}
            patch={"/messages?tab=#{key}"}
            aria-current={@tab == key && "page"}
          >{ui_text(label)}</.link>
        </div>
        <div :if={@tab == "compose"} class="msg-split">
          <.form
            for={@form}
            id="compose-form"
            class="panel stack"
            phx-submit="preview"
            phx-change="edit"
          >
            <div class="page-head">
              <h2>{t("Marketing message")}</h2><.link patch="/messages?tab=permissions">{t(
                "Check permission"
              )}</.link>
            </div>
            <.input
              field={@form[:segment]}
              type="select"
              options={@audience}
              label={t("Audience or individual")}
            />
            <.input
              field={@form[:listing_id]}
              type="select"
              options={[{t("No property selected"), ""} | @listings]}
              label={t("Public listing for merge fields")}
            />
            <div class="row">
              <button
                :for={t <- @templates}
                type="button"
                class="msg-template"
                phx-click="use-template"
                phx-value-id={t.id}
              >{t.name}</button>
            </div>
            <div>
              <.input
                field={@form[:body]}
                type="textarea"
                label={t("Message")}
                rows="4"
                required
                maxlength="1800"
              />
              <small class="muted">{"{{name}}, {{agent}}, {{listing}}, {{price}}, {{link}}"}</small>
            </div>
            <.input
              field={@form[:due_at]}
              type="datetime-local"
              label={t("Schedule in MYT · Leave blank for next run")}
              min={Calendar.strftime(Clock.local(@now), "%Y-%m-%dT%H:%M")}
            />
            <.input
              field={@form[:follow_up]}
              type="textarea"
              rows="2"
              label={t("Optional follow-up after 3 days without a reply")}
              maxlength="1800"
            />
            <button id="preview-broadcast" class="primary">{t("Preview messages")}</button>
          </.form>
          <section class="panel stack msg-review" aria-live="polite" id="broadcast-preview">
            <h2>{t("Recipient preview")}</h2>
            <div :if={!@review} class="muted">
              {t(
                "Preview to check each personalised message and see who has opted in. Scheduling requires approval."
              )}
            </div>
            <%= if @review do %>
              <div class="row">
                <span class="badge success">{t("%{count} eligible", count: @review.eligible)}</span><span
                  class="badge"
                  data-status="skipped"
                >{t("%{count} excluded", count: @review.excluded)}</span>
              </div>
              <div class="page-head">
                <span class="muted">{stamp(@review.due_at)} MYT</span>
                <a
                  :if={@review.listing_id}
                  href={"/homes/#{@review.listing_id}"}
                  target="_blank"
                  rel="noopener"
                >{t("Check public listing")}</a>
              </div>
              <article :for={row <- @review.rows} id={"recipient-#{row.id}"} class="msg-review-row">
                <strong>{row.name}</strong>
                <p :if={row.reason} class="danger">{Communications.display_reason(row.reason)}</p>
                <p :if={row.errors != []} class="error">
                  {t("Resolve %{fields} before approval.", fields: Enum.join(row.errors, ", "))}
                </p>
                <p class="msg-bubble">{row.body}</p>
                <p :if={!row.reason && row.follow_up != ""} class="msg-bubble">
                  {t("After 3 days · %{message}", message: row.follow_up)}
                </p>
              </article>
              <p :if={@review.rows == []} class="empty">{t("No contacts in this segment.")}</p>
              <button
                class="primary"
                id="approve-broadcast"
                disabled={!@review.ready}
                phx-click="approve"
                phx-disable-with={t("Scheduling…")}
              >{t("Confirm and schedule for %{count}", count: @review.eligible)}</button>
            <% end %>
          </section>
        </div>

        <section :if={@tab == "outbox"} class="stack">
          <div class="page-head">
            <h2>{if @selected, do: @selected.name, else: t("Simulated outbox")}</h2>
            <.link :if={@selected} patch="/messages?tab=outbox">{t("Show all messages")}</.link>
            <.link patch="/messages?tab=permissions">{t("Manage permissions")}</.link>
          </div>
          <div :if={!@selected} class="msg-tabs" aria-label={t("Filter outbox")}>
            <.link
              :for={p <- ~w(all marketing rent viewing)}
              patch={"/messages?tab=outbox&filter=#{p}"}
              aria-current={@filter == p && "page"}
            >{purpose(p)}</.link>
          </div>
          <p :if={@empty} class="empty">
            {t("No messages here yet.")} <.link patch="/messages">{t("Compose a message")}</.link>
          </p>
          <div id="outbox" class="stack" phx-update="stream">
            <article :for={{dom_id, row} <- @streams.messages} id={dom_id} class="panel msg-item">
              <div class="page-head">
                <strong><a href={"/contacts/#{row.m.recipient_id}"}>{row.name}</a>
                · {if row.m.follow_up,
                  do: t("%{purpose} follow-up", purpose: purpose(row.m.purpose)),
                  else: purpose(row.m.purpose)}</strong>
                <span class="badge" data-status={row.m.status}>{state(row.m.status)}</span>
              </div>
              <small class="muted">{@agents[row.m.agent_id]} · {t("Due %{time} MYT",
                time: stamp(row.m.due_at)
              )}</small>
              <p :if={row.text != ""} id={"text-#{row.id}"} class="msg-bubble">{row.text}</p>
              <div class="muted">
                {Communications.display_reason(row.m.reason)}<span :if={row.m.processed_at}> · {stamp(
                  row.m.processed_at
                )}</span>
              </div>
              <div :if={row.m.status == "scheduled" && row.m.purpose == "marketing"} class="actions">
                <button phx-click="cancel" phx-value-id={row.id} class="danger">{t("Cancel sequence")}</button>
                <button
                  :if={
                    Scope.enabled?() && Scope.manager?(@current_scope) &&
                      !DateTime.after?(row.m.due_at, @now)
                  }
                  phx-click="fail"
                  phx-value-id={row.id}
                >{t("Simulate failure")}</button>
              </div>
              <p :if={row.m.manual_at}>
                {t("Sent manually by %{agent} · %{time}",
                  agent: @agents[row.m.manual_actor_id],
                  time: stamp(row.m.manual_at)
                )}
              </p>
              <div
                :if={
                  row.m.status == "sent" && row.m.purpose == "marketing" && !row.m.reply &&
                    !row.m.manual_at
                }
                class="actions"
              >
                <button
                  :if={!row.prepared}
                  id={"prepare-#{row.id}"}
                  phx-click="prepare"
                  phx-value-id={row.id}
                >{t("Check permission to send")}</button>
                <%= if row.prepared do %>
                  <span>{row.m.destination}</span>
                  <button
                    id={"copy-#{row.id}"}
                    class="primary"
                    data-source={"text-#{row.id}"}
                    phx-click={JS.dispatch("square:copy")}
                  >{t("Copy message")}</button>
                  <button
                    id={"manual-#{row.id}"}
                    phx-click="manual"
                    phx-value-id={row.id}
                    data-confirm={t("Have you sent this message yourself?")}
                  >{t("I sent it")}</button>
                <% end %>
              </div>
              <div :if={row.m.reply}>
                <strong>{if row.m.manual_at, do: t("Recorded reply"), else: t("Simulated reply")} · {stamp(
                  row.m.replied_at
                )}</strong><p>{row.m.reply}</p><a href="/today">{t("Review on Today")}</a>
              </div>
              <.form
                :if={row.m.status == "sent" && row.m.purpose == "marketing" && !row.m.reply}
                for={row.reply_form}
                id={"reply-#{row.id}"}
                class="msg-inline"
                phx-submit="reply"
                phx-value-id={row.id}
              >
                <.input
                  field={row.reply_form[:text]}
                  label={if row.m.manual_at, do: t("Their reply"), else: t("Simulated reply")}
                  placeholder={t("Enter the contact’s reply")}
                  required
                  maxlength="1000"
                />
                <button>{if row.m.manual_at, do: t("Record reply"), else: t("Simulate reply")}</button>
              </.form>
            </article>
          </div>
        </section>

        <section :if={@tab == "permissions"} class="stack">
          <div class="page-head">
            <h2>{t("WhatsApp permissions")}</h2>
            <div class="msg-tabs">
              <.link
                :for={p <- ~w(marketing rent viewing)}
                patch={"/messages?tab=permissions&purpose=#{p}"}
                aria-current={@purpose == p && "page"}
              >{purpose(p)}</.link>
            </div>
          </div>
          <div class="muted">
            {permission_hint(@purpose)}
          </div>
          <p :if={@empty} class="empty">{t("No assigned contacts yet.")}</p>
          <div id="permissions" phx-update="stream" class="panel">
            <section :for={{dom_id, row} <- @streams.permissions} id={dom_id} class="msg-permission">
              <div>
                <a href={"/contacts/#{row.id}"}>{row.c.name}</a>
                <small class="muted">{Enum.map_join(row.c.roles, ", ", &role/1)} · {@agents[
                  row.c.agent_id
                ]}</small>
              </div>
              <div>
                <span class="badge" data-status={if row.granted, do: "sent", else: "skipped"}>
                  {case row.state do
                    :changed_number -> t("New number · Grant needed")
                    :missing -> t("Missing")
                    :service -> t("Service notice")
                    :granted -> t("Granted")
                    :withdrawn -> t("Withdrawn")
                  end}
                </span>
                <details :if={row.latest}>
                  <summary>{t("View history")}</summary>
                  <p :for={event <- row.history}>
                    {if event.granted, do: t("Granted"), else: t("Withdrawn")} · {event.source} · {stamp(
                      event.at
                    )} · {@agents[event.actor_id]}
                  </p>
                </details>
              </div>
              <.form
                for={row.form}
                id={"permission-#{row.id}"}
                class="msg-inline"
                phx-submit="permission"
                phx-value-id={row.id}
                phx-value-grant={to_string(!row.granted)}
              >
                <.input
                  field={row.form[:source]}
                  label={t("Decision source")}
                  maxlength="150"
                  required
                />
                <button
                  id={"#{if row.granted,do: "withdraw",else: "grant"}-#{row.id}"}
                  class={row.granted && "danger"}
                >{if row.granted, do: t("Withdraw"), else: t("Grant")}</button>
              </.form>
            </section>
          </div>
        </section>

        <section :if={@tab == "templates"} class="msg-split">
          <.form
            for={@template_form}
            id="template-form"
            class="panel stack"
            phx-submit="save-template"
          >
            <h2>{t("New shared template")}</h2>
            <.input field={@template_form[:name]} label={t("Template name")} required maxlength="70" />
            <.input
              field={@template_form[:body]}
              type="textarea"
              label={t("Message")}
              rows="5"
              required
              maxlength="1800"
            />
            <div class="muted">
              {t("Merge fields")} · {"{{name}}, {{agent}}, {{listing}}, {{price}}, {{link}}"}
            </div>
            <button class="primary">{t("Save template")}</button>
          </.form>
          <div class="panel stack">
            <h2>{t("Agency templates")}</h2>
            <p :if={@templates == []} class="empty">{t("No saved templates.")}</p>
            <article :for={t <- @templates}>
              <strong>{t.name}</strong><p class="msg-bubble">{t.body}</p>
            </article>
            <.link patch="/messages">{t("Use in composer")}</.link>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
