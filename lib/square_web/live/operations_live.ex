defmodule SquareWeb.OperationsLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Communications, Operations, Rentals, Scheduler}

  def mount(_, _, socket) do
    {:ok, socket |> assign(page_title: t("Scheduled work"), result: nil) |> refresh()}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    items = Rentals.preview(s) ++ Communications.preview(s)
    entries = Enum.with_index(items, fn item, i -> Map.put(item, :id, i) end)

    socket
    |> assign(
      status: Operations.status(s),
      backup: Scheduler.backup_time(),
      now: Clock.local(Clock.now(s)),
      empty: items == []
    )
    |> stream(:entries, entries, reset: true)
  end

  def handle_event("automation", %{"action" => action}, socket)
      when action in ["pause", "resume"] do
    case Operations.pause(socket.assigns.current_scope, action == "pause") do
      {:ok, _} -> {:noreply, socket |> assign(result: nil) |> refresh()}
      _ -> {:noreply, put_flash(socket, :error, t("Refresh and try again."))}
    end
  end

  def handle_event("run", _, socket) do
    case Operations.run(socket.assigns.current_scope) do
      {:ok, stats} ->
        result =
          Enum.join(
            [
              tn("1 new charge", "%{count} new charges", stats.charges),
              tn("1 review", "%{count} reviews", stats.escalations),
              tn("1 outbox entry", "%{count} outbox entries", stats.messages),
              tn("1 other update", "%{count} other updates", stats.changes)
            ],
            " · "
          )

        result =
          if stats.failures == [],
            do: result,
            else:
              t("%{summary}. Check %{items}",
                summary: result,
                items: Enum.map_join(stats.failures, ", ", &ui_text/1)
              )

        {:noreply, socket |> assign(result: result) |> refresh()}

      _ ->
        {:noreply,
         put_flash(socket, :error, t("Could not process scheduled work. Refresh and try again."))}
    end
  end

  def handle_event(_, _, socket), do: {:noreply, socket}

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="operations">
      <div class="stack">
        <div class="page-head">
          <div>
            <h1>{t("Scheduled work")}</h1>
            <p class="muted">
              {if @status.paused,
                do: t("Automatic checks paused."),
                else: t("Checks every five minutes.")} {t("WhatsApp delivery is simulated.")}
            </p>
          </div>
          <div class="actions">
            <button
              id="automation"
              phx-click="automation"
              phx-value-action={if @status.paused, do: "resume", else: "pause"}
            >{if @status.paused, do: t("Resume checks"), else: t("Pause checks")}</button>
            <button class="primary" id="run" phx-click="run" phx-disable-with={t("Processing…")}>{t(
              "Process due work"
            )}</button>
          </div>
        </div>
        <p :if={@result} role="status" class="success">{@result}</p>
        <section class="panel stack">
          <h2>{t("Due by %{time} MYT", time: local_date(@now, "%-d %B %Y · %H:%M"))}</h2>
          <p :if={@empty} class="muted">{t("Nothing due.")}</p>
          <div class="records" id="preview" phx-update="stream">
            <a :for={{id, entry} <- @streams.entries} id={id} href={entry.path}>
              <strong>{entry.title}</strong><span>{entry.detail}</span>
            </a>
          </div>
          <div class="actions">
            <.link navigate="/rentals">{t("Review rent")}</.link>
            <.link navigate="/messages?tab=outbox">{t("View outbox")}</.link>
          </div>
        </section>
        <p :if={@status.checked} class="muted">
          {t("Last checked %{time} MYT",
            time: local_date(Clock.local(@status.checked), "%-d %b %Y at %H:%M")
          )}<span :if={!@result}> · {Square.Operations.display_result(@status.result)}</span>
        </p>
        <p :if={Scheduler.local_backup?()} class="muted" id="backup-status">
          {t("Daily backup")} · {if @backup,
            do: local_date(@backup, "%-d %b %Y at %H:%M MYT"),
            else: t("Waiting for first copy")}
        </p>
      </div>
    </Layouts.app>
    """
  end
end
