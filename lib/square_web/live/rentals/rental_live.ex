defmodule SquareWeb.RentalLive do
  use SquareWeb, :live_view

  alias Square.{Clock, Communications, Money, Rentals, Scope}
  alias Square.Rentals.{Ledger, Policy}

  @impl true
  def mount(_, _, socket) do
    {:ok, stream_configure(socket, :rentals, dom_id: &"tenancy-#{&1.tenancy.id}")}
  end

  @impl true
  def handle_params(params, _, socket) do
    {:noreply,
     socket
     |> assign(
       id: parse_id(params["id"]),
       payment: nil,
       ledger: nil,
       deduction: "0",
       page_title: t("Rentals")
     )
     |> refresh()}
  end

  def refresh(socket) do
    s = socket.assigns.current_scope
    today = Clock.today(s)
    policy = Rentals.policy(s)

    socket =
      assign(socket,
        manager: Scope.manager?(s),
        today: today,
        policy: policy,
        agents: Map.new(Scope.agents(s), &{&1.id, &1.name})
      )

    case socket.assigns.live_action do
      :index ->
        portfolio = Rentals.portfolio(s)

        due =
          case portfolio do
            [] -> Date.add(today, 7)
            [first | _] -> Ledger.due_date(first.tenancy, Date.beginning_of_month(today))
          end

        socket
        |> stream(:rentals, portfolio, reset: true)
        |> assign(
          empty: portfolio == [],
          sample_due: due,
          policy_form: to_form(Policy.change(policy, %{}), as: :policy),
          preview: policy
        )

      :show ->
        id = socket.assigns.id
        ledger = Rentals.ledger(s, id)
        reviews = Rentals.reviews(s, id)

        cond do
          ledger ->
            messages = Rentals.history(s, ledger.tenancy, ledger.charges)

            rendered = Enum.map(messages, &%{&1 | body: Communications.content(s, &1)})

            payment =
              if socket.assigns.payment &&
                   socket.assigns.payment[:date].value == Date.to_iso8601(today) do
                socket.assigns.payment
              else
                new_payment_form(today)
              end

            assign(socket,
              ledger: ledger,
              renewal: Rentals.renewal(s, id),
              reviews: reviews,
              messages: rendered,
              payment: payment,
              page_title: ledger.title,
              outstanding: Enum.filter(ledger.charges, &(&1.balance > 0)),
              pause_form: to_form(%{}, as: :pause)
            )

          reviews != [] ->
            assign(socket, ledger: nil, reviews: reviews, page_title: t("Rent review"))

          true ->
            socket
            |> put_flash(:error, t("This rental is not available to you."))
            |> push_navigate(to: "/rentals")
        end
    end
  end

  defp new_payment_form(today) do
    to_form(
      %{
        "date" => Date.to_iso8601(today),
        "request_id" => Ecto.UUID.generate(),
        "method" => "Bank transfer"
      },
      as: :payment
    )
  end

  defp parse_id(text) when is_binary(text) do
    case Integer.parse(text) do
      {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 -> id
      _ -> nil
    end
  end

  defp parse_id(_), do: nil

  @impl true
  def handle_event("preview-deposit", %{"handover" => %{"deducted" => amount}}, socket)
      when is_binary(amount) do
    {:noreply, assign(socket, :deduction, amount)}
  end

  def handle_event("revise-proposal", _, %{assigns: %{renewal: %{record: record}}} = socket) do
    result = Rentals.revise_proposal(socket.assigns.current_scope, socket.assigns.id, record)

    respond(
      socket,
      result,
      t("Previous proposal withdrawn. Save new terms or update the tenant response.")
    )
  end

  def handle_event("handover", %{"action" => action, "handover" => params}, socket) do
    result = Rentals.handover(socket.assigns.current_scope, socket.assigns.id, action, params)
    respond(socket, result, t("Handover updated."))
  end

  def handle_event("activate-renewal", _, %{assigns: %{renewal: %{record: record}}} = socket) do
    case Rentals.activate_renewal(socket.assigns.current_scope, socket.assigns.id, record) do
      {:ok, term} ->
        {:noreply,
         socket
         |> put_flash(:info, t("Renewal activated. The deposit carries over."))
         |> push_navigate(to: "/rentals/#{term.id}")}

      error ->
        respond(socket, error, "")
    end
  end

  def handle_event("interest", %{"interest" => %{"status" => status}}, socket) do
    result = Rentals.interest(socket.assigns.current_scope, socket.assigns.id, status)
    respond(socket, result, t("Renewal interest recorded."))
  end

  def handle_event("propose", %{"proposal" => p}, socket) do
    result =
      with {:ok, finish} <- Date.from_iso8601(p["end_date"] || ""),
           {:ok, rent} <- Money.parse(p["rent"]) do
        Rentals.propose(socket.assigns.current_scope, socket.assigns.id, %{
          end_date: finish,
          rent: rent
        })
      else
        _ -> {:error, t("Check the proposed rent and end date.")}
      end

    respond(socket, result, t("Proposed term saved."))
  end

  def handle_event("policy-preview", %{"policy" => params}, socket) do
    changeset = Policy.change(socket.assigns.policy, params)
    preview = if changeset.valid?, do: Ecto.Changeset.apply_changes(changeset)

    {:noreply,
     assign(socket,
       preview: preview,
       policy_form: to_form(changeset, as: :policy, action: :validate)
     )}
  end

  def handle_event("policy-save", %{"policy" => params}, socket) do
    respond(
      socket,
      Rentals.configure(socket.assigns.current_scope, params),
      t("Rent reminder policy saved.")
    )
  end

  def handle_event("pay", %{"payment" => p} = params, socket) do
    s = socket.assigns.current_scope

    result =
      with true <-
             socket.assigns[:payment] != nil and
               p["request_id"] == socket.assigns.payment[:request_id].value,
           {:ok, amount} <- Money.parse(p["amount"]),
           {:ok, date} <- Date.from_iso8601(p["date"] || ""),
           {:ok, allocations} <- allocations(params["split"] || %{}) do
        Rentals.pay(s, socket.assigns.id, %{
          amount: amount,
          date: date,
          request_id: p["request_id"],
          reference: p["reference"],
          method: p["method"],
          allocations: allocations
        })
      else
        false ->
          {:error,
           t("This payment was already submitted. Refresh the ledger to see the latest entries.")}

        _ ->
          {:error, t("Check the date and enter amounts in RM with at most two decimal places.")}
      end

    case result do
      {:ok, payment} ->
        socket = socket |> assign(:payment, nil) |> clear_flash() |> refresh()
        paid = Money.format(payment.amount)

        message =
          case Ledger.due_now(socket.assigns.ledger.totals) do
            0 -> t("%{paid} recorded. No rent due now.", paid: paid)
            due -> t("%{paid} recorded. %{due} still due.", paid: paid, due: Money.format(due))
          end

        {:noreply, put_flash(socket, :info, message)}

      _ ->
        respond(socket, result, "")
    end
  end

  def handle_event("reverse", %{"reversal" => p}, socket) do
    result =
      case parse_id(p["id"]) do
        nil -> {:error, :not_found}
        id -> Rentals.reverse(socket.assigns.current_scope, id, p["reason"])
      end

    respond(socket, result, t("Payment reversed. The allocations have been restored."))
  end

  def handle_event("pause", %{"pause" => p}, socket) do
    result =
      Rentals.pause(
        socket.assigns.current_scope,
        socket.assigns.id,
        p["action"] == "pause",
        p["reason"]
      )

    respond(socket, result, t("Reminder settings updated."))
  end

  def handle_event("review", %{"review" => p}, socket) do
    s = socket.assigns.current_scope
    id = parse_id(p["id"])

    result =
      cond do
        is_nil(id) ->
          {:error, :not_found}

        p["decision"] == "resume" ->
          Rentals.resume_charge(s, id, p["reason"])

        p["decision"] == "promise" ->
          case Date.from_iso8601(p["date"] || "") do
            {:ok, date} -> Rentals.promise(s, id, date)
            _ -> {:error, t("Enter the promised payment date.")}
          end

        true ->
          {:error, :invalid}
      end

    if match?({:ok, _}, result) and is_nil(socket.assigns.ledger) and p["decision"] == "resume" do
      {:noreply, socket |> put_flash(:info, t("Review recorded.")) |> push_navigate(to: "/today")}
    else
      respond(socket, result, t("Review recorded."))
    end
  end

  defp allocations(split) do
    Enum.reduce_while(split, {:ok, nil}, fn
      {_id, ""}, acc ->
        {:cont, acc}

      {id, value}, {:ok, acc} ->
        with key when is_integer(key) <- parse_id(id), {:ok, sen} <- Money.parse(value) do
          {:cont, {:ok, Map.put(acc || %{}, key, sen)}}
        else
          _ -> {:halt, :invalid}
        end
    end)
  end

  defp respond(socket, {:ok, _}, message),
    do: {:noreply, socket |> clear_flash() |> put_flash(:info, message) |> refresh()}

  defp respond(socket, {:error, reason}, _) do
    text =
      if is_binary(reason),
        do: reason,
        else: t("Could not save. Check the details and your access.")

    {:noreply, socket |> clear_flash() |> put_flash(:error, text)}
  end

  defp date(d), do: local_date(d, "%-d %b %Y")
  defp period(d), do: local_date(d, "%b %Y")
  defp people(list), do: Enum.map_join(list, ", ", & &1.name)

  # Keep canonical values in the ledger and form submissions.
  defp method_label("Bank transfer"), do: t("Bank transfer")
  defp method_label("Cash"), do: t("Cash")
  defp method_label("Cheque"), do: t("Cheque")
  defp method_label("Other"), do: t("Other")
  defp method_label(value), do: value

  defp status_label("active"), do: t("Active tenancy")
  defp status_label("interested"), do: t("Interested")
  defp status_label("declined"), do: t("Declined")
  defp status_label("proposed"), do: t("Proposed")
  defp status_label("scheduled"), do: t("Scheduled")
  defp status_label("skipped"), do: t("Skipped")
  defp status_label("cancelled"), do: t("Cancelled")
  defp status_label("failed"), do: t("Failed")
  defp status_label(value), do: String.capitalize(value)

  defp status(t, today) do
    cond do
      t.settled_on -> t("Deposit settled")
      t.move_out_on -> t("Deposit to settle")
      Date.before?(t.end_date, today) -> t("Expired")
      Date.after?(t.start_date, today) -> t("Upcoming tenancy")
      true -> status_label(t.status)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={@current_scope} active="rentals">
      <div class="rentals stack">
        <%= if @live_action == :index do %>
          <.portfolio {assigns} />
        <% else %>
          <div class="page-head">
            <.link navigate="/rentals">{t("← All rentals")}</.link>
            <span :if={@ledger} class="badge">{status(@ledger.tenancy, @today)}</span>
          </div>
          <%= if @ledger do %>
            <div class="page-head">
              <div>
                <h1>{@ledger.title}</h1>
                <p class="muted">
                  {people(@ledger.tenants)} · {t("Managed by %{agent}",
                    agent: @agents[@ledger.tenancy.agent_id]
                  )}
                </p>
              </div>
              <a :if={@outstanding != []} href="#rent-payment" class="button primary">{t(
                "Record payment"
              )}</a>
            </div>
            <.totals totals={@ledger.totals} />
            <.handover
              tenancy={@ledger.tenancy}
              deduction={@deduction}
              today={@today}
              renewed={@renewal && @renewal.renewed}
            />
            <.renewal :if={@renewal} data={@renewal} tenancy={@ledger.tenancy} />
            <.review :for={r <- @reviews} r={r} today={@today} agents={@agents} policy={@policy} />
            <.charges
              charges={@ledger.charges}
              today={@today}
              policy={@policy}
              tenancy={@ledger.tenancy}
            />
            <.payment_form
              :if={@outstanding != []}
              outstanding={@outstanding}
              due_now={Ledger.due_now(@ledger.totals)}
              payment={@payment}
              today={@today}
            />
            <.payments payments={@ledger.payments} />
            <.reminders {assigns} />
            <.terms ledger={@ledger} />
          <% else %>
            <h1>{t("Rent review")}</h1>
            <.review :for={r <- @reviews} r={r} today={@today} agents={@agents} policy={@policy} />
          <% end %>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  defp handover(%{tenancy: t, today: today} = assigns) do
    {step, title} =
      cond do
        assigns.renewed -> {nil, t("Deposit carried forward")}
        t.settled_on -> {nil, t("Deposit settled")}
        t.move_out_on -> {"settle", t("Settle deposit")}
        t.move_in_on -> {"departure", t("Record move-out")}
        t.previous_tenancy_id -> {"arrival", t("Confirm occupancy")}
        true -> {"arrival", t("Record move-in")}
      end

    day = if step == "arrival", do: t.start_date, else: today
    split = Rentals.deposit_split(t, assigns.deduction)

    assigns =
      assign(assigns,
        t: t,
        step: step,
        split: split,
        title: title,
        form:
          to_form(%{"date" => Date.to_iso8601(day), "deducted" => assigns.deduction},
            as: :handover
          )
      )

    ~H"""
    <section class="panel stack">
      <div class="actions">
        <.link navigate={"/properties/#{@t.property_id}"}>{t("Property")}</.link>
        <.link navigate={"/properties/#{@t.property_id}?tab=inspections&tenancy_id=#{@t.id}"}>{t(
          "Inspections"
        )}</.link>
        <.link navigate={"/properties/#{@t.property_id}?tab=documents&tenancy_id=#{@t.id}"}>{t(
          "Documents"
        )}</.link>
        <.link navigate={"/assistant?tenancy_id=#{@t.id}"}>{t("Draft agreement")}</.link>
        <.link navigate={"/inbox?record=tenancy&id=#{@t.id}"}>{t("Team notes")}</.link>
        <.link :if={@t.previous_tenancy_id} navigate={"/rentals/#{@t.previous_tenancy_id}"}>{t(
          "Previous term"
        )}</.link>
      </div>
      <details id="handover">
        <summary>{@title} · {t("%{amount} deposit", amount: Money.format(@t.deposit))}</summary>
        <div class="stack">
          <p :if={@t.move_in_on}>
            {t("Moved in %{date}", date: date(@t.move_in_on))}<span :if={@t.move_out_on}> · {t(
              "Keys returned %{date}",
              date: date(@t.move_out_on)
            )}</span>
          </p>
          <p :if={@t.settled_on} id="deposit-result">
            {t("%{amount} returned on %{date}",
              amount: Money.format(Rentals.returned_deposit(@t)),
              date: date(@t.settled_on)
            )}
            <span :if={@t.deducted > 0}> · {t("%{amount} kept for %{reason}",
              amount: Money.format(@t.deducted),
              reason: @t.deposit_reason
            )}</span>
          </p>
          <p :if={@step == "departure"} class="muted">
            {t("Returning keys leaves rent and the agreed end date unchanged.")}
          </p>
          <p :if={@step == "settle"} class="muted">
            {t("Record the refund after returning the money. This does not change the rent balance.")}
          </p>
          <p :if={@step == "arrival" && Date.after?(@t.start_date, @today)}>
            {t("Available from %{date}.", date: date(@t.start_date))}
          </p>
          <.form
            :if={@step && !Date.after?(@t.start_date, @today)}
            for={@form}
            id={"handover-#{@step}"}
            phx-change={if @step == "settle", do: "preview-deposit"}
            phx-value-action={@step}
            phx-submit="handover"
            class="actions rent-actions"
          >
            <.input
              field={@form[:date]}
              type="date"
              min={@t.move_out_on || @t.move_in_on || @t.start_date}
              max={if(@step == "arrival", do: Enum.min([@today, @t.end_date], Date), else: @today)}
              label={t("Date")}
              required
            />
            <.input
              :if={@step == "settle"}
              field={@form[:deducted]}
              type="number"
              label={t("Amount kept (RM)")}
              min="0"
              max={Money.input(@t.deposit)}
              step="0.01"
              required
            />
            <.input
              :if={@step == "settle"}
              field={@form[:reason]}
              label={t("Reason if keeping any deposit")}
              maxlength="500"
            />
            <output :if={@step == "settle"} id="refund-preview" aria-live="polite">
              <%= case @split do %>
                <% {:ok, amounts} -> %>
                  {t("Return %{amount}", amount: Money.format(amounts.returned))}
                <% _ -> %>
                  {t("Enter zero up to %{amount}.", amount: Money.format(@t.deposit))}
              <% end %>
            </output>
            <button
              class="primary"
              data-confirm={t("%{action}? This entry is final.", action: @title)}
              phx-disable-with={t("Saving…")}
            >{@title}</button>
          </.form>
        </div>
      </details>
    </section>
    """
  end

  defp renewal(assigns) do
    record = assigns.data.record
    status = record && record.status

    assigns =
      assign(assigns,
        status: status,
        interest: to_form(%{"status" => status}, as: :interest),
        proposal:
          to_form(
            %{
              "rent" => Money.input(assigns.tenancy.rent),
              "end_date" => Date.to_iso8601(assigns.data.default_end)
            },
            as: :proposal
          )
      )

    ~H"""
    <section class="panel stack" id="renewal">
      <div class="page-head">
        <div>
          <h2>{t("Tenancy renewal")}</h2>
          <p class="muted">
            {t("Current term ends %{date} · %{rent} per month",
              date: date(@tenancy.end_date),
              rent: Money.format(@tenancy.rent)
            )}
          </p>
        </div>
        <span :if={@data.window} class="badge">{t("%{days}-day review", days: @data.window)}</span>
      </div>
      <div :if={@data.renewed} id="next-term">
        <strong>{t("Renewed from %{date}", date: date(@data.start_date))}</strong>
        <.link :if={@data.successor_id} navigate={"/rentals/#{@data.successor_id}"}>{t(
          "Open next term"
        )}</.link>
      </div>
      <div :if={@status == "proposed" && !@data.renewed} id="proposed-term" class="rent-example">
        <strong>{t("Proposed · %{start} to %{end} · %{rent} per month",
          start: date(@data.record.start_date),
          end: date(@data.record.end_date),
          rent: Money.format(@data.record.rent)
        )}</strong>
        <p :if={@data.expired || @tenancy.move_out_on}>
          {t("Offer closed. New terms need a new tenancy.")}
        </p>
        <p :if={!@tenancy.move_out_on && !@data.expired}>
          {t(
            "Once signed, activate to reserve the space and carry over the deposit. Billing starts with the first unbilled month."
          )}
        </p>
        <button
          :if={!@tenancy.move_out_on && @data.window}
          id="revise-proposal"
          phx-click="revise-proposal"
          data-confirm={t("Withdraw this unsigned offer to revise the terms?")}
        >{t("Revise proposal")}</button>
        <button
          :if={!@tenancy.move_out_on && !@data.expired}
          id="activate-renewal"
          class="primary"
          phx-click="activate-renewal"
          data-confirm={t("Activate this signed renewal and start billing?")}
          phx-disable-with={t("Activating…")}
        >{t("Activate signed renewal")}</button>
      </div>
      <p :if={!@data.window && @status != "proposed"}>
        {t("Last response · %{status}", status: status_label(@status))}
      </p>
      <.form
        :if={@data.window && @status != "proposed"}
        for={@interest}
        id="renewal-interest"
        phx-submit="interest"
        class="actions rent-actions"
      >
        <.input
          field={@interest[:status]}
          type="select"
          label={t("Tenant response")}
          prompt={t("Select a response")}
          options={[{t("Interested"), "interested"}, {t("Declined"), "declined"}]}
          required
        />
        <button>{t("Save response")}</button>
      </.form>
      <div :if={@data.window && @status == "interested"}>
        <p>
          {t("Next term begins %{date}. The parties, space, deposit and billing day stay the same.",
            date: date(@data.start_date)
          )}
        </p>
        <.form for={@proposal} id="renewal-proposal" phx-submit="propose" class="actions rent-actions">
          <.input
            field={@proposal[:end_date]}
            label={t("End date")}
            type="date"
            min={@data.start_date}
            required
          />
          <.input
            field={@proposal[:rent]}
            label={t("Monthly rent (RM)")}
            type="number"
            step="0.01"
            min="0.01"
            required
          />
          <button class="primary" phx-disable-with={t("Saving…")}>{t("Save proposed term")}</button>
        </.form>
      </div>
    </section>
    """
  end

  defp portfolio(assigns) do
    ~H"""
    <div class="page-head">
      <div>
        <h1>{t("Rentals")}</h1>
        <p class="muted">{t("Tenancies by expiry date · %{date}", date: date(@today))}</p>
      </div>
      <a :if={@manager} href="#rent-policy" class="button">{t("Reminder settings")}</a>
    </div>
    <div class="panel rent-portfolio">
      <div :if={@empty} class="empty">
        {t("Mark a rental enquiry as won to start a tenancy.")}
        <.link navigate="/enquiries">{t("Review enquiries")}</.link>
      </div>
      <div :if={!@empty} class="rent-line rent-heading">
        <span>{t("Property and tenant")}</span><span>{t("Term ends")}</span><span>{t("Monthly rent")}</span><span>{t(
          "Overdue"
        )}</span><span>{t("Due today")}</span>
      </div>
      <div id="tenancies" phx-update="stream">
        <.link
          :for={{id, row} <- @streams.rentals}
          id={id}
          class="rent-line"
          navigate={"/rentals/#{row.tenancy.id}"}
        >
          <span><strong>{row.title}</strong><small>{row.tenant.name} · {@agents[row.tenancy.agent_id]}</small></span>
          <span>
            <small class="rent-only-mobile">{t("Term ends")}</small>{date(row.tenancy.end_date)}
            <small :if={row.window} class="danger">{tn(
              "%{days}-day renewal · %{count} day left",
              "%{days}-day renewal · %{count} days left",
              row.days_left,
              days: row.window
            )}</small>
            <small :if={!row.window}>{status(row.tenancy, @today)}</small>
            <small :if={row.renewed}>{t("Renewed")}</small>
            <small :if={!row.renewed && row.renewal && !row.tenancy.move_out_on}>{status_label(
              row.renewal.status
            )}</small>
          </span>
          <span><small class="rent-only-mobile">{t("Monthly rent")}</small>{Money.format(
            row.tenancy.rent
          )}</span>
          <span class={row.totals.overdue > 0 && "danger"}><small class="rent-only-mobile">{t("Overdue")}</small>{Money.format(
            row.totals.overdue
          )}</span>
          <span><small class="rent-only-mobile">{t("Due today")}</small>{Money.format(row.totals.due)}</span>
        </.link>
      </div>
    </div>
    <section :if={@manager} class="panel stack">
      <div>
        <h2>{t("Rent reminders")}</h2>
        <p class="muted">
          {t("Agency-wide · Simulated WhatsApp only. You can pause a tenancy from its ledger.")}
        </p>
      </div>
      <.form
        for={@policy_form}
        id="rent-policy"
        phx-change="policy-preview"
        phx-submit="policy-save"
        class="stack"
      >
        <div class="grid rent-fields">
          <.input
            field={@policy_form[:lead]}
            label={t("Days before due date")}
            type="number"
            min="1"
            max="28"
            required
          />
          <.input
            field={@policy_form[:late]}
            label={t("First late notice (days)")}
            type="number"
            min="1"
            max="30"
            required
          />
          <.input
            field={@policy_form[:interval]}
            label={t("Repeat every (days)")}
            type="number"
            min="1"
            max="30"
            required
          />
          <.input
            field={@policy_form[:escalate]}
            label={t("Escalate after (days late)")}
            type="number"
            min="2"
            max="90"
            required
          />
        </div>
        <div :if={@preview} class="rent-example" aria-live="polite">
          <strong>{t("Preview for rent due %{date}", date: date(@sample_due))}</strong>
          <p>
            {t("Simulate reminders on %{dates}.",
              dates:
                Enum.map_join(Policy.steps(%{due_on: @sample_due}, @preview, @today), ", ", &date/1)
            )}
            {t("If unpaid on %{date}, pause and assign a review.",
              date: date(Date.add(@sample_due, @preview.escalate))
            )}
          </p>
        </div>
        <div class="actions">
          <button class="primary" disabled={is_nil(@preview)}>{t("Save sequence")}</button>
        </div>
      </.form>
    </section>
    """
  end

  defp totals(assigns) do
    ~H"""
    <dl id="rent-totals" class="panel rent-totals">
      <div :for={
        {key, label} <- [
          overdue: t("Overdue"),
          due: t("Due today"),
          future: t("Future rent"),
          settled: t("Rent received")
        ]
      }>
        <dt>{label}</dt>
        <dd class={[(key == :overdue and @totals[key] > 0) && "danger", key == :settled && "success"]}>
          {Money.format(@totals[key])}
        </dd>
      </div>
    </dl>
    """
  end

  defp charges(assigns) do
    ~H"""
    <section class="panel stack">
      <h2>{t("Monthly charges")}</h2>
      <div class="table-wrap">
        <table id="rent-charges">
          <thead>
            <tr>
              <th>{t("Month")}</th><th>{t("Due")}</th><th>{t("Billed")}</th><th>{t("Allocated")}</th><th>
                {t("Balance")}
              </th><th>
                {t("Status")}
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={c <- @charges} id={"charge-#{c.id}"}>
              <td data-label={t("Month")}>{period(c.period)}</td><td data-label={t("Due")}>
                {date(c.due_on)}
              </td>
              <td data-label={t("Billed")}>{Money.format(c.amount)}</td><td data-label={
                t("Allocated")
              }>
                {Money.format(c.amount - c.balance)}
              </td>
              <td data-label={t("Balance")}><strong>{Money.format(c.balance)}</strong></td>
              <td data-label={t("Status")}>
                <span class={["badge", Ledger.state(c, @today) == :overdue && "danger"]}>
                  {case Ledger.state(c, @today) do
                    :overdue ->
                      tn("%{count} day late", "%{count} days late", Date.diff(@today, c.due_on))

                    :due ->
                      t("Due today")

                    :future ->
                      t("Future")

                    :settled ->
                      t("Settled")
                  end}
                </span>
                <small :if={c.balance > 0 and Policy.waiting?(c)}>{t("Awaiting review")}</small>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <p class="muted">
        {tn(
          "The next charge opens %{count} day before its due date, through %{date}.",
          "The next charge opens %{count} days before its due date, through %{date}.",
          @policy.lead,
          date: date(@tenancy.end_date)
        )}
      </p>
    </section>
    """
  end

  defp payment_form(assigns) do
    ~H"""
    <section class="panel stack" id={"rent-form-#{@payment[:request_id].value}"}>
      <.form for={@payment} id="rent-payment" phx-submit="pay" class="stack">
        <div class="page-head">
          <h2>{t("Record payment")}</h2>
          <button
            :if={@due_now > 0}
            id="use-rent-due"
            type="button"
            data-amount={Money.input(@due_now)}
            phx-click={JS.dispatch("square:fill-rent")}
          >
            {t("Use %{amount} due", amount: Money.format(@due_now))}
          </button>
        </div>
        <.input field={@payment[:request_id]} type="hidden" />
        <div class="grid rent-fields">
          <.input
            field={@payment[:amount]}
            label={t("Amount (RM)")}
            type="number"
            step="0.01"
            min="0.01"
            required
            placeholder="0.00"
          />
          <.input field={@payment[:date]} label={t("Payment date")} type="date" max={@today} required />
          <.input
            field={@payment[:method]}
            type="select"
            label={t("Method")}
            options={Enum.map(Ledger.methods(), &{method_label(&1), &1})}
          />
          <.input
            field={@payment[:reference]}
            label={t("Reference")}
            maxlength="255"
            placeholder={t("Receipt or transfer ID")}
            required
          />
        </div>
        <details :if={length(@outstanding) > 1}>
          <summary>{t("Choose how to split this payment")}</summary>
          <div class="grid rent-fields">
            <.input
              :for={c <- @outstanding}
              type="number"
              min="0.01"
              step="0.01"
              max={Money.input(c.balance)}
              id={"split-#{c.id}"}
              name={"split[#{c.id}]"}
              value=""
              label={"#{period(c.period)} (RM)"}
            />
          </div>
        </details>
        <div class="actions">
          <button class="primary" phx-disable-with={t("Recording…")}>{t("Save payment")}</button>
          <span class="muted">{t("Applied to oldest outstanding rent first. No excess payments.")}</span>
        </div>
      </.form>
    </section>
    """
  end

  defp payments(assigns) do
    ~H"""
    <section class="panel stack" id="rent-payments">
      <h2>{t("Payment history")}</h2>
      <p :if={@payments == []} class="muted">{t("No payments recorded.")}</p>
      <div :for={p <- @payments} id={"rent-entry-#{p.id}"} class="rent-entry">
        <div class="page-head">
          <strong class={if p.reversal_of, do: "danger", else: "success"}>{Money.format(p.amount)}</strong>
          <span>{date(p.date)} · {method_label(p.method)} · {p.reference} · #{p.id}</span>
        </div>
        <p class="muted">
          {Enum.map_join(p.allocations, " · ", fn a ->
            t("%{period} rent %{amount}", period: period(a.period), amount: Money.format(a.amount))
          end)}
        </p>
        <p :if={p.reversal_of}>{t("Reverses #%{id}", id: p.reversal_of)} · {p.reason}</p>
        <span :if={p.reversed} class="badge">{t("Reversed")}</span>
        <details :if={!p.reversed && !p.reversal_of}>
          <summary>{t("Reverse this payment")}</summary>
          <.form
            for={to_form(%{"id" => p.id}, as: :reversal, id: "reversal-#{p.id}")}
            id={"reverse-#{p.id}"}
            phx-submit="reverse"
            class="actions rent-actions"
          >
            <.input id={"reverse-id-#{p.id}"} name="reversal[id]" value={p.id} type="hidden" />
            <.input
              id={"reason-#{p.id}"}
              name="reversal[reason]"
              value=""
              label={t("Reason for reversal")}
              required
            />
            <button
              class="danger"
              data-confirm={
                t("Reverse %{amount} and restore the outstanding rent?",
                  amount: Money.format(p.amount)
                )
              }
            >{t("Confirm reversal")}</button>
          </.form>
        </details>
      </div>
    </section>
    """
  end

  defp reminders(assigns) do
    ~H"""
    <section id="rent-reminders" class="panel stack">
      <div class="page-head">
        <h2>{t("Simulated WhatsApp reminders")}</h2>
        <span class="badge">{if @ledger.tenancy.paused,
          do: t("Tenancy paused"),
          else: t("Sequence enabled")}</span>
      </div>
      <p :if={@ledger.tenancy.paused}>{@ledger.tenancy.pause_reason}</p>
      <p :if={@outstanding == []} class="success">
        {t("All issued rent settled. Future months remain on schedule.")}
      </p>
      <div :for={c <- @outstanding} class="rent-example">
        <strong>{period(c.period)} · {t("%{amount} outstanding", amount: Money.format(c.balance))}</strong>
        <%= cond do %>
          <% @ledger.tenancy.paused -> %>
            <p>{t("Automatic reminders and escalation are paused for this tenancy.")}</p>
          <% Policy.waiting?(c) -> %>
            <p>
              {t("Reminders paused until review.")} {if c.promised_on,
                do: t("Payment promised for %{date}.", date: date(c.promised_on))}
            </p>
          <% c.reviewed_on != nil -> %>
            <p>
              {tn(
                "Review completed %{date}. Reminders repeat every %{count} day.",
                "Review completed %{date}. Reminders repeat every %{count} days.",
                @policy.interval,
                date: date(c.reviewed_on)
              )}
            </p>
          <% true -> %>
            <p>
              {t("Pause and assign a review on %{date} if unpaid.",
                date: date(Date.add(c.due_on, @policy.escalate))
              )}
            </p>
        <% end %>
      </div>
      <.form
        :if={@manager}
        for={@pause_form}
        id="pause-tenancy"
        phx-submit="pause"
        class="actions rent-actions"
      >
        <.input
          field={@pause_form[:action]}
          type="hidden"
          value={if @ledger.tenancy.paused, do: "resume", else: "pause"}
        />
        <.input field={@pause_form[:reason]} label={t("Reason for change")} required />
        <button>{if @ledger.tenancy.paused, do: t("Resume reminders"), else: t("Pause reminders")}</button>
      </.form>
      <.history messages={@messages} />
    </section>
    """
  end

  defp history(assigns) do
    ~H"""
    <div>
      <div :for={m <- @messages} class="rent-notice">
        <span>
          <span class="badge">{if m.status == "sent",
            do: t("Simulated sent"),
            else: status_label(m.status)}</span>
          <small>{date(Clock.local(m.due_at))}</small>
        </span>
        <div>
          <p :if={m.body not in ["", nil]}>{m.body}</p>
          <p :if={m.status not in ["sent", "scheduled"]} class="muted">
            {Communications.display_reason(m.reason)}
          </p>
          <p :if={m.reply}>{t("Simulated reply · %{reply}", reply: m.reply)}</p>
        </div>
      </div>
    </div>
    """
  end

  defp review(assigns) do
    ~H"""
    <section id={"review-#{@r.charge.id}"} class="panel rent-review stack">
      <div>
        <div class="page-head">
          <h2>{t("Review %{amount} overdue", amount: Money.format(@r.charge.balance))}</h2>
          <span class="badge danger">{t("Chasing paused")}</span>
        </div>
        <p>
          {@r.title} · {t("Due %{date} · Assigned to %{agent}",
            date: date(@r.charge.due_on),
            agent: @agents[@r.task.agent_id]
          )}
        </p>
      </div>
      <div>
        <strong>{t("Call %{name} to agree a payment date", name: @r.tenant.name)}</strong>
        <p class="muted">{@r.tenant.phone} · {@r.tenant.email}</p>
        <p :if={@r.charge.promised_on}>
          {if Date.after?(@today, @r.charge.promised_on),
            do: t("Missed promise"),
            else: t("Payment promised")} · {date(@r.charge.promised_on)} · {t("Review %{date}",
            date: date(@r.task.due_on)
          )}
        </p>
      </div>
      <details>
        <summary>{t("Simulated contact history")}</summary>
        <.history messages={@r.history} />
      </details>
      <.form
        for={to_form(%{}, as: :review)}
        id={"promise-#{@r.charge.id}"}
        phx-submit="review"
        class="actions rent-actions"
      >
        <.input
          name="review[id]"
          id={"promise-id-#{@r.charge.id}"}
          type="hidden"
          value={@r.charge.id}
        />
        <.input
          name="review[decision]"
          id={"promise-action-#{@r.charge.id}"}
          type="hidden"
          value="promise"
        />
        <.input
          name="review[date]"
          id={"promise-date-#{@r.charge.id}"}
          label={t("Promised payment date")}
          type="date"
          value=""
          min={@today}
          required
        />
        <button class="primary">{t("Review the day after")}</button>
      </.form>
      <details>
        <summary>{t("Complete review and resume reminders")}</summary>
        <p>
          {tn(
            "Resume after %{count} day if unpaid. Any tenancy pause still applies.",
            "Resume after %{count} days if unpaid. Any tenancy pause still applies.",
            @policy.interval
          )}
        </p>
        <.form
          for={to_form(%{}, as: :review)}
          id={"resume-#{@r.charge.id}"}
          phx-submit="review"
          class="actions rent-actions"
        >
          <.input
            name="review[id]"
            id={"resume-id-#{@r.charge.id}"}
            type="hidden"
            value={@r.charge.id}
          />
          <.input
            name="review[decision]"
            id={"resume-action-#{@r.charge.id}"}
            type="hidden"
            value="resume"
          />
          <.input
            name="review[reason]"
            id={"resume-reason-#{@r.charge.id}"}
            label={t("Review outcome")}
            required
            value=""
          />
          <button>{t("Complete review")}</button>
        </.form>
      </details>
    </section>
    """
  end

  defp terms(assigns) do
    ~H"""
    <section class="panel stack">
      <h2>{t("Tenancy terms")}</h2>
      <dl class="grid">
        <div>
          <dt>{t("Owner")}</dt><dd>{@ledger.owner.name}</dd>
        </div>
        <div>
          <dt>{t("Tenants")}</dt><dd>{people(@ledger.tenants)}</dd>
        </div>
        <div>
          <dt>{t("Term")}</dt><dd>
            {t("%{start} to %{end}",
              start: date(@ledger.tenancy.start_date),
              end: date(@ledger.tenancy.end_date)
            )}
          </dd>
        </div>
        <div>
          <dt>{t("Monthly rent")}</dt><dd>
            {Money.format(@ledger.tenancy.rent)} · {t("Billing day %{day}",
              day: @ledger.tenancy.billing_day
            )}
          </dd>
        </div>
      </dl>
      <p class="muted">
        {t(
          "Full rent applies to each calendar month, including partial months. Billing dates move to the last day of shorter months."
        )}
        <span :if={@ledger.tenancy.previous_tenancy_id && @ledger.tenancy.start_date.day != 1}>{t(
          "The first month was billed under the previous term."
        )}</span>
      </p>
    </section>
    """
  end
end
