defmodule SquareWeb.PlannerLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Viewings}
  alias Square.Appointments.Planner

  @impl true
  def handle_params(params, _, socket) do
    day = parse(params["date"]) || Viewings.next_day(socket.assigns.current_scope)

    {:noreply,
     socket
     |> assign(page_title: t("Day plan"), day: day, form: to_form(%{"date" => day}, as: :plan))
     |> refresh()}
  end

  def refresh(socket) do
    routes = Planner.routes(socket.assigns.current_scope, socket.assigns.day)
    socket |> assign(empty: routes == []) |> stream(:routes, routes, reset: true)
  end

  defp parse(raw) when is_binary(raw) do
    case Date.from_iso8601(raw) do
      {:ok, %Date{year: y} = day} when y in 1900..9998 -> day
      _ -> nil
    end
  end

  defp parse(_), do: nil

  @impl true
  def handle_event("date", %{"plan" => %{"date" => raw}}, socket) do
    case parse(raw) do
      nil -> {:noreply, socket}
      day -> {:noreply, push_patch(socket, to: "/planner?date=#{day}")}
    end
  end

  defp time(dt), do: Calendar.strftime(Clock.local(dt), "%H:%M")

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="calendar">
      <div class="stack day-plan">
        <div class="page-head">
          <h1>{t("Day plan")}</h1>
          <.link class="button" navigate={"/calendar?week=#{@day}"}>{t("Week calendar")}</.link>
        </div>
        <.form for={@form} id="planner-date" class="actions" phx-submit="date" phx-change="date">
          <.link
            class="button"
            patch={"/planner?date=#{Date.add(@day, -1)}"}
            aria-label={t("Previous day")}
          >
            <.icon name="hero-chevron-left" />
          </.link>
          <.input field={@form[:date]} type="date" aria-label={t("Day to plan")} required />
          <.link
            class="button"
            patch={"/planner?date=#{Date.add(@day, 1)}"}
            aria-label={t("Next day")}
          >
            <.icon name="hero-chevron-right" />
          </.link>
          <.link patch="/planner">{t("Next viewing")}</.link>
        </.form>
        <div :if={@empty} class="panel stack" id="no-stops">
          <p>{t("No viewings planned for %{date}.", date: local_date(@day, "%A, %d %B %Y"))}</p>
          <.link navigate="/calendar/new">{t("Book a viewing")}</.link>
        </div>
        <div id="day-routes" class="stack" phx-update="stream">
          <section :for={{id, route} <- @streams.routes} id={id} class="panel stack">
            <h2>{route.agent}</h2>
            <div :for={stop <- route.stops}>
              <p :if={stop.leg} class="trip-gap">
                <strong>{t("%{minutes} min between visits", minutes: stop.leg.gap)}</strong>
                <span :if={stop.leg.km}> · {t("About %{distance} km straight line",
                  distance: Float.round(stop.leg.km, 1)
                )}</span>
                <span :if={stop.leg.gap < 15}> · {t("Check travel time")}</span>
              </p>
              <.link class="trip-stop" id={"stop-#{stop.id}"} navigate={"/calendar/#{stop.id}"}>
                <strong>{time(stop.starts_at)}–{time(stop.ends_at)}</strong>
                <div>
                  <strong>{stop.property}</strong>
                  <p class="muted">
                    {Enum.join(Enum.filter([stop.area, stop.customer], & &1), " · ")}
                  </p>
                </div>
                <span>{ui_text(Viewings.status(stop.status))}</span>
              </.link>
            </div>
            <aside :if={route.suggestion != []}>
              <strong>{t("Consider a shorter route")}</strong>
              <p>{Enum.map_join(route.suggestion, " → ", & &1.property)}</p>
              <p class="muted">
                {t("Based on approximate map locations. Open a viewing to agree a new time.")}
              </p>
            </aside>
          </section>
        </div>
      </div>
    </Layouts.app>
    """
  end
end
