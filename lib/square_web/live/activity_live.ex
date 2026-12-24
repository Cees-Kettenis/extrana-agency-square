defmodule SquareWeb.ActivityLive do
  use SquareWeb, :live_view
  alias Square.{Activity, Scope, Clock}

  @labels [
    handled: t_mark("Enquiries handled"),
    reminders: t_mark("Reminders simulated"),
    prevented: t_mark("Follow-ups prevented by settlement"),
    tasks: t_mark("Tasks awaiting people")
  ]
  def handle_params(params, _, socket) do
    kind = Enum.find(Keyword.keys(@labels), &(to_string(&1) == params["kind"]))

    {:noreply,
     socket |> assign(page_title: t("Activity"), kind: kind, labels: @labels) |> refresh()}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    stats = Activity.summary(s)
    history = Activity.history(s)

    socket
    |> assign(
      names: Scope.names(s),
      stats: stats,
      manager: Scope.manager?(s),
      empty: history == []
    )
    |> stream(:history, history, reset: true)
  end

  defp action_label(event) do
    label = Activity.display_action(event)
    String.upcase(String.first(label)) <> String.slice(label, 1..-1//1)
  end

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="activity">
      <div class="stack">
        <div>
          <h1>{if @manager, do: t("Agency activity"), else: t("My activity")}</h1>
        </div>
        <div class="summary-grid">
          <.link
            :for={{key, label} <- @labels}
            class={["panel", @kind == key && "current"]}
            patch={"/activity?kind=#{key}"}
          ><strong>{length(@stats[key])}</strong>{ui_text(label)}</.link>
        </div>
        <section :if={@kind} class="panel">
          <div class="page-head">
            <h2>{ui_text(@labels[@kind])}</h2><.link patch="/activity">{t("Close")}</.link>
          </div>
          <div class="records">
            <a :for={i <- @stats[@kind]} href={i.path}><strong>{i.title}</strong><span>{i.detail}</span></a>
            <p :if={@stats[@kind] == []} class="empty">{t("No matching records yet.")}</p>
          </div>
        </section>
        <section :if={@manager} class="panel">
          <h2>{t("Agency history")}</h2>
          <div class="records" id="history" phx-update="stream">
            <div :for={{id, event} <- @streams.history} id={id}>
              <small>{local_date(Clock.local(event.at), "%d %b %Y · %H:%M")} · {@names[
                event.actor_id
              ]} · {Activity.record_label(event.record_type)} #{event.record_id}</small>
              <strong>{action_label(event)}</strong>
              <span>{Activity.display_detail(event)}</span>
            </div>
          </div>
          <p :if={@empty} class="empty">{t("No agency activity yet.")}</p>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
