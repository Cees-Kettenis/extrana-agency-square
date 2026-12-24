defmodule SquareWeb.TodayLive do
  use SquareWeb, :live_view
  alias Square.{Dashboard, Scope, Money, Tasks, Clock}

  @metrics [
    {:overdue, t_mark("Overdue rent"), "M12 3a9 9 0 1 0 .01 0 M12 7v6 M12 17h.01"},
    {:due, t_mark("Charges due today"),
     "M4 4h14v4H4a2 2 0 0 1 0-4 M2 6v12a2 2 0 0 0 2 2h17V8h-3 M21 12h-6v4h6"},
    {:unanswered, t_mark("Unanswered enquiries"), "M3 5h18v14H3z M3 6l9 7 9-7"},
    {:viewing, t_mark("Viewings"), "M4 5h16v16H4z M4 10h16 M8 3v4 M16 3v4 M9 15l2 2 4-4"},
    {:follow_up, t_mark("Follow-ups"), "M8 5H4v16h16V5h-4 M8 3h8v4H8z M8 14l3 3 5-6"},
    {:collection, t_mark("Escalations"), "M5 21V3 M5 4c6-5 9 5 15 0v11c-6 5-9-5-15 0"}
  ]

  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(page_title: t("Today"), categories: @metrics)
     |> stream_configure(:queue, dom_id: &"item-#{&1.kind}-#{&1.id}")}
  end

  def handle_params(params, _, socket) do
    {:noreply,
     socket |> assign(:params, Map.take(params, ~w(agent_id date property_id kind))) |> refresh()}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    data = Dashboard.load(s, socket.assigns.params)
    agents = Scope.agents(s)
    start = first_steps(s, data, socket.assigns.params)

    tips =
      if !start && !data.kind && data.filters.date == Clock.today(s) do
        seen = MapSet.new(data.items, &URI.parse(&1.path).path)

        Square.Insights.feed(s)
        |> Enum.filter(fn item ->
          (is_nil(data.filters.agent_id) or item.agent_id == data.filters.agent_id) and
            (is_nil(data.filters.property_id) or item.property_id == data.filters.property_id) and
            not MapSet.member?(seen, URI.parse(item.path).path)
        end)
        |> Enum.uniq_by(& &1.path)
        |> Enum.take(2)
      else
        []
      end

    socket
    |> assign(
      start: start,
      tips: tips != [],
      draft: first_draft(s, data, socket.assigns.params),
      outcomes: data.outcomes,
      filters: data.filters,
      kind: data.kind,
      metrics: data.metrics,
      agents: agents,
      names: Map.new(agents, &{&1.id, &1.name}),
      properties: data.properties,
      count: length(data.items),
      today: Clock.today(s)
    )
    |> stream(:tips, tips, reset: true)
    |> stream(:queue, data.items, reset: true)
  end

  defp first_steps(%{role: :manager} = s, %{items: [], properties: []}, params)
       when map_size(params) == 0 do
    case Square.Inventory.owners(s) do
      [] -> %{label: t("Add property owner"), path: "/contacts?new=1&role=owner&from=listing"}
      [owner] -> %{label: t("Add property"), path: "/listings/new?owner_id=#{owner.id}"}
      _ -> %{label: t("Add property"), path: "/listings/new"}
    end
  end

  defp first_steps(_, _, _), do: nil

  defp first_draft(%{role: :manager} = s, %{items: [], properties: [_]}, params)
       when map_size(params) == 0 do
    Square.Inventory.sole_draft(s)
  end

  defp first_draft(_, _, _), do: nil

  def handle_event("filter", params, socket) do
    next = Map.merge(socket.assigns.params, Map.take(params, ~w(agent_id date property_id)))
    {:noreply, push_patch(socket, to: filter_path(next, next["kind"]))}
  end

  def handle_event("task", params, socket) do
    action =
      case params["action"] do
        "complete" -> :complete
        "snooze" -> :snooze
        _ -> {:assign, Dashboard.id(params["agent_id"])}
      end

    socket =
      case Tasks.change(
             socket.assigns.current_scope,
             Dashboard.id(params["id"] || params["task_id"]) || 0,
             action
           ) do
        {:ok, updated} ->
          message =
            case action do
              :complete -> t("Task completed.")
              :snooze -> t("Snoozed until %{date}.", date: local_date(updated.due_on, "%d %b %Y"))
              {:assign, id} -> t("Task assigned to %{name}.", name: socket.assigns.names[id])
            end

          socket |> clear_flash() |> put_flash(:info, message) |> refresh()

        {:error, msg} when is_binary(msg) ->
          put_flash(socket, :error, msg)

        _ ->
          put_flash(
            socket,
            :error,
            t("That action is unavailable. Check the assignment and try again.")
          )
      end

    {:noreply, socket}
  end

  defp filter_path(params, kind) do
    query =
      params
      |> Map.put("kind", kind)
      |> Map.reject(fn {_, v} -> v in ["", nil] end)
      |> URI.encode_query()

    if query == "", do: "/today", else: "/today?" <> query
  end

  defp label(:due, date, today) when date != today, do: t("Charges due")
  defp label(key, _, _), do: category(key)

  defp category(key), do: List.keyfind(@metrics, key, 0) |> elem(1) |> ui_text()
  defp icon_path(key), do: List.keyfind(@metrics, key, 0) |> elem(2)

  defp due(%DateTime{} = dt, _) do
    local_date(Clock.local(dt), "%d %b %Y · %H:%M")
  end

  defp due(date, today),
    do: if(date == today, do: t("Today"), else: local_date(date, "%d %b %Y"))

  defp metric(:overdue, n), do: Money.format(n)
  defp metric(_, n), do: n

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="today">
      <div class="stack dashboard">
        <div class="page-head">
          <div>
            <h1>{if @today == @filters.date, do: t("Today"), else: t("Workload")}</h1>
            <p class="muted">{local_date(@filters.date, "%A, %-d %B %Y")}</p>
          </div>
          <.form
            :if={!@start}
            for={%{}}
            id="today-filters"
            class="actions"
            phx-change="filter"
            phx-submit="filter"
          >
            <select
              :if={Scope.manager?(@current_scope)}
              aria-label={t("Filter by agent")}
              name="agent_id"
            >
              <option value="">{t("All agents")}</option>
              <option :for={a <- @agents} selected={@filters.agent_id == a.id} value={a.id}>
                {a.name}
              </option>
            </select>
            <select name="property_id" aria-label={t("Filter by property")}>
              <option value="">{t("All properties")}</option>
              <option :for={p <- @properties} value={p.id} selected={@filters.property_id == p.id}>
                {p.name}
              </option>
            </select>
            <input aria-label={t("Workload date")} type="date" name="date" value={@filters.date} />
            <.link
              :if={@filters.agent_id || @filters.property_id || @filters.date != @today}
              patch="/today"
            >{t("Clear")}</.link>
          </.form>
        </div>
        <section :if={@start} id="first-listing" class="panel stack">
          <h2>{t("Create your first listing")}</h2>
          <p>
            {t(
              "Link an owner, add the property details and photos, then preview the listing before it goes public."
            )}
          </p>
          <div class="actions">
            <.link id="first-property" class="button primary" navigate={@start.path}>{@start.label}</.link>
            <.link id="first-invite" class="button" navigate="/team?invite=1">{t("Invite a colleague")}</.link>
          </div>
        </section>
        <div :if={!@start} class="overview">
          <.link
            :for={{kind, _label, icon} <- @categories}
            id={"metric-#{kind}"}
            aria-current={@kind == kind && "true"}
            class={["metric", kind, @kind == kind && "selected"]}
            patch={filter_path(@params, if(@kind == kind, do: nil, else: kind))}
          >
            <span class="metric-label">
              <span class="symbol"><svg viewBox="0 0 24 24" aria-hidden="true"><path d={icon} /></svg></span>
              {label(kind, @filters.date, @today)}
            </span>
            <strong>{metric(kind, @metrics[kind])}</strong>
          </.link>
        </div>
        <section :if={!@start} class="work-list panel">
          <div class="page-head">
            <h2>
              {if @kind, do: label(@kind, @filters.date, @today), else: t("Priority queue")}
              <span :if={is_nil(@kind) || @kind == :overdue} class="queue-count">{@count}</span>
            </h2>
            <.link :if={@kind} patch={filter_path(@params, nil)}>{t("Show all work")}</.link>
            <.link
              :if={@draft}
              id="continue-draft"
              class="button primary"
              navigate={"/listings/#{@draft.id}"}
            >{t("Review draft")}</.link>
            <.link
              :if={!@kind && !@draft && @count == 0}
              class="button primary"
              navigate="/enquiries?new=1"
            >{t("New enquiry")}</.link>
            <a :if={!@kind && @count > 0} href="/calendar/new" class="button primary"><span aria-hidden="true">＋</span>
            {t("Book viewing")}</a>
          </div>
          <div :if={@count > 0} class="work-grid work-header">
            <span>{t("Work item")}</span><span>{t("Assigned to")}</span><span>{t("Due")}</span><span>{t(
              "Next action"
            )}</span>
          </div>
          <div id="queue" phx-update="stream">
            <div
              :for={{dom_id, item} <- @streams.queue}
              id={dom_id}
              class={["work-grid", "work-item", item.kind]}
            >
              <div class="q-title">
                <span class="symbol q-icon"><svg viewBox="0 0 24 24" aria-hidden="true"><path d={
                  icon_path(item.kind)
                } /></svg></span>
                <div>
                  <a href={item.path}>{item.title}</a>
                  <strong :if={item.amount} class="q-amount">{Money.format(item.amount)}</strong>
                  <p>{item.detail}</p>
                </div>
              </div>
              <span class="q-agent"><span class={"avatar av-#{item.agent_id}"}>{Layouts.initials(@names[item.agent_id])}</span>{@names[
                item.agent_id
              ]}</span>
              <span class="q-due">{due(item.due, @today)}
              <small :if={item.kind == :overdue}>{tn(
                "1 day late",
                "%{count} days late",
                Date.diff(@filters.date, item.due)
              )}</small></span>
              <div class="q-cta">
                <a href={item.path} class="arrow">{item.action}<svg
                  viewBox="0 0 24 24"
                  aria-hidden="true"
                ><path d="M4 12h16 M14 6l6 6-6 6" /></svg></a>
                <details :if={item[:task]} id={"task-#{item.id}"}>
                  <summary
                    aria-label={t("Manage task %{title}", title: item.title)}
                    title={t("Manage task")}
                  >
                    •••
                  </summary>
                  <div class="task-menu">
                    <button
                      :if={item.kind != :collection}
                      phx-click="task"
                      phx-value-id={item.id}
                      phx-value-action="complete"
                    >{t("Complete")}</button>
                    <button phx-click="task" phx-value-id={item.id} phx-value-action="snooze">{t(
                      "Snooze one day"
                    )}</button>
                    <.form
                      :if={Scope.manager?(@current_scope)}
                      for={%{}}
                      id={"assign-#{item.id}"}
                      phx-submit="task"
                    >
                      <input type="hidden" name="task_id" value={item.id} />
                      <select aria-label={t("Assign to")} name="agent_id">
                        <option :for={a <- @agents} value={a.id} selected={a.id == item.agent_id}>
                          {a.name}
                        </option>
                      </select>
                      <button>{t("Reassign")}</button>
                    </.form>
                  </div>
                </details>
              </div>
            </div>
          </div>
          <div :if={@count == 0} class="empty">
            <%= cond do %>
              <% @draft -> %>
                {t("“%{title}” is a draft. Publish it to start receiving enquiries.",
                  title: @draft.title
                )}
              <% map_size(@params) > 0 -> %>
                {t("No work matches these filters.")}
                <.link patch="/today">{t("Clear filters")}</.link>
              <% true -> %>
                {t("You’re caught up.")}
            <% end %>
          </div>
        </section>
        <section class="panel" hidden={!@tips}>
          <div class="page-head">
            <h2>{t("Worth a look")}</h2><.link navigate="/inbox">{t("Open inbox →")}</.link>
          </div>
          <div class="records" id="suggestions" phx-update="stream">
            <a :for={{id, tip} <- @streams.tips} id={id} href={tip.path}>
              <strong>{tip.title}</strong><span>{tip.detail}</span><b>{tip.action} →</b>
            </a>
          </div>
        </section>
        <section :if={is_nil(@kind) && @outcomes != []} class="panel">
          <h2>{t("Viewing outcomes")}</h2>
          <div class="records" id="viewing-outcomes">
            <a :for={i <- @outcomes} href={"/calendar/#{i.booking.id}"}>
              <strong>{i.customer} · {i.property}</strong>
              <span>{t("%{status} by %{agent}",
                status: ui_text(Square.Viewings.status(i.booking.status)),
                agent: @names[i.booking.agent_id]
              )} · {i.booking.feedback}</span>
            </a>
          </div>
        </section>
        <div :if={!@start} class="page-head dashboard-footer">
          <span :if={@filters.date != @today}>{t(
            "Rent and follow-ups through this date · Viewings from this date"
          )}</span><a href="/activity">{t("Activity summary →")}</a>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
