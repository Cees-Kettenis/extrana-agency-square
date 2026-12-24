defmodule SquareWeb.PortalLive do
  use SquareWeb, :live_view
  alias Square.{Brand, Clock, Money, Portals, Statements}

  def mount(%{"token" => token} = params, _, socket) do
    # Subscribe before loading the page to avoid missing a concurrent revocation.
    topic =
      with true <- connected?(socket), {:ok, grant} <- Portals.resolve(token) do
        topic = "agency:#{grant.agency_id}"
        Phoenix.PubSub.subscribe(Square.PubSub, topic)
        topic
      else
        _ -> nil
      end

    socket =
      socket
      |> assign(
        page_title: t("Private portal"),
        token: token,
        topic: topic,
        csv: nil,
        refresh: 0,
        period: Map.take(params, ["from", "to"]),
        expires_timer: nil,
        report: nil,
        error: nil
      )
      |> refresh()

    if connected?(socket) && socket.assigns.portal do
      grant = socket.assigns.portal
      # Existing open tabs must stop showing records as soon as access expires.
      ms = max(1, DateTime.diff(grant.expires_at, Clock.now(grant), :millisecond))
      {:ok, assign(socket, :expires_timer, Process.send_after(self(), :expire, ms))}
    else
      {:ok, socket}
    end
  end

  def handle_info(:changed, socket), do: {:noreply, refresh(socket)}
  def handle_info(:expire, socket), do: {:noreply, unavailable(socket)}

  def handle_event("period", %{"period" => params}, socket) when is_map(params) do
    {:noreply, socket |> assign(:period, Map.take(params, ["from", "to"])) |> refresh()}
  end

  def handle_event(_, _, socket), do: {:noreply, refresh(socket)}

  defp refresh(socket) do
    case Portals.page(socket.assigns.token) do
      {:ok, page} ->
        socket
        |> assign(
          portal: Map.delete(page, :rows),
          brand: Brand.public(page.agency_id),
          empty: page.rows == [],
          refresh: socket.assigns.refresh + 1
        )
        |> stream(:portfolio, page.rows, reset: true)
        |> statement(page.role)

      _ ->
        unavailable(socket)
    end
  end

  defp statement(socket, "tenant"), do: socket

  defp statement(socket, "owner") do
    case Statements.for_portal(socket.assigns.token, socket.assigns.period) do
      {:ok, report} ->
        range = %{"from" => month(report.first), "to" => month(report.last)}

        socket
        |> assign(
          report: report |> Map.drop([:rows]) |> Map.put(:empty?, report.rows == []),
          error: nil,
          range_form: to_form(range, as: :period),
          csv: "/portal/#{socket.assigns.token}/statement.csv?#{URI.encode_query(range)}"
        )
        |> stream(:bills, report.rows, reset: true)

      {:error, :invalid_period} ->
        range =
          Map.new(socket.assigns.period, fn {k, v} -> {k, if(is_binary(v), do: v, else: "")} end)

        assign(socket,
          report: nil,
          error: t("Choose a valid range of months, earliest first."),
          range_form: to_form(range, as: :period)
        )

      _ ->
        unavailable(socket)
    end
  end

  defp unavailable(socket) do
    if socket.assigns.expires_timer, do: Process.cancel_timer(socket.assigns.expires_timer)
    if socket.assigns.topic, do: Phoenix.PubSub.unsubscribe(Square.PubSub, socket.assigns.topic)

    socket
    |> assign(portal: nil, report: nil, token: nil, topic: nil, csv: nil, expires_timer: nil)
    |> clear_flash()
  end

  defp month(day), do: Calendar.strftime(day, "%Y-%m")
  defp month_name(day), do: local_date(day, "%B %Y")
  defp date(day), do: local_date(day, "%-d %b %Y")
  defp state(:settled), do: t("Paid")
  defp state(:overdue), do: t("Overdue")
  defp state(:due), do: t("Due today")
  defp state(:future), do: t("Upcoming")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <div class="portal-page stack">
        <section :if={!@portal} class="panel stack" id="portal-unavailable">
          <h1>{t("This link is no longer available")}</h1>
          <p>{t("Ask your agent for a new private link.")}</p>
        </section>
        <%= if @portal do %>
          <header class="page-head">
            <div class="row">
              <img :if={@brand.logo} src={@brand.logo} class="portal-logo" alt="" />
              <strong>{@brand.name}</strong>
              <span class="muted">{if @portal.role == "owner",
                do: t("Owner portal"),
                else: t("Tenant portal")}</span>
            </div>
            <SquareWeb.Theme.picker />
          </header>
          <div class="page-head">
            <h1>{@portal.name}</h1>
            <div class="actions no-print">
              <a :if={@portal.role == "owner"} href="#repairs" class="button" id="jump-to-repairs">{t(
                "Review repairs"
              )}</a>
              <button
                :if={@portal.role == "tenant"}
                type="button"
                class="primary"
                id="start-report"
                phx-click={
                  JS.set_attribute({"open", ""}, to: "#report-problem")
                  |> JS.focus(to: "#report_issue")
                }
              >{t("Report a repair")}</button>
              <a id="jump-to-files" href="#portal-passport">{t("Shared files")}</a>
              <a :if={@brand.phone} href={"tel:" <> @brand.phone}>{t("Call agency")}</a>
            </div>
          </div>

          <%= if @portal.role == "owner" do %>
            <.statement_panel
              report={@report}
              form={@range_form}
              csv={@csv}
              bills={@streams[:bills]}
              error={@error}
            />

            <section class="panel portal-homes">
              <h2>{t("Properties")}</h2>
              <p :if={@empty} class="muted">{t("No properties linked yet.")}</p>
              <div id="portal-properties" phx-update="stream">
                <article :for={{id, property} <- @streams.portfolio} id={id}>
                  <div class="page-head">
                    <div><strong>{property.name}</strong> · {property.area}</div>
                    <span class="badge">{property.status}</span>
                  </div>
                  <p :for={term <- property.terms} class="muted">
                    {term.space} · {t("%{amount}/month", amount: Money.format(term.rent))} · {t(
                      "%{start} to %{finish}",
                      start: date(term.start),
                      finish: date(term.finish)
                    )}
                  </p>
                </article>
              </div>
            </section>
          <% else %>
            <p :if={@empty} class="panel">
              {t("No tenancies linked yet. Contact your agent to check the details.")}
            </p>
            <div id="portal-tenancies" class="stack" phx-update="stream">
              <section :for={{id, lease} <- @streams.portfolio} id={id} class="panel stack">
                <.lease lease={lease} />
              </section>
            </div>
          <% end %>
          <div class="stack no-print">
            <SquareWeb.MaintenanceComponents.portal token={@token} refresh={@refresh} />
            <SquareWeb.PassportComponents.portal token={@token} refresh={@refresh} />
          </div>
          <footer class="muted no-print">
            {t("Keep this link private. It expires %{date} at %{time} MYT.",
              date: local_date(Clock.local(@portal.expires_at), "%-d %b %Y"),
              time: local_date(Clock.local(@portal.expires_at), "%H:%M")
            )}
          </footer>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp statement_panel(assigns) do
    ~H"""
    <section class="panel stack" id="portal-statement">
      <div class="page-head">
        <h2>{t("Rent statement")}</h2>
        <div :if={@report} class="actions no-print">
          <a id="download-statement" href={@csv} download>{t("Download CSV")}</a>
          <button type="button" id="print-statement" phx-click={JS.dispatch("square:print")}>{t(
            "Print"
          )}</button>
        </div>
      </div>
      <.form for={@form} id="portal-period" phx-submit="period" class="actions no-print">
        <.input field={@form[:from]} type="month" label={t("From")} required />
        <.input field={@form[:to]} type="month" label={t("Through")} required />
        <button class="primary">{t("Show statement")}</button>
      </.form>
      <p :if={@error} role="alert" class="error">{@error}</p>
      <%= if @report do %>
        <p class="muted">
          {if @report.first == @report.last,
            do: month_name(@report.first),
            else:
              t("%{start} to %{finish}",
                start: month_name(@report.first),
                finish: month_name(@report.last)
              )} · {t("As of %{date}", date: date(@report.today))}
        </p>
        <dl class="portal-totals">
          <div>
            <dt>{t("Rent received")}</dt><dd>{Money.format(@report.totals.received)}</dd>
          </div>
          <div>
            <dt>{t("Maintenance")}</dt><dd>{Money.format(@report.totals.expenses)}</dd>
          </div>
          <div class="portal-highlight">
            <dt>{t("Net receipts")}</dt><dd id="owner-net">{Money.format(@report.totals.net)}</dd>
          </div>
          <div>
            <dt>{t("Outstanding")}</dt><dd>{Money.format(@report.totals.outstanding)}</dd>
          </div>
        </dl>
        <p :if={@report.empty?} class="muted">{t("No rent billed for these months.")}</p>
        <div :if={!@report.empty?} class="table-wrap">
          <table aria-label={t("Rent by property")}>
            <thead>
              <tr>
                <th>{t("Property and rent month")}</th><th>{t("Billed")}</th><th>{t("Received")}</th><th>
                  {t("Outstanding")}
                </th>
              </tr>
            </thead>
            <tbody id="portal-bills" phx-update="stream">
              <tr :for={{id, row} <- @bills} id={id}>
                <td>{row.label}<small>{month_name(row.period)}</small></td>
                <td>{Money.format(row.billed)}</td>
                <td>{Money.format(row.received)}</td>
                <td>{Money.format(row.outstanding)}</td>
              </tr>
            </tbody>
            <tfoot>
              <tr>
                <th>{t("Total")}</th><th>{Money.format(@report.totals.billed)}</th><th>
                  {Money.format(@report.totals.received)}
                </th><th>{Money.format(@report.totals.outstanding)}</th>
              </tr>
            </tfoot>
          </table>
        </div>
        <small class="muted">{t(
          "Receipts include reversals for the selected rent months. Maintenance covers jobs completed in those months. Deposits are separate."
        )}</small>
      <% end %>
    </section>
    """
  end

  defp payment_label(%{reversal_of: id}) when not is_nil(id), do: t("Reversal")

  defp payment_label(%{reversed: true, method: method}),
    do: t("%{method} (reversed)", method: ui_text(method))

  defp payment_label(payment), do: ui_text(payment.method)

  defp lease(assigns) do
    ~H"""
    <div>
      <h2>{@lease.label}</h2>
      <p class="muted">
        {t("%{start} to %{finish}", start: date(@lease.start), finish: date(@lease.finish))} · {t(
          "%{amount}/month",
          amount: Money.format(@lease.rent)
        )} · {if @lease.billing_day > 28,
          do: t("Due on day %{day} or the last day of a shorter month", day: @lease.billing_day),
          else: t("Due on day %{day}", day: @lease.billing_day)}
      </p>
      <p :if={@lease.moved_out}>{t("Moved out %{date}", date: date(@lease.moved_out))}</p>
    </div>
    <dl class="portal-totals">
      <div>
        <dt>{t("Overdue")}</dt><dd class={@lease.totals.overdue > 0 && "danger"}>
          {Money.format(@lease.totals.overdue)}
        </dd>
      </div>
      <div>
        <dt>{t("Due today")}</dt><dd>{Money.format(@lease.totals.due)}</dd>
      </div>
      <div>
        <dt>{t("Upcoming")}</dt><dd>{Money.format(@lease.totals.future)}</dd>
      </div>
      <div>
        <dt>{t("Deposit")}</dt><dd>{Money.format(@lease.deposit)}</dd>
      </div>
    </dl>
    <p :if={@lease.settled_on}>
      {t("Deposit returned on %{date}", date: date(@lease.settled_on))} · {Money.format(
        @lease.returned
      )}
    </p>
    <div class="portal-charges">
      <h3>{t("Rent")}</h3>
      <p :if={@lease.charges == []} class="muted">{t("No rent billed yet.")}</p>
      <article :for={c <- @lease.charges} class="page-head">
        <div>
          <strong>{month_name(c.period)}</strong> · {t("Due %{date}", date: date(c.due_on))}
          <small>{t("Charged %{amount}", amount: Money.format(c.amount))}</small>
        </div>
        <span class={["badge", c.state == :overdue && "danger"]}>
          {state(c.state)}{if c.balance > 0, do: " · " <> Money.format(c.balance)}
        </span>
      </article>
    </div>
    <div class="portal-charges">
      <h3>{t("Payments")}</h3>
      <p :if={@lease.payments == []} class="muted">{t("No payments recorded yet.")}</p>
      <article :for={p <- @lease.payments} class="page-head">
        <span>{date(p.date)} · {payment_label(p)}</span>
        <strong>{Money.format(p.amount)}</strong>
      </article>
    </div>
    """
  end
end
