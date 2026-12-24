defmodule SquareWeb.CoverageLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Scope, Tools}

  def mount(params, _, socket) do
    {:ok,
     socket
     |> assign(
       page_title: t("Leave cover"),
       error: nil,
       form: nil,
       away: Square.Dashboard.id(params["away"])
     )
     |> refresh()}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    agents = Scope.agents(s)
    options = Enum.map(agents, &{&1.name, &1.id})
    plans = Tools.upcoming(s)
    today = Clock.today(s)

    defaults = %{
      "starts_on" => today,
      "ends_on" => today,
      "cover_id" => s.actor_id,
      "agent_id" => socket.assigns.away
    }

    socket
    |> assign(
      agents: options,
      names: Scope.names(s),
      today: today,
      empty: plans == [],
      active: Enum.any?(plans, &(!Date.after?(&1.starts_on, today))),
      form: socket.assigns.form || to_form(defaults, as: :leave)
    )
    |> stream(:plans, plans, reset: true)
  end

  def handle_event("schedule", %{"leave" => data}, socket) when is_map(data) do
    case Tools.schedule(socket.assigns.current_scope, data) do
      {:ok, count} ->
        msg =
          case count do
            0 ->
              t("Cover scheduled.")

            n ->
              tn(
                "Cover scheduled. %{count} assignment moved.",
                "Cover scheduled. %{count} assignments moved.",
                n
              )
          end

        {:noreply,
         socket |> put_flash(:info, msg) |> assign(error: nil, form: nil, away: nil) |> refresh()}

      {:error, reason} ->
        {:noreply, assign(socket, error: error(reason), form: to_form(data, as: :leave))}
    end
  end

  def handle_event("check", _, socket) do
    case Tools.run(socket.assigns.current_scope) do
      {:ok, count} ->
        msg =
          case count do
            0 -> t("Cover is up to date.")
            n -> tn("%{count} new assignment moved.", "%{count} new assignments moved.", n)
          end

        {:noreply, socket |> put_flash(:info, msg) |> assign(:error, nil) |> refresh()}

      {:error, reason} ->
        {:noreply, assign(socket, error: error(reason))}
    end
  end

  def handle_event("cancel", %{"id" => id}, socket) do
    case Tools.cancel(socket.assigns.current_scope, id) do
      {:ok, _} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Cover ended. Existing assignments stay with the colleague."))
         |> assign(:error, nil)
         |> refresh()}

      {:error, reason} ->
        {:noreply, assign(socket, :error, error(reason))}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}
  defp error(message) when is_binary(message), do: message
  defp error(_), do: t("Could not arrange cover. Review the team and dates.")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="team">
      <div class="tools stack">
        <div class="page-head">
          <div>
            <.link navigate="/team">{t("Team & roles")}</.link>
            <h1>{t("Leave cover")}</h1>
          </div>
          <.link class="button" navigate="/transfer?tab=assign">{t("Reassign enquiries")}</.link>
        </div>
        <section :if={length(@agents) < 2} class="panel stack">
          <p>{t("You'll need another active colleague to cover appointments.")}</p>
          <div>
            <.link navigate="/team?invite=1" class="button primary">{t("Invite a colleague")}</.link>
          </div>
        </section>
        <.form
          :if={length(@agents) >= 2}
          id="leave-cover"
          for={@form}
          phx-submit="schedule"
          class="panel stack"
        >
          <div class="grid">
            <.input
              field={@form[:agent_id]}
              label={t("Who's away?")}
              type="select"
              prompt={t("Choose a colleague")}
              options={@agents}
              required
            />
            <.input
              field={@form[:cover_id]}
              label={t("Who's covering?")}
              type="select"
              options={@agents}
              required
            />
          </div>
          <div class="grid">
            <.input
              field={@form[:starts_on]}
              type="date"
              label={t("First day away")}
              min={@today}
              required
            />
            <.input
              field={@form[:ends_on]}
              type="date"
              label={t("Last day away")}
              min={@today}
              required
            />
          </div>
          <p>
            {t(
              "Viewings during leave move now to reserve those times. Other open enquiries, due tasks and new website requests move when leave starts. Visits outside leave stay put unless a follow-up is due."
            )}
          </p>
          <div class="actions">
            <button class="primary" id="schedule-cover" phx-disable-with={t("Checking calendars…")}>{t(
              "Schedule cover"
            )}</button>
            <span class="muted">{t("Work stays with the colleague after leave.")}</span>
          </div>
          <p :if={@error} role="alert" class="error">{@error}</p>
        </.form>
        <section :if={!@empty} class="panel">
          <div class="page-head">
            <h2>{t("Active and upcoming")}</h2>
            <button
              :if={@active}
              type="button"
              id="check-cover"
              phx-click="check"
              phx-disable-with={t("Checking…")}
            >{t("Check for new work")}</button>
          </div>
          <div id="leave-plans" phx-update="stream">
            <div :for={{id, plan} <- @streams.plans} id={id} class="tools-line page-head">
              <div>
                <strong>{t("%{cover} covers %{agent}",
                  cover: @names[plan.cover_id],
                  agent: @names[plan.agent_id]
                )}</strong>
                <p>{Tools.dates(plan)}</p>
              </div>
              <button
                type="button"
                id={"end-cover-#{plan.id}"}
                phx-click="cancel"
                phx-value-id={plan.id}
                data-confirm={
                  t("End cover? Work already transferred will stay with the covering colleague.")
                }
              >{if Date.after?(plan.starts_on, @today), do: t("Cancel cover"), else: t("End cover")}</button>
            </div>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
