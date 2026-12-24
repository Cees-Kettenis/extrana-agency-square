defmodule SquareWeb.DemoLive do
  use SquareWeb, :live_view
  alias Square.{Scope, Demo, Clock, Rentals, Communications, Dashboard}

  def mount(_, _, socket) do
    {:ok,
     socket
     |> assign(
       demo: Scope.enabled?(),
       page_title: if(Scope.enabled?(), do: "Demo controls", else: "Scheduled work"),
       confirm: false,
       result: nil
     )
     |> refresh()}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    manager = Scope.manager?(s)
    preview = if manager, do: Rentals.preview(s) ++ Communications.preview(s), else: []

    assign(socket,
      agents: Square.Accounts.demo_roles(),
      manager: manager,
      now: Clock.local(Clock.now(s)),
      preview: preview
    )
  end

  def handle_event(_, _, %{assigns: %{manager: false}} = socket),
    do: {:noreply, put_flash(socket, :error, "Only a manager can process scheduled work.")}

  def handle_event(event, _, %{assigns: %{demo: false}} = socket) when event != "run",
    do: {:noreply, socket}

  def handle_event("reset", _, socket), do: {:noreply, assign(socket, :confirm, true)}
  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, :confirm, false)}

  def handle_event("restore", _, %{assigns: %{confirm: true}} = socket) do
    Demo.reset!()

    {:noreply,
     socket
     |> put_flash(:info, "Straits Realty restored to 4 May 2027.")
     |> push_navigate(to: "/today")}
  end

  def handle_event("advance", params, socket) do
    case Demo.advance(socket.assigns.current_scope, Dashboard.id(params["days"])) do
      {:ok, _} ->
        {:noreply,
         socket
         |> assign(
           confirm: false,
           result: "Clock advanced. Review scheduled work before running it."
         )
         |> refresh()}

      _ ->
        {:noreply, put_flash(socket, :error, "Choose between 1 and 365 days.")}
    end
  end

  def handle_event("run", _, socket) do
    case Square.Operations.run(socket.assigns.current_scope) do
      {:ok, stats} ->
        result =
          "Processed #{quantity(stats.messages, "outbox entry", "outbox entries")} · #{quantity(stats.charges, "new charge", "new charges")} · #{quantity(stats.escalations, "new review", "new reviews")}"

        {:noreply, socket |> assign(confirm: false, result: result) |> refresh()}

      _ ->
        {:noreply,
         put_flash(socket, :error, "Could not process scheduled work. Refresh and try again.")}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  defp quantity(1, singular, _), do: "1 " <> singular
  defp quantity(n, _, plural), do: "#{n} #{plural}"

  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_scope={@current_scope}
      active={if @demo, do: "demo", else: "operations"}
    >
      <div class="stack">
        <div class="page-head">
          <div>
            <h1>{@page_title}</h1><p class="muted">
              {if @demo,
                do: "Fictional records.",
                else: "Run daily to issue charges and review arrears."} All WhatsApp activity is simulated locally.
            </p>
          </div><a class="button" href="/today">Back to Today</a>
        </div>
        <section :if={@demo} class="panel stack">
          <h2>Switch demo role</h2>
          <div class="grid">
            <.form
              :for={agent <- @agents}
              id={"role-#{agent.id}"}
              for={%{}}
              method="post"
              action="/role"
            >
              <button
                class="role-option"
                name="actor_id"
                value={agent.id}
                disabled={agent.id == @current_scope.actor_id}
              >
                <span class={"avatar av-#{agent.id}"}>{Layouts.initials(agent.name)}</span>
                <span>{agent.name}<small>{String.capitalize(agent.role)} {if agent.id ==
                                                                               @current_scope.actor_id,
                                                                             do: "· Current role"}</small></span>
              </button>
            </.form>
          </div>
        </section>
        <p :if={!@manager} class="muted">
          Switch to the manager to run reminders or restore the demo.
        </p>
        <section :if={@manager} class="panel stack">
          <div class="page-head">
            <div>
              <p class="eyebrow">
                {if @demo, do: "Simulated time", else: "Local time"} · {Application.fetch_env!(
                  :square,
                  :time_zone
                )}
              </p><h2>
                {Calendar.strftime(@now, "%A, %-d %B %Y · %H:%M")}
              </h2>
            </div>
            <div :if={@demo} class="actions">
              <button id="advance-day" phx-click="advance" phx-value-days="1">+1 day</button>
              <button id="advance-week" phx-click="advance" phx-value-days="7">+7 days</button>
              <.form for={%{}} class="actions" id="advance" phx-submit="advance">
                <input
                  type="number"
                  style="width:85px"
                  aria-label="Days"
                  value="14"
                  min="1"
                  max="365"
                  name="days"
                  required
                />
                <button>Advance days</button>
              </.form>
            </div>
          </div>
          <div class="page-head">
            <h3>Due for review or simulated delivery</h3><button
              class="primary"
              id="run"
              phx-click="run"
            >Process due work</button>
          </div>
          <p :if={@result} role="status" class="success">{@result}</p>
          <div class="records" id="preview">
            <a :for={i <- @preview} href={i.path}><strong>{i.title}</strong><span>{i.detail}</span></a>
            <p :if={@preview == []} class="empty">
              Nothing due. {if @demo, do: "Advance the clock to check the next day."}
            </p>
          </div>
          <div class="actions">
            <a href="/messages?tab=outbox">Inspect simulated outbox →</a><a href="/rentals">Review rent →</a>
          </div>
        </section>
        <section :if={@demo && @manager} class="panel">
          <div class="page-head">
            <div>
              <h2>Restore starting records</h2><p class="muted">
                Discard all Straits Realty edits and invited staff accounts and return to 4 May 2027.
              </p>
            </div>
            <button :if={!@confirm} class="danger" id="reset" phx-click="reset">Reset demo…</button>
            <div :if={@confirm} class="actions">
              <button phx-click="cancel">Cancel</button><button
                class="danger"
                id="restore"
                phx-click="restore"
              >Confirm reset and discard edits</button>
            </div>
          </div>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
