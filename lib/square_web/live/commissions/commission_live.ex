defmodule SquareWeb.CommissionLive do
  use SquareWeb, :live_view
  alias Square.{Clock, Commissions, Dashboard, Money, Scope}
  alias Square.Commissions.Agreement

  def handle_params(params, _, socket) do
    filter = if params["filter"] in ~w(due new settled), do: params["filter"], else: "all"

    {:noreply,
     socket
     |> assign(
       page_title: t("Commissions"),
       filter: filter,
       selected: params["enquiry_id"],
       manager: Scope.manager?(socket.assigns.current_scope),
       deal: nil,
       editor: nil
     )
     |> refresh()}
  end

  def refresh(%{assigns: %{selected: nil}} = socket) do
    deals = Commissions.list(socket.assigns.current_scope)
    filter = socket.assigns.filter
    rows = Enum.filter(deals, &matches?(&1, filter))

    socket
    |> assign(outstanding: Enum.sum_by(deals, & &1.due), empty: rows == [], no_deals: deals == [])
    |> stream(:deals, rows, reset: true)
  end

  def refresh(socket) do
    %{current_scope: s, selected: raw, deal: previous} = socket.assigns

    case Commissions.get(s, Dashboard.id(raw) || 0) do
      nil ->
        socket
        |> put_flash(:error, t("Choose a won enquiry assigned to you."))
        |> push_patch(to: "/commissions")

      deal ->
        {entries, deal} = Map.pop(deal, :entries)
        {history, deal} = Map.pop(deal, :history)

        socket =
          socket
          |> assign(
            deal: deal,
            today: Clock.today(s),
            names: Scope.names(s),
            entries?: entries != [],
            history?: history != []
          )
          |> stream(:entries, entries, reset: true)
          |> stream(:history, history, reset: true)

        if previous == deal do
          socket
        else
          socket = assign(socket, editor: nil)

          if deal.phase == :unset && socket.assigns.manager,
            do: quote_form(socket, Agreement.defaults(deal)),
            else: socket
        end
    end
  end

  defp matches?(deal, "new"), do: deal.phase in [:unset, :tenancy]
  defp matches?(deal, "due"), do: deal.phase == :due
  defp matches?(deal, "settled"), do: deal.phase == :settled
  defp matches?(_, _), do: true

  defp quote_form(socket, attrs) do
    socket = assign(socket, form: to_form(attrs, as: :split))

    case Agreement.build(socket.assigns.deal, attrs) do
      {:ok, terms} -> assign(socket, quote: terms, shares: Agreement.split(terms), error: nil)
      {:error, error} -> assign(socket, quote: nil, shares: nil, error: error)
    end
  end

  def handle_event(_, _, %{assigns: %{manager: false}} = socket),
    do: {:noreply, put_flash(socket, :error, t("Only managers can change commissions."))}

  def handle_event(_, _, %{assigns: %{deal: nil}} = socket), do: {:noreply, socket}

  def handle_event("preview", %{"split" => attrs}, %{assigns: %{deal: %{phase: :unset}}} = socket) do
    {:noreply, quote_form(socket, attrs)}
  end

  def handle_event(
        "approve",
        %{"split" => attrs},
        %{assigns: %{deal: %{phase: :unset} = deal}} = socket
      ) do
    result =
      Commissions.approve(
        socket.assigns.current_scope,
        deal.id,
        attrs,
        {deal.basis, deal.agent_id}
      )

    respond(quote_form(socket, attrs), result, t("Commission set."))
  end

  def handle_event("pay", %{"recipient" => recipient}, socket) do
    case Enum.find(socket.assigns.deal.lines, &(&1.recipient == recipient && &1.due > 0)) do
      nil ->
        {:noreply, refresh(socket)}

      line ->
        defaults = %{
          "amount" => Money.input(line.due),
          "paid_on" => Date.to_iso8601(socket.assigns.today)
        }

        {:noreply,
         assign(socket,
           editor: {:pay, line},
           payout: to_form(defaults, as: :payout),
           key: Ecto.UUID.generate()
         )}
    end
  end

  def handle_event("save-payment", %{"payout" => p}, %{assigns: %{editor: {:pay, line}}} = socket) do
    a = socket.assigns

    result =
      Commissions.record_payout(a.current_scope, a.deal.agreement.id, line.recipient, p, a.key)

    respond(assign(socket, payout: to_form(p, as: :payout)), result, t("Payment recorded."))
  end

  def handle_event("reverse", %{"id" => id}, socket) do
    a = socket.assigns

    with %{entries: entries} <- Commissions.get(a.current_scope, a.deal.id),
         %{reversed: false, reversal_id: nil} = entry <-
           Enum.find(entries, &(&1.id == Dashboard.id(id))) do
      {:noreply,
       assign(socket, editor: {:reverse, entry}, correction: to_form(%{}, as: :correction))}
    else
      _ -> {:noreply, refresh(socket)}
    end
  end

  def handle_event("void", _, socket) do
    {:noreply, assign(socket, editor: :void, correction: to_form(%{}, as: :correction))}
  end

  def handle_event(
        "correct",
        %{"correction" => %{"reason" => reason}},
        %{assigns: %{deal: %{agreement: %{id: id}}}} = socket
      ) do
    s = socket.assigns.current_scope

    case socket.assigns.editor do
      {:reverse, entry} ->
        respond(socket, Commissions.reverse(s, id, entry.id, reason), t("Payment reversed."))

      :void ->
        case Commissions.void(s, id, reason) do
          {:ok, old} ->
            socket = refresh(socket)

            if socket.assigns.deal.phase == :unset do
              {:noreply,
               socket
               |> quote_form(Agreement.inputs(old))
               |> put_flash(
                 :info,
                 t("Old split voided. Change the amounts and save the new split.")
               )}
            else
              {:noreply, socket}
            end

          error ->
            respond(socket, error, nil)
        end

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("cancel", _, socket), do: {:noreply, assign(socket, editor: nil)}
  def handle_event(_, _, socket), do: {:noreply, socket}

  defp respond(socket, {:ok, _}, message) do
    {:noreply, socket |> assign(editor: nil) |> put_flash(:info, message) |> refresh()}
  end

  defp respond(socket, {:error, message}, _) do
    {:noreply, socket |> put_flash(:error, message) |> refresh()}
  end

  defp path("all"), do: "/commissions"
  defp path(filter), do: "/commissions?filter=#{filter}"
  defp detail(id, "all"), do: "/commissions?enquiry_id=#{id}"
  defp detail(id, filter), do: path(filter) <> "&enquiry_id=#{id}"

  defp status(:tenancy), do: t("Needs tenancy")
  defp status(:unset), do: t("Awaiting split")
  defp status(:due), do: t("Outstanding")
  defp status(:settled), do: t("Settled")
  defp role("broker"), do: t("Co-broker")
  defp role("agent"), do: t("Agent")
  defp role("referrer"), do: t("Referral")

  defp share("agent", %Agreement{agent_bps: percent}),
    do: t("Agent · %{share}% of net", share: Money.input(percent))

  defp share("broker", %Agreement{broker_bps: percent}),
    do: t("Co-broker · %{share}% of total", share: Money.input(percent))

  defp share(recipient, _), do: role(recipient)
  defp correction_title(:void), do: t("Void this split and enter a new one")

  defp correction_title({:reverse, entry}),
    do:
      t("Reverse %{amount} · %{reference}?",
        amount: Money.format(entry.amount),
        reference: entry.reference
      )

  defp date(day), do: local_date(day, "%-d %b %Y")

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="commissions">
      <div class="commissions stack">
        <%= cond do %>
          <% !@selected -> %>
            <div class="page-head">
              <h1>{if @manager, do: t("Commissions"), else: t("My commissions")}</h1>
              <.link :if={!@no_deals} id="commission-due" patch={path("due")} class="commission-due">
                {t("%{amount} outstanding", amount: Money.format(@outstanding))}
              </.link>
            </div>
            <div :if={@no_deals} class="panel empty">
              {t("Won sales and rentals will appear here.")}
              <.link navigate="/enquiries">{t("View enquiries")}</.link>
            </div>
            <nav :if={!@no_deals} class="actions" aria-label={t("Filter commissions")}>
              <.link
                :for={
                  {filter, label} <- [
                    {"all", t("All deals")},
                    {"new", t("To set up")},
                    {"due", t("Outstanding")},
                    {"settled", t("Settled")}
                  ]
                }
                id={"commissions-#{filter}"}
                patch={path(filter)}
                class="button"
                aria-current={@filter == filter && "page"}
              >{label}</.link>
            </nav>
            <p :if={@empty && !@no_deals} class="empty">
              {t("No deals in this view.")} <.link patch={path("all")}>{t("Show all")}</.link>
            </p>
            <div
              id="commission-deals"
              class="panel commission-list"
              hidden={@empty}
              phx-update="stream"
            >
              <.link
                :for={{dom_id, deal} <- @streams.deals}
                id={dom_id}
                patch={detail(deal.id, @filter)}
                class="commission-row"
              >
                <div>
                  <strong>{deal.title}</strong>
                  <small>{deal.name} · {if deal.transaction == "sale", do: t("Sale"), else: t("Rent")}{if @manager,
                    do: " · #{deal.agent}"}</small>
                </div>
                <span class="badge">{status(deal.phase)}</span>
                <strong :if={deal.phase == :due}>{Money.format(deal.due)}</strong>
                <span :if={deal.phase == :settled}>{t("%{amount} paid",
                  amount: Money.format(deal.paid)
                )}</span>
                <span :if={deal.phase in [:unset, :tenancy]}>{if @manager && deal.phase == :unset,
                  do: t("Set commission"),
                  else: t("Open deal")}</span>
              </.link>
            </div>
          <% @deal -> %>
            <div class="page-head">
              <.link patch={path(@filter)}>← {t("Commissions")}</.link>
              <.link navigate={"/enquiries/#{@deal.id}"}>{t("Open enquiry")}</.link>
            </div>
            <div class="page-head">
              <div>
                <h1>{@deal.title}</h1>
                <p class="muted">{@deal.name} · {@deal.agent}</p>
              </div>
              <div :if={@deal.basis}>
                <small>{if @deal.transaction == "sale", do: t("Agreed price"), else: t("Monthly rent")}</small>
                <h2>{Money.format(@deal.basis)}</h2>
              </div>
            </div>
            <%= cond do %>
              <% @deal.phase == :tenancy -> %>
                <div class="page-head panel">
                  <p>{t("Activate the tenancy to calculate commission on the agreed rent.")}</p>
                  <.link
                    class="button primary"
                    id="commission-convert"
                    navigate={"/convert/#{@deal.id}"}
                  >{t("Review tenancy")}</.link>
                </div>
              <% @deal.phase == :unset && @manager -> %>
                <.terms form={@form} deal={@deal} quote={@quote} shares={@shares} error={@error} />
              <% @deal.phase == :unset -> %>
                <p class="panel">{t("Your manager has not set the commission yet.")}</p>
              <% true -> %>
                <.ledger deal={@deal} manager={@manager} editor={@editor} />
                <.payment
                  :if={match?({:pay, _}, @editor)}
                  line={elem(@editor, 1)}
                  form={@payout}
                  today={@today}
                />
                <.correction
                  :if={@editor == :void || match?({:reverse, _}, @editor)}
                  form={@correction}
                  editor={@editor}
                />
                <section :if={@entries?} class="panel stack">
                  <h2>{t("Payment history")}</h2>
                  <div id="commission-entries" phx-update="stream">
                    <div :for={{id, entry} <- @streams.entries} class="commission-row" id={id}>
                      <div>
                        <strong>{Money.format(entry.amount)} · {role(entry.recipient)}</strong>
                        <small>{date(entry.paid_on)} · {entry.reference} · {t("Recorded by %{name}",
                          name: @names[entry.actor_id]
                        )}</small>
                        <p :if={entry.reason}>{entry.reason}</p>
                      </div>
                      <span :if={entry.reversal_id} class="badge">{t("Reversal")}</span>
                      <span :if={entry.reversed} class="badge">{t("Reversed")}</span>
                      <button
                        :if={@manager && !entry.reversed && !entry.reversal_id}
                        type="button"
                        id={"reverse-payment-#{entry.id}"}
                        phx-click="reverse"
                        phx-value-id={entry.id}
                      >{t("Reverse payment")}</button>
                    </div>
                  </div>
                </section>
            <% end %>
            <details :if={@history?} class="panel">
              <summary>{t("Commission activity")}</summary>
              <div id="commission-history" class="records" phx-update="stream">
                <div :for={{id, item} <- @streams.history} id={id}>
                  <strong>{Square.Activity.display_action(item.action)}</strong><p>{item.detail}</p>
                  <small>{@names[item.actor_id]} · {local_date(
                    Clock.local(item.at),
                    "%-d %b %Y · %H:%M"
                  )}</small>
                </div>
              </div>
            </details>
          <% true -> %>
            <.link patch="/commissions">{t("Return to commissions")}</.link>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp terms(assigns) do
    ~H"""
    <.form
      for={@form}
      class="panel stack"
      id="commission-split"
      phx-change="preview"
      phx-submit="approve"
    >
      <div class="commission-inputs">
        <.input
          field={@form[:method]}
          type="select"
          label={t("Commission")}
          options={[
            {if(@deal.transaction == "sale",
               do: t("Percentage of sale price"),
               else: t("Percentage of monthly rent")
             ), "rate"},
            {t("Fixed amount"), "fixed"}
          ]}
        />
        <.input
          :if={@form[:method].value == "rate"}
          field={@form[:rate]}
          label={t("Rate (%)")}
          type="number"
          min="0.01"
          max="100"
          step="0.01"
          required
        />
        <.input
          :if={@form[:method].value == "fixed"}
          field={@form[:fixed]}
          label={t("Total fee (RM)")}
          type="number"
          min="0.01"
          step="0.01"
          required
        />
        <.input
          field={@form[:agent_rate]}
          label={t("Agent share (%)")}
          type="number"
          step="0.01"
          min="0"
          max="100"
          required
        />
      </div>
      <details open={@form[:broker].value not in [nil, ""] || @form[:referrer].value not in [nil, ""]}>
        <summary>{t("Co-broker or referral fee")}</summary>
        <div class="commission-inputs pair">
          <.input field={@form[:broker]} label={t("Co-broker name")} maxlength="90" />
          <.input
            field={@form[:broker_rate]}
            label={t("Share of total fee (%)")}
            type="number"
            min="0"
            max="100"
            step="0.01"
          />
          <.input field={@form[:referrer]} label={t("Referrer name")} maxlength="90" />
          <.input
            field={@form[:referral]}
            label={t("Referral fee (RM)")}
            type="number"
            min="0"
            step="0.01"
          />
        </div>
      </details>
      <div id="commission-preview" aria-live="polite">
        <%= if @quote do %>
          <h2>{t("%{amount} commission", amount: Money.format(@quote.gross))}</h2>
          <p :if={@quote.broker || @quote.referrer} class="muted">
            {t("The agent and agency split what remains after these fees.")}
          </p>
          <div :if={@quote.broker} class="commission-row">
            <span>{t("Co-broker")} · {@quote.broker}</span><strong>{Money.format(@shares.broker)}</strong>
          </div>
          <div :if={@quote.referrer} class="commission-row">
            <span>{t("Referral")} · {@quote.referrer}</span><strong>{Money.format(@shares.referrer)}</strong>
          </div>
          <div class="commission-row">
            <span>{@deal.agent} · {Money.input(@quote.agent_bps)}%</span><strong>{Money.format(
              @shares.agent
            )}</strong>
          </div>
          <div class="commission-row">
            <span>{t("Agency keeps")}</span><strong>{Money.format(@shares.agency)}</strong>
          </div>
        <% else %>
          <p :if={@form[:method].value == "rate" && @form[:rate].value in [nil, ""]} class="muted">
            {t("Enter the agreed rate to see the split.")}
          </p>
          <p
            :if={@form[:method].value != "rate" || @form[:rate].value not in [nil, ""]}
            class="error"
            role="alert"
          >
            {@error}
          </p>
        <% end %>
      </div>
      <div>
        <button
          class="primary"
          id="approve-commission"
          disabled={!@quote}
          phx-disable-with={t("Saving…")}
        >{t("Save commission")}</button>
      </div>
    </.form>
    """
  end

  defp ledger(assigns) do
    ~H"""
    <section class="panel stack" id="commission-ledger">
      <div class="page-head">
        <div>
          <h2 :if={@deal.due > 0}>{t("%{amount} outstanding", amount: Money.format(@deal.due))}</h2>
          <h2 :if={@deal.due == 0}>{t("Settled")}</h2>
          <p :if={@manager} class="muted">
            {if @deal.agreement.rate_bps,
              do:
                t("%{amount} commission at %{rate}%",
                  amount: Money.format(@deal.agreement.gross),
                  rate: Money.input(@deal.agreement.rate_bps)
                ),
              else: t("%{amount} commission", amount: Money.format(@deal.agreement.gross))} · {t(
              "Agency keeps %{amount}",
              amount: Money.format(@deal.retained)
            )}
          </p>
        </div>
        <button :if={@manager && @deal.paid == 0 && !@editor} id="void-commission" phx-click="void">{t(
          "Change split"
        )}</button>
      </div>
      <div>
        <div :for={line <- @deal.lines} class="commission-row" id={"allocation-#{line.recipient}"}>
          <div>
            <strong>{line.name}</strong>
            <small>
              {share(line.recipient, @deal.agreement)}
              <span :if={line.paid > 0 && line.due > 0}>
                · {t("%{paid} paid of %{total}",
                  paid: Money.format(line.paid),
                  total: Money.format(line.amount)
                )}
              </span>
            </small>
          </div>
          <span :if={line.due == 0} class="badge">{t("%{amount} paid",
            amount: Money.format(line.paid)
          )}</span>
          <div :if={line.due > 0} class="actions">
            <strong>{t("%{amount} due", amount: Money.format(line.due))}</strong>
            <button
              :if={@manager}
              phx-click="pay"
              phx-value-recipient={line.recipient}
              id={"pay-#{line.recipient}"}
            >{t("Record payment")}</button>
          </div>
        </div>
        <p :if={!@manager && @deal.lines == []}>{t("No agent share on this deal.")}</p>
      </div>
    </section>
    """
  end

  defp payment(assigns) do
    ~H"""
    <.form
      for={@form}
      id="commission-payout"
      class="panel stack"
      phx-submit="save-payment"
      phx-mounted={JS.focus(to: "#payout_reference")}
    >
      <div>
        <h2>{t("Payment to %{name}", name: @line.name)}</h2>
        <p class="muted">{t("Record a payment already made. No money will be transferred.")}</p>
      </div>
      <div class="commission-inputs">
        <.input
          field={@form[:amount]}
          type="number"
          label={t("Amount (RM)")}
          min="0.01"
          max={Money.input(@line.due)}
          step="0.01"
          required
        />
        <.input
          field={@form[:paid_on]}
          type="date"
          label={t("Paid on")}
          max={Date.to_iso8601(@today)}
          required
        />
        <.input field={@form[:reference]} label={t("Payment reference")} maxlength="140" required />
      </div>
      <div class="actions">
        <button class="primary" id="save-payout" phx-disable-with={t("Saving…")}>{t("Save payment")}</button>
        <button type="button" phx-click="cancel">{t("Cancel")}</button>
      </div>
    </.form>
    """
  end

  defp correction(assigns) do
    ~H"""
    <.form
      for={@form}
      id="commission-correction"
      class="panel stack"
      phx-submit="correct"
      phx-mounted={JS.focus(to: "#correction_reason")}
    >
      <h2>{correction_title(@editor)}</h2>
      <.input field={@form[:reason]} label={t("Reason for correction")} required maxlength="140" />
      <div class="actions">
        <button class="danger" id="confirm-correction" phx-disable-with={t("Saving…")}>
          {if @editor == :void, do: t("Void split"), else: t("Confirm reversal")}
        </button>
        <button type="button" phx-click="cancel">{t("Cancel")}</button>
      </div>
    </.form>
    """
  end
end
