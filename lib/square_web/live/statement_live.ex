defmodule SquareWeb.StatementLive do
  use SquareWeb, :live_view
  alias Square.{Dashboard, Money, Scope, Statements}

  def handle_params(params, _, socket) do
    {:noreply,
     assign(socket,
       owner_id: Dashboard.id(params["id"]) || 0,
       params: Map.take(params, ["from", "to"]),
       page_title: t("Owner statement")
     )
     |> refresh()}
  end

  def refresh(socket) do
    %{owner_id: id, current_scope: s, params: params} = socket.assigns

    case Statements.for_owner(s, id, params) do
      {:ok, report} ->
        socket
        |> assign(
          report: Map.delete(report, :rows),
          empty: report.rows == [],
          error: nil,
          first: Calendar.strftime(report.first, "%Y-%m"),
          last: Calendar.strftime(report.last, "%Y-%m")
        )
        |> stream(:charges, report.rows, reset: true)

      {:error, :invalid_period} ->
        assign(socket,
          report: nil,
          error: t("Select a valid range of rental months, earliest first."),
          first: month(params["from"]),
          last: month(params["to"])
        )

      _ ->
        socket
        |> put_flash(:error, t("This owner statement is unavailable."))
        |> push_navigate(to: "/contacts")
    end
  end

  defp month(m) when is_binary(m), do: m
  defp month(_), do: ""

  defp range_label(month, month), do: local_date(month, "%B %Y")

  defp range_label(first, last),
    do:
      t("%{start} to %{finish}",
        start: local_date(first, "%B %Y"),
        finish: local_date(last, "%B %Y")
      )

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="contacts">
      <div class="stack statement">
        <div class="page-head no-print">
          <a href={"/contacts/#{@owner_id}"}>← {t("Owner record")}</a>
          <button :if={@report} id="print" phx-click={JS.dispatch("square:print")}>{t(
            "Print statement"
          )}</button>
        </div>
        <.form
          for={%{}}
          action={"/statements/#{@owner_id}"}
          method="get"
          id="period"
          class="actions no-print"
        >
          <label>{t("From month")}<input type="month" value={@first} name="from" required /></label>
          <label>{t("Through month")}<input type="month" name="to" value={@last} required /></label>
          <button class="primary">{t("Show statement")}</button>
        </.form>
        <p :if={@error} role="alert" class="error">{@error}</p>
        <section :if={@report} id="owner-statement" class="panel stack">
          <div class="page-head">
            <div>
              <p class="eyebrow">{Square.Accounts.agency_name()} · {t("Rent statement")}</p>
              <h1>{@report.name}</h1>
            </div>
            <div>
              <strong>{range_label(@report.first, @report.last)}</strong>
              <p class="muted">{t("As of %{date}", date: local_date(@report.today, "%-d %B %Y"))}</p>
            </div>
          </div>
          <p :if={!Scope.manager?(@current_scope)}>
            {t("Includes only tenancies assigned to %{agent}.", agent: @current_scope.name)}
          </p>
          <div class="table-wrap">
            <table>
              <thead>
                <tr>
                  <th>{t("Rent month")}</th><th>{t("Property")}</th><th>{t("Billed")}</th><th>
                    {t("Received")}
                  </th><th>
                    {t("Outstanding")}
                  </th>
                </tr>
              </thead>
              <tbody id="charges" phx-update="stream">
                <tr :for={{id, row} <- @streams.charges} id={id}>
                  <td>{local_date(row.period, "%b %Y")}</td><td>{row.label}</td><td>
                    {Money.format(row.billed)}
                  </td><td>{Money.format(row.received)}</td><td>{Money.format(row.outstanding)}</td>
                </tr>
              </tbody>
              <tfoot>
                <tr>
                  <th colspan="2">{t("Total")}</th><th>{Money.format(@report.totals.billed)}</th><th>
                    {Money.format(@report.totals.received)}
                  </th><th>{Money.format(@report.totals.outstanding)}</th>
                </tr>
              </tfoot>
            </table>
          </div>
          <div :if={@report.totals.expenses > 0} class="page-head">
            <span>{t("Completed repairs")} · {Money.format(@report.totals.expenses)}</span>
            <strong>{t("Net received")} · {Money.format(@report.totals.net)}</strong>
          </div>
          <p :if={@empty} class="empty">{t("No rent billed for this period.")}</p>
          <p class="muted">
            {t(
              "Receipts include payments and reversals allocated to these rent months through the statement date. Deposits are excluded."
            )}
          </p>
        </section>
      </div>
    </Layouts.app>
    """
  end
end
